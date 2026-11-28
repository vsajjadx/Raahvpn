import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/profile_importer.dart';
import 'package:raah/core/qr_share.dart';
import 'package:raah/core/shared_entry.dart';
import 'package:raah/core/subscriptions.dart';
import 'package:zxing2/qrcode.dart';

void main() {
  test('shared file and link preserve profile name and credentials', () {
    final original = ProfileImporter.parse(
      'l2tp://alice:p%40ss@vpn.example.com?psk=secret%2Bkey',
      name: 'برنامه Office',
    ).single;
    final share = SharedEntry.profile(original);

    for (final input in [share.fileContents, share.link]) {
      final imported = ProfileImporter.parse(input).single;
      expect(imported.name, original.name);
      expect(imported.id, isNot(original.id));
      expect(imported.config, original.config);
    }
  });

  test('a shared subscription preserves the full URL and its display name', () {
    const original = VpnSubscription(
      id: 'internal-id',
      name: 'ارائه‌دهنده',
      url: 'https://provider.example:8443/?token=abc%2F%2Ba&token=b',
      profileIds: ['internal-profile'],
    );
    final share = SharedEntry.subscription(original);
    for (final input in [share.fileContents, share.link]) {
      final imported = SharedEntry.tryParse(input)!;
      expect(imported.name, original.name);
      expect(imported.subscriptionUrl, original.url);
    }
    final json = jsonDecode(share.fileContents) as Map;
    expect(json.keys, unorderedEquals(['raah_share', 'name', 'subscription']));
  });

  test(
    'direct sharing preserves source URLs and uses JSON for legacy profiles',
    () {
      const text = 'trojan://p%40ss@vpn.example:443#Office%20Server';
      final profile = ProfileImporter.parse(text).single
          .copyWith(name: 'Renamed');
      expect(SharedEntry.profile(profile).shareText, text);
      final roundTrip = ProfileImporter.parse(
        SharedEntry.profile(profile).fileContents,
      ).single;
      expect(SharedEntry.profile(roundTrip).shareText, text);
      final edited = ProfileImporter.validateConfig(
        profile.exportConfig().replaceFirst('vpn.example', 'new.example'),
        original: profile,
      );
      expect(SharedEntry.profile(edited).directLink, isNull);
      expect(jsonDecode(SharedEntry.profile(edited).shareText), edited.config);

      const original =
          'https://provider.example/access?token=abc%2fb#My%20Plan';
      final entry = SharedEntry.subscription(
        const VpnSubscription(
          id: 'provider',
          name: 'My Plan',
          url: 'https://provider.example/access?token=abc%2Fb',
          sourceUrl: original,
        ),
      );
      expect(entry.shareText, original);
    },
  );

  test('malformed Raah links and unsupported versions fail safely', () {
    expect(
      () => SharedEntry.tryParse('raah://share/v1/@@'),
      throwsFormatException,
    );
    expect(
      () => SharedEntry.tryParse('{"raah_share":2,"name":"Example"}'),
      throwsFormatException,
    );
    expect(SharedEntry.tryParse('{"type":"tor"}'), isNull);
  });

  test('QR text can be read and imported as the original profile', () {
    final profile = ProfileImporter.parse(
      'trojan://p%40ss@vpn.example:443#دفتر',
    ).single;
    final share = SharedEntry.profile(profile);
    final modules = encodeShareQr(share.shareText)!;
    const quietZone = 4;
    const pixelsPerModule = 5;
    final size = (modules.length + quietZone * 2) * pixelsPerModule;
    final pixels = Int32List(size * size);
    for (var y = 0; y < size; y++) {
      final moduleY = y ~/ pixelsPerModule - quietZone;
      for (var x = 0; x < size; x++) {
        final moduleX = x ~/ pixelsPerModule - quietZone;
        final isDark =
            moduleY >= 0 &&
            moduleY < modules.length &&
            moduleX >= 0 &&
            moduleX < modules.length &&
            modules[moduleY][moduleX] == 1;
        pixels[y * size + x] = isDark ? 0 : 0xffffff;
      }
    }
    final source = RGBLuminanceSource(size, size, pixels);
    final decoded = QRCodeReader().decode(
      BinaryBitmap(HybridBinarizer(source)),
    );
    expect(decodedQrText(decoded), share.shareText);
    expect(
      ProfileImporter.parse(decodedQrText(decoded)).single.config,
      profile.config,
    );
  });

  test('QR encoding enforces its byte-mode size limit', () {
    expect(encodeShareQr('a' * maxShareQrCharacters), isNotNull);
    expect(encodeShareQr('a' * (maxShareQrCharacters + 1)), isNull);
  });
}
