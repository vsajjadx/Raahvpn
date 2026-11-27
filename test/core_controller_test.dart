import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/models.dart';

class _Runtime implements VpnRuntime {
  final events = StreamController<VpnStatus>.broadcast();
  bool available = true;
  int starts = 0;
  int stops = 0;
  VpnStatus stopResult = const VpnStatus(state: 'disconnected');
  Map<String, dynamic>? receivedConfig;
  List<String>? receivedPackages;
  String? receivedMode;
  @override
  Stream<VpnStatus> get statuses => events.stream;
  @override
  Future<EngineCapabilities> capabilities() async =>
      EngineCapabilities(available: available, version: '1.14.4');
  @override
  Future<VpnStatus> status() async => const VpnStatus(state: 'disconnected');
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    starts++;
    receivedConfig = jsonDecode(config) as Map<String, dynamic>;
    receivedPackages = packages;
    receivedMode = appsMode;
    return VpnStatus(state: 'connected', startedAt: DateTime.now());
  }

  @override
  Future<VpnStatus> disconnect() async {
    stops++;
    return stopResult;
  }

  @override
  Future<List<InstalledApp>> listApps() async => [];
  @override
  Future<void> dispose() => events.close();
}

class _DelayedRuntime extends _Runtime {
  final pending = <Completer<VpnStatus>>[];
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) {
    starts++;
    final completer = Completer<VpnStatus>();
    pending.add(completer);
    return completer.future;
  }
}

class _TileRuntime extends _Runtime implements QuickSettingsRuntime {
  Map<String, dynamic>? tileConfig;

  @override
  Future<void> saveQuickSettingsProfile({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    tileConfig = jsonDecode(config) as Map<String, dynamic>;
  }

  @override
  Future<void> clearQuickSettingsProfile() async {
    tileConfig = null;
  }
}

class _ReplacingRuntime extends _Runtime implements ActiveTunnelSwitchRuntime {
  int replacements = 0;

  @override
  Future<VpnStatus> replaceActive({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    replacements++;
    receivedConfig = jsonDecode(config) as Map<String, dynamic>;
    return const VpnStatus(state: 'connected');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Map<String, String> secure;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    secure = {};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = Map<String, dynamic>.from(call.arguments as Map);
          if (call.method == 'read') return secure[args['key']];
          if (call.method == 'write') {
            secure[args['key'] as String] = args['value'] as String;
            return null;
          }
          return null;
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  test('Quick Settings can start the selected profile after edits', () async {
    final runtime = _TileRuntime();
    final controller = VpnController(runtime: runtime);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.importProfiles(
      'trojan://pass@first.example.com:443\n'
      'trojan://pass@second.example.com:443',
    );
    expect(runtime.tileConfig!['outbounds'][0]['server'], 'first.example.com');
    final next = controller.profiles.last;
    await controller.selectProfile(next.id);
    expect(runtime.tileConfig!['outbounds'][0]['server'], 'second.example.com');
    await controller.updateSettings(const VpnSettings(mtu: 1400));
    expect(runtime.tileConfig!['inbounds'][0]['mtu'], 1400);
    expect(runtime.starts, 0);
  });

  test('corrupt stored credentials are preserved and writes blocked', () async {
    secure['raah.profiles.v1'] = 'corrupted-data';
    final controller = VpnController(runtime: _Runtime());
    await controller.initialize();
    expect(controller.ready, true);
    expect(controller.bootError, isNotNull);
    await expectLater(
      controller.importProfiles('trojan://pass@example.com:443'),
      throwsFormatException,
    );
    expect(secure['raah.profiles.v1'], 'corrupted-data');
    controller.dispose();
  });
  test('a malformed subscription import is atomic', () async {
    final controller = VpnController(runtime: _Runtime());
    await controller.initialize();
    await expectLater(
      controller.importProfiles(
        'trojan://pass@example.com:443\nvless://invalid@example.com:443',
      ),
      throwsFormatException,
    );
    expect(controller.profiles, isEmpty);
    expect(secure, isEmpty);
    controller.dispose();
  });
  test('selecting another profile replaces the active connection', () async {
    final runtime = _Runtime();
    final controller = VpnController(runtime: runtime);
    await controller.initialize();
    await controller.importProfiles(
      'trojan://secret@old.example:443#Old\ntrojan://secret@new.example:443#New',
    );
    await controller.connect();
    final target = controller.profiles.last;
    await controller.selectProfile(target.id);

    expect(runtime.stops, 1);
    expect(runtime.starts, 2);
    expect(controller.connectionProfile, same(target));
    expect(controller.status.isConnected, isTrue);
    final outbound = (runtime.receivedConfig!['outbounds'] as List).first;
    expect(outbound['server'], 'new.example');
    await controller.selectProfile(target.id);
    expect(runtime.starts, 2);
    controller.dispose();
  });

  test('an Android replacement keeps the foreground service running', () async {
    final runtime = _ReplacingRuntime();
    final controller = VpnController(runtime: runtime);
    await controller.initialize();
    await controller.importProfiles(
      'trojan://secret@old.example:443#Old\ntrojan://secret@new.example:443#New',
    );
    await controller.connect();
    final target = controller.profiles.last;
    await controller.selectProfile(target.id);
    expect(runtime.stops, 0);
    expect(runtime.starts, 1);
    expect(runtime.replacements, 1);
    expect(controller.connectionProfile, same(target));
    expect(controller.status.isConnected, isTrue);
    controller.dispose();
  });

  test(
    'switch does not start another tunnel if the old one cannot stop',
    () async {
      final runtime = _Runtime();
      final controller = VpnController(runtime: runtime);
      await controller.initialize();
      await controller.importProfiles(
        'trojan://secret@old.example:443#Old\ntrojan://secret@new.example:443#New',
      );
      await controller.connect();
      final target = controller.profiles.last;
      runtime.stopResult = const VpnStatus(state: 'connected');
      await controller.selectProfile(target.id);

      expect(runtime.starts, 1);
      expect(controller.status.state, 'error');
      expect(controller.busy, isFalse);
      controller.dispose();
    },
  );
  test(
    'cancel stops pending startup and ignores late completion and event',
    () async {
      final runtime = _DelayedRuntime();
      final controller = VpnController(runtime: runtime);
      await controller.initialize();
      await controller.importProfiles('trojan://secret@example.com:443');
      final connecting = controller.connect();
      expect(controller.status.isConnecting, true);
      await controller.disconnect();
      expect(controller.status.state, 'disconnected');
      expect(controller.busy, false);
      runtime.pending.single.complete(const VpnStatus(state: 'connected'));
      runtime.events.add(const VpnStatus(state: 'connected'));
      await connecting;
      await Future<void>.delayed(Duration.zero);
      expect(controller.status.state, 'disconnected');
      expect(controller.busy, false);
      controller.dispose();
    },
  );
  test(
    'obsolete completion cannot reset a newer connection operation',
    () async {
      final runtime = _DelayedRuntime();
      final controller = VpnController(runtime: runtime);
      await controller.initialize();
      await controller.importProfiles('trojan://secret@example.com:443');
      final first = controller.connect();
      await controller.disconnect();
      final second = controller.connect();
      runtime.pending.first.complete(const VpnStatus(state: 'connected'));
      await first;
      expect(controller.status.isConnecting, true);
      expect(controller.busy, true);
      runtime.pending.last.complete(const VpnStatus(state: 'connected'));
      await second;
      expect(controller.status.isConnected, true);
      await controller.disconnect();
      controller.dispose();
    },
  );
  test('invalid editor save preserves original credentials and valid save preserves identity', () async {
    final controller = VpnController(runtime: _Runtime());
    await controller.initialize();
    await controller.importProfiles('trojan://original-secret@example.com:443');
    final original = controller.selectedProfile!;
    final before = secure['raah.profiles.v1'];
    await expectLater(
      controller.updateProfileConfig(original.id, '{"outbounds":[]}'),
      throwsFormatException,
    );
    expect(secure['raah.profiles.v1'], before);
    expect(controller.selectedProfile!.id, original.id);
    final edited = jsonDecode(original.exportConfig()) as Map<String, dynamic>;
    (edited['outbounds'] as List).single['server'] = 'edited.example.com';
    await controller.updateProfileConfig(
      original.id,
      jsonEncode(edited),
      name: 'Edited',
    );
    expect(controller.selectedProfile!.id, original.id);
    expect(controller.selectedProfile!.importedAt, original.importedAt);
    expect(controller.selectedProfile!.server, 'edited.example.com');
    expect(controller.selectedProfile!.name, 'Edited');
    controller.dispose();
  });
  test('connection unavailable never calls engine connect', () async {
    final runtime = _Runtime()..available = false;
    final controller = VpnController(runtime: runtime);
    await controller.initialize();
    await controller.importProfiles('trojan://pass@example.com:443');
    await controller.connect();
    expect(runtime.starts, 0);
    expect(controller.status.state, 'error');
    controller.dispose();
  });
  test('connection compiles policy, persists no credentials in preferences and locks edits', () async {
    final runtime = _Runtime();
    final controller = VpnController(runtime: runtime);
    await controller.initialize();
    await controller.importProfiles('trojan://secret-password@example.com:443');
    await controller.updateSettings(
      const VpnSettings(
        routingMode: RoutingMode.exclude,
        apps: [AppRule(id: 'game.exe', name: 'Game')],
      ),
    );
    await controller.connect();
    expect(controller.status.isConnected, true);
    expect(runtime.starts, 1);
    expect(runtime.receivedMode, 'exclude');
    expect(runtime.receivedPackages, ['game.exe']);
    expect((runtime.receivedConfig!['inbounds'] as List).single['type'], 'tun');
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getKeys().any(
        (k) =>
            (preferences.get(k)?.toString() ?? '').contains('secret-password'),
      ),
      false,
    );
    await expectLater(
      controller.deleteProfile(controller.selectedProfile!.id),
      throwsFormatException,
    );
    final activeProfile = controller.connectionProfile;
    await controller.importProfiles('trojan://backup@backup.example:443');
    expect(controller.profiles, hasLength(2));
    expect(controller.connectionProfile, same(activeProfile));
    expect(controller.status.isConnected, isTrue);
    expect(runtime.starts, 1);
    await controller.disconnect();
    expect(controller.status.state, 'disconnected');
    controller.dispose();
  });
}
