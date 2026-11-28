import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/profile_backup.dart';
import 'package:raah/core/profile_importer.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/subscription_response.dart';
import 'package:raah/core/subscriptions.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _wg = '''
[Interface]
PrivateKey = AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
Address = 10.8.0.2/32
[Peer]
PublicKey = AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=
Endpoint = vpn.example.com:51820
AllowedIPs = 0.0.0.0/0
''';
const _vless =
    'vless://123e4567-e89b-12d3-a456-426614174000@vpn.example.com:443?security=tls';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final secure = <String, String>{};
  var vaultWrites = 0;

  setUp(() {
    secure.clear();
    vaultWrites = 0;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final args = call.arguments as Map;
          if (call.method == 'read') return secure[args['key']];
          if (call.method == 'write') {
            secure[args['key'] as String] = args['value'] as String;
            if (args['key'] == 'raah.vault.v2') vaultWrites++;
          }
          return null;
        });
  });

  test(
    'ZIP preserves credentials, profile references, and usage offline',
    () async {
      final profile = ProfileImporter.parse(_wg).single;
      final subscription = VpnSubscription(
        id: 'subscription',
        name: 'Private feed',
        url: 'https://vpn.example.com/sub?token=%2B&token=second',
        profileIds: [profile.id, 'deleted-profile'],
        lastUpdated: DateTime.utc(2026, 2, 3),
      );
      final backup = ProfileBackup([profile], [subscription]).encode();
      expect(isBackupFile('download', backup), isTrue);
      final decoded = ProfileBackup.decode(backup);
      expect(decoded.profiles.single.toJson(), profile.toJson());
      expect(decoded.subscriptions.single.profileIds, [profile.id]);
      expect(decoded.subscriptions.single.url, subscription.url);

      final vpn = VpnController(
        runtime: PreviewVpnRuntime(),
        subscriptionFetcher: (_) {
          fail('ZIP restore should not contact the provider.');
        },
      );
      addTearDown(vpn.dispose);
      await vpn.initialize();
      await vpn.saveProfile(profile.copyWith(name: 'Edited locally'));
      expect(await vpn.restoreBackup(backup), (profiles: 1, subscriptions: 1));
      expect(vpn.profiles.first.name, 'Edited locally');
      expect(vpn.subscriptions.single.profileIds.single, vpn.profiles.last.id);
      expect(vpn.selectedProfile?.id, profile.id);
      expect(await vpn.restoreBackup(backup), (profiles: 0, subscriptions: 0));
      final exported = ProfileBackup.decode(await vpn.exportBackup());
      expect(exported.profiles.length, 2);
    },
  );

  test('damaged ZIP never replaces the vault', () async {
    final vpn = VpnController(runtime: PreviewVpnRuntime());
    addTearDown(vpn.dispose);
    await vpn.initialize();
    await vpn.importProfiles(_vless);
    final bytes = await vpn.exportBackup();
    bytes[100] ^= 0xff;
    await expectLater(vpn.restoreBackup(bytes), throwsFormatException);
    expect(vpn.profiles.length, 1);
    expect(vaultWrites, 1);
  });

  test('1,102 dropped files yield to the event loop and commit once', () async {
    final vpn = VpnController(runtime: PreviewVpnRuntime());
    addTearDown(vpn.dispose);
    await vpn.initialize();
    var filesRead = 0;
    final importing = vpn.importFileBatch([
      for (var i = 0; i < 1101; i++)
        () async {
          filesRead++;
          return (name: '$i.conf', bytes: Uint8List.fromList(utf8.encode(_wg)));
        },
      () async => (name: 'broken.bin', bytes: Uint8List.fromList([0xff])),
    ]);
    await Future<void>.delayed(Duration.zero);
    expect(vpn.busy, isTrue);
    expect(filesRead, lessThan(1101));
    expect(await importing, (profiles: 1101, subscriptions: 0, skipped: 1));
    expect(vaultWrites, 1);
    expect(
      ProfileBackup.decode(await vpn.exportBackup()).profiles.length,
      1101,
    );
  });

  test(
    'large provider response and direct imports accept over 1,000 entries',
    () async {
      final links = List.generate(1300, (i) => '$_vless#server-$i').join('\n');
      final provider = await ProfileImporter.parseSubscriptionAsync(
        base64Encode(utf8.encode(links)),
      );
      expect(provider.profiles.length, 1300);
      expect(provider.profiles.last.name, 'server-1299');
      final vpn = VpnController(runtime: PreviewVpnRuntime());
      addTearDown(vpn.dispose);
      await vpn.initialize();
      expect(await vpn.importProfiles(links), 1300);
      expect(vaultWrites, 1);
    },
  );
  test('a provider list can import more than 1,000 subscriptions', () async {
    var fetched = 0;
    final vpn = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (_) async {
        fetched++;
        return const SubscriptionResponse(_vless);
      },
    );
    addTearDown(vpn.dispose);
    await vpn.initialize();
    final list = List.generate(
      1005,
      (i) => 'https://example.com/sub/$i',
    ).join('\n');
    expect(await vpn.importProfiles(list), 1005);
    expect(fetched, 1005);
    expect(vpn.subscriptions.length, 1005);
    expect(vaultWrites, 1);
    final backup = await vpn.exportBackup();
    expect(ProfileBackup.decode(backup).subscriptions.length, 1005);
  });
}
