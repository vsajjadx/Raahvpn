import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/ip_map_data.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'offline map locates a public IPv4 address and its IPv4-mapped form',
    () async {
      final data = IpMapData();
      final point = (await data.locate('1.0.0.1'))!;
      expect(point.center.latitude, closeTo(-27.48, .01));
      expect(point.center.longitude, closeTo(153.02, .01));
      expect(point.tiles, isNotEmpty);
      expect(
        point.tiles.any((tile) => (tile.layers[4] as List).isNotEmpty),
        isTrue,
      );
      final mapped = (await data.locate('::ffff:1.0.0.1'))!;
      expect(mapped.center.latitude, point.center.latitude);
      expect(mapped.center.longitude, point.center.longitude);
    },
  );

  test('the city point and country are read from the same IP range', () async {
    final scene = (await IpMapData().locate('85.93.2.163'))!;
    expect(scene.countryCode, 'DE');
    expect(scene.center.latitude, closeTo(48.90, .01));
    expect(scene.center.longitude, closeTo(13.18, .01));
    expect(scene.overview, isNotEmpty);
  });

  test(
    'offline map locates an IPv6 address and omits unsupported locations',
    () async {
      final data = IpMapData();
      final scene = await data.locate('2001:4860:4860::8888');
      expect(scene?.countryCode, 'CA');
      expect(scene?.center.latitude, closeTo(45.50, .01));
      expect(scene?.center.longitude, closeTo(-73.57, .01));
      for (final ip in [
        '10.0.0.1',
        '192.0.2.42',
        '2001:db8::77',
        '127.0.0.1',
        'not-an-ip',
      ]) {
        expect(await data.locate(ip), isNull, reason: ip);
      }
    },
  );
}
