import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/controller.dart';
import 'package:raah/core/qr_import.dart';
import 'package:raah/core/runtime_web.dart';
import 'package:raah/core/subscription_response.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<Uint8List> fixture(String name) =>
    File('test/fixtures/$name').readAsBytes();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('a PNG QR profile reaches the ordinary profile importer', () async {
    final controller = VpnController(runtime: PreviewVpnRuntime());
    addTearDown(controller.dispose);
    await controller.initialize();

    final text = await decodeQrImage(await fixture('qr_profile.png'));
    expect(await controller.importProfiles(text), 1);
    final profile = controller.profiles.single;
    expect(profile.protocol, 'vless');
    expect(profile.name, 'QR profile');
    expect(profile.server, 'example.com');
    expect(profile.port, 443);
  });

  test('an inverted JPEG QR URL follows the subscription flow', () async {
    final controller = VpnController(
      runtime: PreviewVpnRuntime(),
      subscriptionFetcher: (url) async {
        expect(url, 'https://profiles.example.net/list?token=sample');
        return const SubscriptionResponse(
          'trojan://example-password@vpn.example.net:443#QR%20subscription',
        );
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final text = await decodeQrImage(await fixture('qr_subscription.jpg'));
    expect(await controller.importProfiles(text), 1);
    expect(controller.subscriptions.single.profileIds, [
      controller.profiles.single.id,
    ]);
    expect(controller.profiles.single.name, 'QR subscription');
  });

  test('a small logo QR with colored finders decodes from an image', () async {
    final text = await decodeQrImage(await fixture('qr_small_logo.png'));
    expect(
      text,
      'https://profiles.example.net/app/subscription?token=synthetic-qr-test',
    );
  });

  test('an image without a QR code is rejected', () async {
    await expectLater(
      decodeQrImage(await fixture('qr_blank.png')),
      throwsFormatException,
    );
  });

  test('unreadable image data is rejected', () async {
    await expectLater(
      decodeQrImage(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
  });
}
