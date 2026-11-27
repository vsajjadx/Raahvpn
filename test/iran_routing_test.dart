import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/config_builder.dart';
import 'package:raah/core/iran_routing.dart';
import 'package:raah/core/models.dart';
import 'package:raah/core/profile_importer.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Iran bypass is opt-in and survives saving and loading', () {
    expect(VpnSettings.fromJson({}).bypassIran, false);
    final saved = const VpnSettings().copyWith(bypassIran: true).toJson();
    expect(VpnSettings.fromJson(saved).bypassIran, true);
    expect(VpnSettings.fromJson(saved).usesDirectRouting, true);
  });

  test('Iran rules apply on both platforms only when enabled', () async {
    final data = await IranRouting.load();
    final profile = ProfileImporter.parse(
      'vless://12345678-1234-1234-1234-123456789012@example.net:443',
    ).single;
    for (final platform in ['android', 'windows']) {
      final disabled = ConfigBuilder.build(
        profile,
        const VpnSettings(),
        platform: platform,
        iranRouting: data,
      );
      expect(disabled['route']['rule_set'], isNull);
      expect(disabled['dns']['rules'], isNull);

      final enabled = ConfigBuilder.build(
        profile,
        const VpnSettings(bypassIran: true, ipv6: false),
        platform: platform,
        iranRouting: data,
      );
      final route = enabled['route'] as Map;
      final rules = route['rules'] as List;
      final sets = route['rule_set'] as List;
      expect(
        sets.first['rules'][0]['domain_suffix'],
        containsAll(['ir', 'xn--mgba3a4f16a', 'digikala.com']),
      );
      final prefixes = sets.last['rules'][0]['ip_cidr'] as List;
      expect(prefixes.any((prefix) => prefix.contains('.')), true);
      expect(prefixes.any((prefix) => prefix.contains(':')), true);
      expect(
        rules.singleWhere((rule) => rule['rule_set'] != null),
        {
          'rule_set': [IranRouting.domains, IranRouting.addresses],
          'action': 'route',
          'outbound': IranRouting.direct,
        },
      );
      expect(
        rules.indexWhere((rule) => rule['ip_version'] == 6),
        lessThan(rules.indexWhere((rule) => rule['rule_set'] != null)),
      );
      final appKey = platform == 'android'
          ? 'package_name'
          : 'process_path_regex';
      expect(
        rules.singleWhere((rule) => rule.containsKey(appKey))['outbound'],
        IranRouting.direct,
      );
      expect(route['final'], disabled['route']['final']);
      expect(enabled['dns']['final'], disabled['dns']['final']);
      expect(enabled['dns']['rules'], [
        {
          'rule_set': [IranRouting.domains],
          'action': 'route',
          'server': IranRouting.dns,
        },
      ]);
    }
  });
}
