import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/shared_entry.dart';
import 'package:raah/core/subscription_response.dart';
import 'package:raah/core/subscriptions.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  late Map<String, String> secure;
  setUp(() {
    secure = {};
    SharedPreferences.setMockInitialValues({});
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
  test('import detects a subscription URL and decodes its profiles', () async {
    final controller = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (url) async {
        expect(url, 'https://example.com/sub/token');
        return SubscriptionResponse(
          base64Encode(
            utf8.encode(
              'vless://11111111-1111-4111-8111-111111111111@one.example:443?security=tls#One\n'
              'trojan://password@two.example:443#Two',
            ),
          ),
        );
      },
    );
    await controller.initialize();
    expect(
      await controller.importProfiles('https://example.com/sub/token#My%20VPN'),
      2,
    );
    expect(controller.subscriptions.single.name, 'My VPN');
    expect(controller.profiles.map((p) => p.protocol), ['vless', 'trojan']);
    expect(controller.profiles.map((p) => p.name), ['One', 'Two']);
    await expectLater(
      controller.importProfiles('https://example.com/sub/token#Other'),
      throwsFormatException,
    );
    expect(controller.profiles.length, 2);
    controller.dispose();
  });

  test(
    'Raah files and links import subscription URLs through the provider',
    () async {
      const direct = VpnSubscription(
        id: 'first',
        name: 'Office',
        url: 'https://provider.example:8443/',
      );
      const tokenized = VpnSubscription(
        id: 'second',
        name: 'Travel',
        url: 'https://provider.example/?token=%2F%2Ba&token=b',
      );
      final fetched = <String>[];
      final controller = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (url) async {
          fetched.add(url);
          return const SubscriptionResponse(
            'trojan://test@vpn.example:443#VPN',
          );
        },
      );
      addTearDown(controller.dispose);
      await controller.initialize();
      expect(
        await controller.importProfiles(SharedEntry.subscription(direct).link),
        1,
      );
      expect(
        await controller.importProfiles(
          SharedEntry.subscription(tokenized).fileContents,
        ),
        1,
      );
      expect(fetched, [direct.url, tokenized.url]);
      expect(controller.subscriptions.map((item) => item.name), [
        direct.name,
        tokenized.name,
      ]);
    },
  );

  test(
    'a second subscription can include unsupported entries and comments',
    () async {
      final controller = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (url) async => url.endsWith('/first')
            ? const SubscriptionResponse('trojan://first@one.example:443#One')
            : SubscriptionResponse(
                base64Encode(
                  utf8.encode(
                    '# Provider announcement\n'
                    'provider-unknown://unsupported.example\n'
                    'vmess://invalid\n'
                    'trojan://second@two.example:443#Two',
                  ),
                ),
              ),
      );
      await controller.initialize();
      await controller.addSubscription(
        name: 'First',
        url: 'https://example.com/first',
      );
      await controller.addSubscription(
        name: 'Second',
        url: 'https://example.com/second',
      );
      expect(controller.subscriptions.map((s) => s.name), ['First', 'Second']);
      expect(controller.profiles.map((p) => p.server), [
        'one.example',
        'two.example',
      ]);
      expect(
        controller.subscriptions.map((s) => s.profileIds.single).toSet(),
        hasLength(2),
      );
      controller.dispose();
    },
  );

  test(
    'refresh reconnects the active profile when its server changes',
    () async {
      const firstUrl = 'https://example.com/first';
      const secondUrl = 'https://example.com/second';
      final requests = <String>[];
      var changed = false;
      final runtime = _ConnectedRuntime();
      final controller = VpnController(
        runtime: runtime,
        subscriptionFetcher: (url) async {
          requests.add(url);
          if (url == firstUrl) {
            return const SubscriptionResponse(
              'trojan://first@one.example:443#One',
            );
          }
          return SubscriptionResponse(
            changed
                ? 'trojan://second@changed.example:443#Two\n'
                      'trojan://other@extra.example:443#Extra'
                : 'trojan://second@two.example:443#Two',
            usage: SubscriptionUsage(
              usedBytes: changed ? 3072 : 1024,
              totalBytes: 4096,
            ),
          );
        },
      );
      await controller.initialize();
      await controller.addSubscription(name: 'First', url: firstUrl);
      await controller.addSubscription(name: 'Second', url: secondUrl);
      final first = controller.subscriptions.first;
      final second = controller.subscriptions.last;
      await controller.selectProfile(second.profileIds.single);
      expect(controller.selectedSubscription?.id, second.id);
      await controller.connect();
      changed = true;
      await controller.refreshSubscription(controller.selectedSubscription!.id);
      expect(requests, [firstUrl, secondUrl, secondUrl]);
      expect(controller.subscriptions.first, same(first));
      expect(controller.selectedSubscription?.usage?.usedBytes, 3072);
      expect(controller.selectedSubscription?.profileIds, hasLength(2));
      expect(controller.status.isConnected, isTrue);
      expect(controller.connectionProfile?.server, 'changed.example');
      expect(runtime.starts, 2);
      expect(controller.selectedProfile?.server, 'changed.example');
      await controller.disconnect();
      expect(controller.connectionProfile?.server, 'changed.example');
      final reopened = VpnController(runtime: PreviewVpnRuntime());
      await reopened.initialize();
      expect(reopened.selectedSubscription?.usage?.usedBytes, 3072);
      expect(reopened.selectedProfile?.server, 'changed.example');
      controller.dispose();
      reopened.dispose();
    },
  );

  test(
    'refresh updates a connected profile label without reopening the tunnel',
    () async {
      var label = 'Old';
      final runtime = _ConnectedRuntime();
      final controller = VpnController(
        runtime: runtime,
        subscriptionFetcher: (_) async =>
            SubscriptionResponse('trojan://secret@server.example:443#$label'),
      );
      await controller.initialize();
      await controller.addSubscription(
        name: 'Provider',
        url: 'https://example.com/provider',
      );
      await controller.connect();
      label = 'Updated';
      await controller.refreshSubscription(controller.selectedSubscription!.id);
      expect(controller.connectionProfile?.name, 'Updated');
      expect(controller.status.isConnected, isTrue);
      expect(runtime.starts, 1);
      controller.dispose();
    },
  );

  test(
    'quota label changes preserve distinct duplicate server profile IDs',
    () async {
      const link = 'trojan://same@same.example:443';
      var body = '$link#Old quota\n$link#Server\n$link#Server';
      final controller = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (_) async => SubscriptionResponse(body),
      );
      await controller.initialize();
      await controller.addSubscription(
        name: 'Provider',
        url: 'https://example.com/provider',
      );
      final first = controller.subscriptions.single;
      await controller.selectProfile(first.profileIds.last);
      body = '$link#New quota\n$link#Server\n$link#Server';
      await controller.refreshSubscription(first.id);
      expect(controller.subscriptions.single.profileIds, first.profileIds);
      expect(controller.subscriptions.single.profileIds.toSet(), hasLength(3));
      expect(controller.profiles.first.name, 'New quota');
      expect(controller.selectedProfile?.id, first.profileIds.last);
      controller.dispose();
    },
  );

  test('subscription import failure never saves the URL as a proxy', () async {
    final controller = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (_) async =>
          const SubscriptionResponse('<html>Service unavailable</html>'),
    );
    await controller.initialize();
    await expectLater(
      controller.importProfiles('https://example.com/sub/token'),
      throwsFormatException,
    );
    expect(controller.profiles, isEmpty);
    expect(controller.subscriptions, isEmpty);
    controller.dispose();
  });

  test('explicit HTTPS proxy credentials remain a manual profile', () async {
    final controller = VpnController(runtime: PreviewVpnRuntime());
    await controller.initialize();
    await controller.importProfiles(
      'https://user:password@proxy.example:443#Proxy',
    );
    expect(controller.profiles.single.protocol, 'http');
    expect(controller.subscriptions, isEmpty);
    controller.dispose();
  });

  test('subscriptions atomically replace managed profiles and preserve manual profiles on failure', () async {
    var body = 'trojan://managed-password@first.example:443#Managed';
    final controller = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (_) async => SubscriptionResponse(body),
    );
    await controller.initialize();
    await controller.importProfiles(
      'trojan://manual-password@manual.example:443#Manual',
    );
    await controller.addSubscription(
      name: 'Private provider',
      url: 'https://example.com/list?token=short-secret',
    );
    final subscription = controller.subscriptions.single;
    final managedId = subscription.profileIds.single;
    expect(controller.profiles.length, 2);
    body = 'bad://not-a-valid-provider';
    await expectLater(
      controller.refreshSubscription(subscription.id),
      throwsFormatException,
    );
    expect(controller.profiles.any((p) => p.id == managedId), isTrue);
    expect(controller.subscriptions.single.lastError, isNotNull);
    body = 'trojan://replacement-password@second.example:443#New';
    await controller.refreshSubscription(subscription.id);
    expect(
      controller.profiles.map((p) => p.server),
      containsAll(['manual.example', 'second.example']),
    );
    expect(controller.profiles.any((p) => p.id == managedId), isFalse);
    expect(controller.subscriptions.single.lastError, isNull);
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getKeys().any(
        (k) => (preferences.get(k)?.toString() ?? '').contains('short-secret'),
      ),
      isFalse,
    );
    expect(
      secure['raah.vault.v2'],
      contains('short-secret'),
    ); // The only persistent value is sent to the OS secure store.
    final second = VpnController(runtime: PreviewVpnRuntime());
    await second.initialize();
    expect(second.subscriptions.single.url, subscription.url);
    expect(second.profiles.length, 2);
    await second.deleteSubscription(subscription.id, removeProfiles: false);
    expect(second.subscriptions, isEmpty);
    expect(second.profiles.length, 2);
    controller.dispose();
    second.dispose();
  });
  test('a broken new subscription leaves existing vault unchanged', () async {
    final controller = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (_) async =>
          const SubscriptionResponse('vmess://invalid'),
    );
    await controller.initialize();
    await controller.importProfiles('trojan://manual@manual.example:443');
    final previous = secure['raah.vault.v2'];
    await expectLater(
      controller.addSubscription(
        name: 'Invalid',
        url: 'https://example.com/list',
      ),
      throwsFormatException,
    );
    expect(secure['raah.vault.v2'], previous);
    expect(controller.subscriptions, isEmpty);
    expect(controller.profiles.length, 1);
    controller.dispose();
  });
  test(
    'pending subscription fetch locks edits and returns to editable state',
    () async {
      final response = Completer<SubscriptionResponse>();
      final controller = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (_) => response.future,
      );
      await controller.initialize();
      final pending = controller.addSubscription(
        name: 'Provider',
        url: 'https://example.com',
      );
      expect(controller.subscriptionsBusy, isTrue);
      await expectLater(
        controller.importProfiles('trojan://manual@example.com:443'),
        throwsFormatException,
      );
      response.complete(
        const SubscriptionResponse('trojan://pass@example.com:443'),
      );
      await pending;
      expect(controller.busy, isFalse);
      expect(controller.profiles.length, 1);
      controller.dispose();
    },
  );
  test('diagnostics redact URLs, short credentials, bearer values and stored profile secrets', () async {
    final runtime = _DiagnosticRuntime();
    final controller = VpnController(runtime: runtime);
    await controller.initialize();
    await controller.importProfiles(
      'trojan://hidden-profile-password@private.example:443',
    );
    runtime.events.add(
      const VpnStatus(
        state: 'error',
        message: 'password=shortSecret token=abc Authorization: Bearer tokenSecret\nhttps://example.com/?secret=urlSecret',
      ),
    );
    await Future<void>.delayed(Duration.zero);
    final exported = controller.exportDiagnostics();
    jsonDecode(exported);
    for (final secret in [
      'shortSecret',
      'tokenSecret',
      'urlSecret',
      'hidden-profile-password',
      'private.example',
    ]) {
      expect(exported, isNot(contains(secret)));
    }
    controller.dispose();
  });
}

class _DiagnosticRuntime extends PreviewVpnRuntime {
  final events = StreamController<VpnStatus>.broadcast();
  @override
  Stream<VpnStatus> get statuses => events.stream;
  @override
  Future<void> dispose() async {
    await events.close();
    await super.dispose();
  }
}

class _ConnectedRuntime extends PreviewVpnRuntime {
  int starts = 0;
  @override
  Future<EngineCapabilities> capabilities() async =>
      const EngineCapabilities(available: true);
  @override
  Future<VpnStatus> connect({
    required String config,
    required String appsMode,
    required List<String> packages,
  }) async {
    starts++;
    return const VpnStatus(state: 'connected');
  }
}
