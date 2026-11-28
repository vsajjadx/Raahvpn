import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/latency.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/subscription_response.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storage, (_) async => null);
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(storage, null),
  );

  test(
    'list delay uses a complete configuration and preserves selected profile',
    () async {
      final vpn = VpnController(
        runtime: ProbeRuntime(),
        latencyProbe: (args) async {
          final config = jsonDecode(args['config'] as String) as Map;
          expect((config['outbounds'] as List).first['type'], 'trojan');
          expect(config['dns'], isNotNull);
          expect(args.containsKey('host'), false);
          return const LatencyResult(state: 'ok', milliseconds: 73);
        },
      );
      await vpn.initialize();
      await vpn.importProfiles(
        'trojan://test@one.example:443#One\ntrojan://test@two.example:443#Two',
      );
      final selected = vpn.selectedProfile!.id;
      await vpn.testProfileLatency(vpn.profiles.last.id);
      expect(vpn.profileLatency(vpn.profiles.last.id)?.milliseconds, 73);
      expect(vpn.selectedProfile!.id, selected);
      expect(vpn.status.isConnected, false);
      vpn.dispose();
    },
  );

  test('tunnel creation alone is not internet verification; late reply is discarded', () async {
    final response = Completer<LatencyResult>();
    final vpn = VpnController(
      runtime: ProbeRuntime(),
      latencyProbe: (args) {
        expect(args['connected'], true);
        return response.future;
      },
    );
    await vpn.initialize();
    await vpn.importProfiles('trojan://test@one.example:443');
    await vpn.connect();
    expect(vpn.status.isConnected, true);
    expect(vpn.connectionVerified, false);
    expect(vpn.connectionLatency?.state, 'testing');
    await vpn.disconnect();
    response.complete(const LatencyResult(state: 'ok', milliseconds: 18));
    await Future<void>.delayed(Duration.zero);
    expect(vpn.connectionVerified, false);
    expect(vpn.connectionLatency, isNull);
    vpn.dispose();
  });

  test(
    'failed tunnel HTTPS check is visible without inventing latency',
    () async {
      final vpn = VpnController(
        runtime: ProbeRuntime(),
        latencyProbe: (_) async => const LatencyResult(
          state: 'failed',
          message: 'The HTTPS check failed.',
        ),
      );
      await vpn.initialize();
      await vpn.importProfiles('trojan://test@one.example:443');
      await vpn.connect();
      await Future<void>.delayed(Duration.zero);
      expect(vpn.connectionVerified, false);
      expect(vpn.connectionLatency?.state, 'failed');
      expect(vpn.connectionLatency?.milliseconds, isNull);
      vpn.dispose();
    },
  );

  test(
    'failed probes keep credentials out of UI and ignore replaced profiles',
    () async {
      final response = Completer<LatencyResult>();
      final vpn = VpnController(
        runtime: ProbeRuntime(),
        latencyProbe: (_) => response.future,
      );
      await vpn.initialize();
      await vpn.importProfiles('trojan://secret@one.example:443');
      final id = vpn.profiles.single.id;
      final pending = vpn.testProfileLatency(id);
      await vpn.renameProfile(id, 'Renamed');
      response.completeError(Exception('secret@one.example'));
      await pending;
      expect(vpn.profileLatency(id), isNull);
      vpn.dispose();
    },
  );

  test(
    'system tile startup is accepted while stale app startup is ignored',
    () async {
      final runtime = _SystemTileRuntime();
      final vpn = VpnController(
        runtime: runtime,
        latencyProbe: (_) async =>
            const LatencyResult(state: 'ok', milliseconds: 42),
      );
      await vpn.initialize();
      runtime.events.add(const VpnStatus(state: 'connected'));
      expect(vpn.status.isConnected, isFalse);

      runtime.events.add(
        VpnStatus.fromMap({
          'state': 'connecting',
          'externalStart': true,
          'externalStartId': 7,
        }),
      );
      expect(vpn.status.isConnecting, isTrue);
      runtime.events.add(
        VpnStatus.fromMap({
          'state': 'connected',
          'externalStart': true,
          'externalStartId': 7,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(vpn.connectionVerified, isTrue);

      runtime.events.add(const VpnStatus(state: 'disconnected'));
      expect(vpn.status.isConnected, isFalse);
      runtime.events.add(const VpnStatus(state: 'connected'));
      expect(vpn.status.isConnected, isFalse);
      runtime.events.add(
        const VpnStatus(
          state: 'connected',
          externalStart: true,
          externalStartId: 7,
        ),
      );
      expect(vpn.status.isConnected, isFalse);
      runtime.events.add(
        const VpnStatus(
          state: 'connected',
          externalStart: true,
          externalStartId: 8,
        ),
      );
      expect(vpn.status.isConnected, isTrue);
      vpn.dispose();
    },
  );

  test(
    'a transient desktop status error does not suppress an active tunnel',
    () async {
      final runtime = _SystemTileRuntime();
      final vpn = VpnController(
        runtime: runtime,
        latencyProbe: (_) async =>
            const LatencyResult(state: 'ok', milliseconds: 42),
      );
      await vpn.initialize();
      await vpn.importProfiles('trojan://test@one.example:443');
      await vpn.connect();
      expect(vpn.status.isConnected, isTrue);
      runtime.events.add(
        const VpnStatus(state: 'error', message: 'Temporary status failure.'),
      );
      runtime.events.add(const VpnStatus(state: 'connected'));
      expect(vpn.status.isConnected, isTrue);
      vpn.dispose();
    },
  );

  test('fastest server tests every saved profile and connects to the best verified delay', () async {
    final runtime = _FastestRuntime();
    final tested = <String>[];
    final workersReady = Completer<void>();
    final release = Completer<void>();
    final vpn = VpnController(
      runtime: runtime,
      latencyProbe: (args) async {
        if (args['connected'] == true) {
          return const LatencyResult(state: 'ok', milliseconds: 24);
        }
        final host = _testProbeHost(args);
        tested.add(host);
        if (tested.length == 2) workersReady.complete();
        await release.future;
        return switch (host) {
          'one.example' => const LatencyResult(state: 'ok', milliseconds: 80),
          'two.example' => const LatencyResult(
            state: 'failed',
            milliseconds: 1,
          ),
          _ => const LatencyResult(state: 'ok', milliseconds: 24),
        };
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    final scan = vpn.connectFastestServer();
    await workersReady.future;
    expect(tested, hasLength(2));
    release.complete();
    await scan;

    expect(
      tested,
      unorderedEquals(['one.example', 'two.example', 'three.example']),
    );
    expect(vpn.selectedProfile?.name, 'Three');
    expect(vpn.status.isConnected, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(vpn.connectionVerified, isTrue);
    expect(runtime.started, ['three.example']);
    expect(vpn.testingFastestServer, isFalse);
    expect(vpn.fastestServerMessage, contains('24 ms'));
  });

  test('fastest server measures the active path and keeps it until a winner is chosen', () async {
    final runtime = _FastestRuntime();
    final candidatesReady = Completer<void>();
    final release = Completer<void>();
    var activeChecks = 0;
    var activeCandidates = 0;
    var peakCandidates = 0;
    var rounds = 0;
    final tested = <String>[];
    final vpn = VpnController(
      runtime: runtime,
      latencyProbe: (args) async {
        if (args['connected'] == true) {
          activeChecks++;
          return const LatencyResult(state: 'ok', milliseconds: 30);
        }
        tested.add(_testProbeHost(args));
        activeCandidates++;
        if (activeCandidates > peakCandidates) {
          peakCandidates = activeCandidates;
        }
        if (activeCandidates == 2 && !candidatesReady.isCompleted) {
          candidatesReady.complete();
        }
        await release.future;
        activeCandidates--;
        return LatencyResult(state: 'ok', milliseconds: rounds == 0 ? 70 : 15);
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    await vpn.connect();
    await Future<void>.delayed(Duration.zero);
    final first = vpn.connectFastestServer();
    await candidatesReady.future;
    expect(vpn.testingFastestServer, isTrue);
    expect(vpn.status.isConnected, isTrue);
    expect(runtime.stops, 0);
    expect(runtime.started, ['one.example']);
    release.complete();
    await first;

    expect(peakCandidates, 2);
    expect(activeChecks, 2);
    expect(tested, unorderedEquals(['two.example', 'three.example']));
    expect(runtime.stops, 0);

    rounds++;
    await vpn.connectFastestServer();
    expect(vpn.status.isConnected, isTrue);
    expect(runtime.started, ['one.example', 'two.example']);
    expect(runtime.stops, 1);
  });

  test(
    'fastest server leaves selection alone when no delays are verified',
    () async {
      final runtime = _FastestRuntime();
      var reachable = true;
      final vpn = VpnController(
        runtime: runtime,
        latencyProbe: (_) async => reachable
            ? const LatencyResult(state: 'ok', milliseconds: 18)
            : const LatencyResult(state: 'failed'),
      );
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await _importFastestFixtures(vpn);
      final original = vpn.selectedProfile;
      final previousWinner = vpn.profiles.last.id;
      await vpn.testProfileLatency(previousWinner);
      expect(vpn.profileLatency(previousWinner)?.successful, isTrue);
      reachable = false;
      await vpn.connectFastestServer();

      expect(vpn.selectedProfile, same(original));
      expect(runtime.started, isEmpty);
      expect(vpn.fastestServerMessage, contains('No saved server'));
    },
  );

  test('disconnect cancels a fastest server scan before it can switch or reconnect', () async {
    final runtime = _FastestRuntime();
    final pending = Completer<LatencyResult>();
    final candidateBegan = Completer<void>();
    final vpn = VpnController(
      runtime: runtime,
      latencyProbe: (args) async {
        if (args['connected'] == true) {
          return const LatencyResult(state: 'ok', milliseconds: 80);
        }
        if (!candidateBegan.isCompleted) candidateBegan.complete();
        return pending.future;
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    await vpn.connect();
    final scan = vpn.connectFastestServer();
    await candidateBegan.future;
    await vpn.disconnect();
    expect(vpn.testingFastestServer, isFalse);
    await scan.timeout(const Duration(seconds: 2));
    pending.complete(const LatencyResult(state: 'ok', milliseconds: 2));
    await Future<void>.delayed(Duration.zero);

    expect(runtime.started, ['one.example']);
    expect(runtime.stops, 1);
    expect(vpn.selectedProfile?.name, 'One');
    expect(vpn.status.isConnected, isFalse);
  });

  test(
    'Switch fastest uses measured backup delays after a live failure',
    () async {
      final runtime = _FastestRuntime();
      final switched = Completer<void>();
      final tested = <String>[];
      var healthy = true;
      var activeChecks = 0;
      final quickChecks = <bool>[];
      final vpn = VpnController(
        runtime: runtime,
        failoverConfirmationDelay: Duration.zero,
        subscriptionFetcher: (_) async =>
            const SubscriptionResponse(_fastestFixtures),
        latencyProbe: (args) async {
          if (args['connected'] == true) {
            activeChecks++;
            quickChecks.add(args['quick'] == true);
            return healthy
                ? const LatencyResult(state: 'ok', milliseconds: 40)
                : const LatencyResult(state: 'failed');
          }
          final host = _testProbeHost(args);
          tested.add(host);
          return LatencyResult(
            state: 'ok',
            milliseconds: switch (host) {
              'two.example' => 32,
              'three.example' => 16,
              _ => 1,
            },
          );
        },
        countryProbe: () async => null,
      );
      vpn.addListener(() {
        if (vpn.connectionProfile?.name == 'Three' &&
            vpn.status.isConnected &&
            !vpn.failoverInProgress &&
            !switched.isCompleted) {
          switched.complete();
        }
      });
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await vpn.addSubscription(
        name: 'Primary provider',
        url: 'https://example.test/sub',
      );
      await vpn.importProfiles('trojan://test@unrelated.example:443#Unrelated');
      await vpn.connect();
      await vpn.switchFastestServer();
      expect(vpn.connectionVerified, isTrue);
      expect(tested, unorderedEquals(['two.example', 'three.example']));
      healthy = false;
      await vpn.refreshConnectionLatency();
      await switched.future.timeout(const Duration(seconds: 3));

      expect(tested, unorderedEquals(['two.example', 'three.example']));
      expect(activeChecks, greaterThanOrEqualTo(3));
      expect(quickChecks.first, isFalse);
      expect(quickChecks.skip(1), everyElement(isTrue));
      expect(runtime.started, ['one.example', 'three.example']);
      expect(runtime.stops, 1);
      expect(vpn.failoverMessage, contains('Three'));
    },
  );

  test(
    'one transient HTTPS failure does not switch the active server',
    () async {
      final runtime = _FastestRuntime();
      final recovered = Completer<void>();
      var failOnce = false;
      var failed = false;
      var tested = 0;
      final vpn = VpnController(
        runtime: runtime,
        failoverConfirmationDelay: Duration.zero,
        latencyProbe: (args) async {
          if (args['connected'] == true) {
            if (failOnce && !failed) {
              failed = true;
              return const LatencyResult(state: 'failed');
            }
            if (failed && !recovered.isCompleted) recovered.complete();
            return const LatencyResult(state: 'ok', milliseconds: 40);
          }
          tested++;
          return const LatencyResult(state: 'ok', milliseconds: 12);
        },
        countryProbe: () async => null,
      );
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await _importFastestFixtures(vpn);
      await vpn.connect();
      await vpn.switchFastestServer();
      failOnce = true;
      await vpn.refreshConnectionLatency();
      await recovered.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);

      expect(tested, 2);
      expect(runtime.started, ['one.example']);
      expect(runtime.stops, 0);
      expect(vpn.connectionVerified, isTrue);
    },
  );

  test(
    'Switch fastest reports when no measured backups are available',
    () async {
      final runtime = _FastestRuntime();
      final exhausted = Completer<void>();
      var healthy = true;
      var tested = 0;
      final vpn = VpnController(
        runtime: runtime,
        failoverConfirmationDelay: Duration.zero,
        latencyProbe: (args) async {
          if (args['connected'] == true && healthy) {
            return const LatencyResult(state: 'ok', milliseconds: 40);
          }
          if (args['connected'] != true) tested++;
          return const LatencyResult(state: 'failed');
        },
        countryProbe: () async => null,
      );
      vpn.addListener(() {
        if (!vpn.failoverInProgress &&
            vpn.failoverMessage?.contains('No measured backup') == true &&
            !exhausted.isCompleted) {
          exhausted.complete();
        }
      });
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await _importFastestFixtures(vpn);
      await vpn.connect();
      await vpn.switchFastestServer();
      healthy = false;
      await vpn.refreshConnectionLatency();
      await exhausted.future.timeout(const Duration(seconds: 3));

      expect(tested, 2);
      await vpn.refreshConnectionLatency();
      await Future<void>.delayed(Duration.zero);
      expect(tested, 2);
      vpn.stopSwitchFastest();
      expect(vpn.switchFastestEnabled, isFalse);
      expect(vpn.status.isConnected, isTrue);
      expect(runtime.started, ['one.example']);
      expect(runtime.stops, 0);
    },
  );

  test('disconnect cancels Switch fastest while it measures backups', () async {
    final runtime = _FastestRuntime();
    final pending = Completer<LatencyResult>();
    final backupReady = Completer<void>();
    final vpn = VpnController(
      runtime: runtime,
      failoverConfirmationDelay: Duration.zero,
      latencyProbe: (args) async {
        if (args['connected'] == true) {
          return const LatencyResult(state: 'ok', milliseconds: 40);
        }
        if (!backupReady.isCompleted) backupReady.complete();
        return pending.future;
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    await vpn.connect();
    final preparation = vpn.switchFastestServer();
    await backupReady.future.timeout(const Duration(seconds: 3));
    expect(vpn.switchFastestEnabled, isTrue);
    await vpn.disconnect();

    pending.complete(const LatencyResult(state: 'ok', milliseconds: 5));
    await preparation;
    expect(vpn.switchFastestEnabled, isFalse);
    expect(vpn.status.isConnected, isFalse);
    expect(runtime.started, ['one.example']);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    test(
      'automatic failover keeps monitoring a live controller in the background on ${platform.name}',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final runtime = _FastestRuntime();
        final switched = Completer<void>();
        var healthy = true;
        final vpn = VpnController(
          runtime: runtime,
          failoverConfirmationDelay: Duration.zero,
          liveProbeInterval: const Duration(milliseconds: 20),
          latencyProbe: (args) async => args['connected'] == true && !healthy
              ? const LatencyResult(state: 'failed')
              : const LatencyResult(state: 'ok', milliseconds: 25),
          countryProbe: () async => null,
        );
        vpn.addListener(() {
          if (vpn.status.isConnected &&
              vpn.connectionProfile?.name == 'Two' &&
              !switched.isCompleted) {
            switched.complete();
          }
        });
        addTearDown(vpn.dispose);
        await vpn.initialize();
        await _importFastestFixtures(vpn);
        await vpn.connect();
        await vpn.switchFastestServer();
        expect(vpn.connectionVerified, isTrue);

        vpn.setProbeForeground(
          false,
          allowBackgroundFailover: platform == TargetPlatform.android,
        );
        expect(vpn.connectionVerified, isTrue);
        healthy = false;
        await switched.future.timeout(const Duration(seconds: 3));

        expect(runtime.started, ['one.example', 'two.example']);
      },
    );
  }

  test('automatic failover does not replace a tunnel when network protection is latched', () async {
    final runtime = _ProtectedFastestRuntime();
    var healthy = true;
    var candidateChecks = 0;
    final vpn = VpnController(
      runtime: runtime,
      failoverConfirmationDelay: Duration.zero,
      latencyProbe: (args) async {
        if (args['connected'] != true) candidateChecks++;
        return healthy
            ? const LatencyResult(state: 'ok', milliseconds: 25)
            : const LatencyResult(state: 'failed');
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    await vpn.connect();
    await vpn.switchFastestServer();
    expect(vpn.connectionVerified, isTrue);

    runtime.latched = true;
    healthy = false;
    await vpn.refreshConnectionLatency();
    await runtime.latchObserved.future.timeout(const Duration(seconds: 3));
    await Future<void>.delayed(Duration.zero);

    expect(candidateChecks, 2);
    expect(runtime.started, ['one.example']);
    expect(runtime.stops, 0);
  });

  test(
    'normal and one-time Fastest server connections only verify once',
    () async {
      final runtime = _FastestRuntime();
      var liveChecks = 0;
      final vpn = VpnController(
        runtime: runtime,
        liveProbeInterval: const Duration(milliseconds: 10),
        latencyProbe: (args) async {
          if (args['connected'] == true) liveChecks++;
          return const LatencyResult(state: 'ok', milliseconds: 20);
        },
        countryProbe: () async => null,
      );
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await _importFastestFixtures(vpn);
      await vpn.connect();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(liveChecks, 1);
      expect(vpn.switchFastestEnabled, isFalse);

      await vpn.disconnect();
      await vpn.connectFastestServer();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(liveChecks, 2);
      expect(vpn.switchFastestEnabled, isFalse);
      expect(vpn.status.isConnected, isTrue);
    },
  );

  test(
    'a native engine loss switches immediately using existing Real Delay',
    () async {
      final runtime = _FastestRuntime();
      final switched = Completer<void>();
      final tested = <String>[];
      final vpn = VpnController(
        runtime: runtime,
        liveProbeInterval: const Duration(hours: 1),
        latencyProbe: (args) async {
          if (args['connected'] == true) {
            return const LatencyResult(state: 'ok', milliseconds: 35);
          }
          final host = _testProbeHost(args);
          tested.add(host);
          return LatencyResult(
            state: 'ok',
            milliseconds: host == 'three.example' ? 15 : 35,
          );
        },
        countryProbe: () async => null,
      );
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await _importFastestFixtures(vpn);
      await vpn.testProfileLatency(vpn.profiles.last.id);
      await vpn.connect();
      await vpn.switchFastestServer();
      expect(tested, ['three.example']);
      vpn.addListener(() {
        if (vpn.connectionProfile?.name == 'Three' &&
            vpn.status.isConnected &&
            !vpn.failoverInProgress &&
            !switched.isCompleted) {
          switched.complete();
        }
      });
      runtime.events.add(
        const VpnStatus(state: 'error', message: 'Engine exited.'),
      );
      await switched.future.timeout(const Duration(seconds: 3));
      expect(tested, ['three.example']);
      expect(runtime.started, ['one.example', 'three.example']);
      expect(runtime.stops, 0);
    },
  );

  test('fastest server can retry a selected replacement after the old tunnel stays active', () async {
    final runtime = _ReplacementFastestRuntime();
    final vpn = VpnController(
      runtime: runtime,
      latencyProbe: (args) async {
        if (args['connected'] == true) {
          return const LatencyResult(state: 'ok', milliseconds: 80);
        }
        return LatencyResult(
          state: 'ok',
          milliseconds: _testProbeHost(args) == 'two.example' ? 10 : 20,
        );
      },
      countryProbe: () async => null,
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await _importFastestFixtures(vpn);
    await vpn.connect();
    await vpn.connectFastestServer();

    expect(vpn.selectedProfile?.name, 'Two');
    expect(vpn.connectionProfile?.name, 'One');
    expect(vpn.fastestServerMessage, contains('Could not connect'));

    runtime.allowReplace = true;
    await vpn.connectFastestServer();

    expect(vpn.connectionProfile?.name, 'Two');
    expect(runtime.started, ['one.example', 'two.example']);
    expect(runtime.replacements, 2);
    expect(vpn.fastestServerMessage, contains('10 ms'));
  });

  test('latency parser rejects invalid or missing successful timing', () {
    expect(
      LatencyResult.fromMap({'state': 'ok', 'milliseconds': -1}).state,
      'failed',
    );
    expect(LatencyResult.fromMap({'state': 'ok'}).state, 'failed');
    expect(
      LatencyResult.fromMap({'state': 'ok', 'milliseconds': 25}).milliseconds,
      25,
    );
  });
}

class ProbeRuntime extends PreviewVpnRuntime {
  @override
  Future<EngineCapabilities> capabilities() async =>
      const EngineCapabilities(available: true, version: '1.14.4');
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async => const VpnStatus(state: 'connected');
}

class _SystemTileRuntime extends ProbeRuntime {
  final events = StreamController<VpnStatus>.broadcast(sync: true);
  @override
  Stream<VpnStatus> get statuses => events.stream;
  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

const _fastestFixtures =
    'trojan://test@one.example:443#One\n'
    'trojan://test@two.example:443#Two\n'
    'trojan://test@three.example:443#Three';

Future<int> _importFastestFixtures(VpnController vpn) =>
    vpn.importProfiles(_fastestFixtures);

String _testProbeHost(Map<String, dynamic> args) {
  final config = jsonDecode(args['config'] as String) as Map;
  return (config['outbounds'] as List).first['server'] as String;
}

class _FastestRuntime extends _SystemTileRuntime {
  final started = <String>[];
  int stops = 0;

  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    started.add(_testProbeHost({'config': config}));
    return const VpnStatus(state: 'connected');
  }

  @override
  Future<VpnStatus> disconnect() async {
    stops++;
    return const VpnStatus(state: 'disconnected');
  }
}

class _ProtectedFastestRuntime extends _FastestRuntime
    implements ProtectionRuntime {
  bool latched = false;
  final latchObserved = Completer<void>();

  @override
  Future<Map<String, dynamic>> readProtectionStatus() async {
    if (latched && !latchObserved.isCompleted) latchObserved.complete();
    return {'supported': true, 'enabled': true, 'latched': latched};
  }

  @override
  Future<Map<String, dynamic>> setProtection(bool enabled) =>
      readProtectionStatus();

  @override
  Future<void> openProtectionSettings() async {}
}

class _ReplacementFastestRuntime extends _FastestRuntime
    implements ActiveTunnelSwitchRuntime {
  bool allowReplace = false;
  int replacements = 0;

  @override
  Future<VpnStatus> status() async =>
      VpnStatus(state: started.isEmpty ? 'disconnected' : 'connected');

  @override
  Future<VpnStatus> replaceActive({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    replacements++;
    if (!allowReplace) {
      return const VpnStatus(state: 'error', message: 'Replacement rejected.');
    }
    return connect(config: config, appsMode: appsMode, packages: packages);
  }
}
