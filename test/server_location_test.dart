import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/models.dart';
import 'package:raah/ui/server_location.dart';

VpnProfile profile(
  String name, {
  String server = '',
  Map<String, dynamic> config = const {},
}) => VpnProfile(
  id: 'location-fixture',
  name: name,
  protocol: 'vless',
  server: server,
  port: 443,
  config: config,
  importedAt: DateTime(2026),
);

void main() {
  test(
    'Seoul resolves to a local Korean flag but never verified geolocation',
    () {
      final location = resolveServerLocation(profile('Seoul 01'));
      expect(location.countryCode, 'KR');
      expect(location.label, 'South Korea');
      expect(location.source, 'name');
      expect(location.verified, false);
      expect(location.assetPath, 'assets/flags/kr.png');
      expect(location.description, contains('unverified'));
    },
  );
  test('explicit alpha2 metadata wins and legacy UK alias is supported', () {
    final value = profile(
      'Seoul',
      config: {'countryCode': 'de', 'country': 'US'},
    );
    expect(resolveServerLocation(value).countryCode, 'DE');
    expect(
      resolveServerLocation(value, explicitCountryCode: ' ca ').countryCode,
      'CA',
    );
    expect(resolveServerLocation(value).source, 'metadata');
    expect(
      resolveServerLocation(profile('London', config: {'country': 'UK'}))
          .countryCode,
      'GB',
    );
    expect(
      resolveServerLocation(profile('Seoul', config: {'countryCode': 'ZZ'}))
          .countryCode,
      'KR',
    );
  });
  test(
    'bounded inference avoids country codes inside words and ambiguous names',
    () {
      expect(resolveServerLocation(profile('RUSSIA')).countryCode, 'RU');
      expect(resolveServerLocation(profile('[in] Mumbai')).countryCode, 'IN');
      for (final name in [
        'USSR',
        'Indianapolis',
        'reparisian',
        'No VPN',
        'Berlin / Seoul',
        'DE / US fallback',
      ]) {
        expect(
          resolveServerLocation(profile(name)).countryCode,
          isNull,
          reason: name,
        );
      }
    },
  );
  test('hostname hints stay bounded and country TLD alone is insufficient', () {
    final seoul = resolveServerLocation(
      profile('Personal', server: 'seoul-01.example.com'),
    );
    expect(seoul.countryCode, 'KR');
    expect(seoul.source, 'host');
    expect(
      resolveServerLocation(profile('Personal', server: 'us-east.example.com'))
          .countryCode,
      'US',
    );
    for (final host in [
      'example.kr',
      'example.io',
      'fusion.example.com',
      '203.0.113.1',
      '2001:db8::1',
    ]) {
      expect(
        resolveServerLocation(profile('Personal', server: host)).countryCode,
        isNull,
        reason: host,
      );
    }
  });
  testWidgets('known flag loads a bundled PNG without emoji font support', (
    tester,
  ) async {
    final bytes = await rootBundle.load('assets/flags/kr.png');
    expect(bytes.buffer.asUint8List(bytes.offsetInBytes, 8), [
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
    ]);
    final location = resolveServerLocation(profile('Seoul'));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ServerFlag(location: location)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    expect(find.byIcon(Icons.public_rounded), findsNothing);
    expect(find.byTooltip(location.description), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('unknown location uses a globe', (tester) async {
    final location = resolveServerLocation(
      profile('Personal', server: 'example.com'),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ServerFlag(location: location)),
      ),
    );
    expect(find.byIcon(Icons.public_rounded), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });
}
