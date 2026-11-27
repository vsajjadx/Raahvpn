import 'package:material_ui/material_ui.dart';

import '../core/models.dart';

/// Display-only country information. The active lookup reports the exit country.
class ServerLocation {
  const ServerLocation._(this.countryCode, this.label, this.source);

  final String? countryCode;
  final String label;

  /// One of `exit`, `metadata`, `name`, `host`, or `unknown`.
  final String source;
  bool get verified => source == 'exit';
  String? get assetPath => countryCode == null
      ? null
      : 'assets/flags/${countryCode!.toLowerCase()}.png';

  String get description => switch (source) {
    'exit' => '$label. VPN exit country.',
    'metadata' =>
      '$label. Country supplied in profile metadata; exit location is unverified.',
    'name' =>
      '$label. Inferred from the profile name; exit location is unverified.',
    'host' =>
      '$label. Inferred from the server hostname; exit location is unverified.',
    _ => 'Server location is unknown.',
  };
}

/// Prefer a separate presentation-only [explicitCountryCode] (ISO alpha-2).
/// Legacy `config.countryCode` and `config.country` alpha-2 values are read for
/// compatibility; this helper never inserts metadata into an engine config.
/// Without metadata, bounded names/city names and server-label tags are hints.
/// Ambiguous hints return unknown, and no IP lookup or network request occurs.
ServerLocation resolveServerLocation(
  VpnProfile profile, {
  String? explicitCountryCode,
  String? exitCountryCode,
}) {
  final exit = _countryCode(exitCountryCode);
  if (exit != null) return _location(exit, 'exit');
  final candidates = [
    explicitCountryCode,
    profile.config['countryCode'],
    profile.config['country'],
  ];
  for (final value in candidates) {
    final code = _countryCode(value);
    if (code != null) return _location(code, 'metadata');
  }

  final name = _normalise(profile.name);
  final named = _aliasesIn(name)..addAll(_nameCodes(profile.name));
  if (named.length == 1) return _location(named.single, 'name');
  if (named.length > 1) return _unknown;

  final host = _host(profile.server);
  if (host.isEmpty) return _unknown;
  // Only the leading server labels are hints. Country-code TLDs alone do not
  // identify an exit, e.g. a .io or .ai domain can be hosted anywhere.
  final labels = host.split('.').take(2).toList();
  final hosted = _aliasesIn(labels.join(' '));
  if (labels.isNotEmpty) {
    final match = RegExp(r'^([a-z]{2})(?:[-_](?:[a-z0-9]+)|\d+)?$')
        .firstMatch(labels.first);
    final code = _countryCode(match?.group(1));
    if (code != null) hosted.add(code);
  }
  if (hosted.length == 1) return _location(hosted.single, 'host');
  return _unknown;
}

/// Local PNG rendering works on Windows without color-emoji font support.
/// Missing assets, unknown countries, and ambiguous hints use a globe icon.
class ServerFlag extends StatelessWidget {
  const ServerFlag({super.key, required this.location, this.size = 24});

  final ServerLocation location;
  final double size;

  @override
  Widget build(BuildContext context) {
    final path = location.assetPath;
    Widget globe() => Icon(Icons.public_rounded, size: size);
    return Tooltip(
      message: location.description,
      child: Semantics(
        label: location.description,
        image: true,
        excludeSemantics: true,
        child: SizedBox.square(
          dimension: size,
          child: path == null
              ? globe()
              : Image.asset(
                  path,
                  width: size,
                  height: size,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.medium,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => globe(),
                ),
        ),
      ),
    );
  }
}

/// A soft flag layer behind the connection controls, with no hit testing.
class CountryFlagBackdrop extends StatelessWidget {
  const CountryFlagBackdrop({
    super.key,
    required this.location,
    required this.child,
  });
  final ServerLocation? location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final path = location?.assetPath;
    if (path == null || location?.verified != true) return child;
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: ShaderMask(
              shaderCallback: (bounds) => const RadialGradient(
                colors: [Colors.white, Colors.transparent],
                stops: [.48, 1],
                radius: .86,
              ).createShader(bounds),
              blendMode: BlendMode.dstIn,
              child: Opacity(
                opacity: .4,
                child: Image.asset(
                  path,
                  key: const ValueKey('connection-country-background'),
                  fit: BoxFit.contain,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

const _unknown = ServerLocation._(null, 'Location unknown', 'unknown');

ServerLocation _location(String code, String source) =>
    ServerLocation._(code, _countries[code]?.name ?? code, source);

String? _countryCode(Object? value) {
  if (value is! String || !RegExp(r'^[A-Za-z]{2}$').hasMatch(value.trim())) {
    return null;
  }
  final code = value.trim().toUpperCase();
  final normalised = code == 'UK' ? 'GB' : code;
  return _flagCountries.contains(normalised) ? normalised : null;
}

String _normalise(String text) => text
    .toLowerCase()
    .replaceAll('\u200c', ' ')
    .replaceAll('ي', 'ی')
    .replaceAll('ك', 'ک');

Set<String> _aliasesIn(String text) {
  final matches = <String>{};
  for (final country in _countries.entries) {
    for (final alias in [country.value.name, ...country.value.aliases]) {
      final phrase = _normalise(alias)
          .split(RegExp(r'\s+'))
          .map(RegExp.escape)
          .join(r'[\s._-]+');
      if (RegExp(
        '(?:^|[^a-z0-9\u0600-\u06ff])$phrase(?=\$|[^a-z0-9\u0600-\u06ff])',
      ).hasMatch(text)) {
        matches.add(country.key);
      }
    }
  }
  return matches;
}

Set<String> _nameCodes(String text) {
  final matches = <String>{};
  // Uppercase standalone country tags are common in provider profile names.
  // Exclude ordinary words such as IN/NO/IT unless the tag is bracketed.
  const words = {
    'AM',
    'AS',
    'AT',
    'BE',
    'BY',
    'DO',
    'ID',
    'IN',
    'IS',
    'IT',
    'ME',
    'MY',
    'NO',
    'SO',
    'TO',
    'TV',
  };
  for (final match in RegExp(
    r'(?:^|[^A-Za-z0-9\u0600-\u06ff])([A-Z]{2})(?=$|[^A-Za-z0-9\u0600-\u06ff])',
  ).allMatches(text)) {
    final token = match.group(1)!;
    final code = _countryCode(token);
    if (code != null && !words.contains(token)) matches.add(code);
  }
  for (final match in RegExp(
    r'[\[({]\s*([A-Za-z]{2})\s*[\])}]',
  ).allMatches(text)) {
    final code = _countryCode(match.group(1));
    if (code != null) matches.add(code);
  }
  final prefix = RegExp(r'^([A-Za-z]{2})(?=\d|[-_ ]|$)')
      .firstMatch(text.trim());
  final prefixCode = _countryCode(prefix?.group(1));
  if (prefixCode != null && !words.contains(prefix!.group(1)!.toUpperCase())) {
    matches.add(prefixCode);
  }
  return matches;
}

String _host(String server) {
  final value = server.trim().toLowerCase();
  final uri = Uri.tryParse(value.contains('://') ? value : 'https://$value');
  final host = uri?.host ?? '';
  if (host.contains(':') || RegExp(r'^\d+(?:\.\d+){3}$').hasMatch(host)) {
    return '';
  }
  return host;
}

class _Country {
  const _Country(this.name, this.aliases);
  final String name;
  final List<String> aliases;
}

const _countries = <String, _Country>{
  'AE': _Country('United Arab Emirates', [
    'UAE',
    'Dubai',
    'Abu Dhabi',
    'امارات',
    'دبی',
  ]),
  'AR': _Country('Argentina', ['Buenos Aires', 'آرژانتین']),
  'AT': _Country('Austria', ['Vienna', 'اتریش']),
  'AU': _Country('Australia', ['Sydney', 'Melbourne', 'استرالیا']),
  'BE': _Country('Belgium', ['Brussels', 'بلژیک']),
  'BR': _Country('Brazil', ['Sao Paulo', 'São Paulo', 'برزیل']),
  'CA': _Country('Canada', ['Toronto', 'Vancouver', 'Montreal', 'کانادا']),
  'CH': _Country('Switzerland', ['Zurich', 'Geneva', 'سوئیس']),
  'CN': _Country('China', ['Shanghai', 'Beijing', 'چین']),
  'CZ': _Country('Czechia', ['Czech Republic', 'Prague', 'چک']),
  'DE': _Country('Germany', [
    'Frankfurt',
    'Berlin',
    'Munich',
    'Nuremberg',
    'آلمان',
  ]),
  'DK': _Country('Denmark', ['Copenhagen', 'دانمارک']),
  'ES': _Country('Spain', ['Madrid', 'Barcelona', 'اسپانیا']),
  'FI': _Country('Finland', ['Helsinki', 'فنلاند']),
  'FR': _Country('France', ['Paris', 'Marseille', 'فرانسه']),
  'GB': _Country('United Kingdom', [
    'Great Britain',
    'Britain',
    'London',
    'Manchester',
    'انگلستان',
    'بریتانیا',
  ]),
  'HK': _Country('Hong Kong', ['Hongkong', 'هنگ کنگ']),
  'ID': _Country('Indonesia', ['Jakarta', 'اندونزی']),
  'IE': _Country('Ireland', ['Dublin', 'ایرلند']),
  'IL': _Country('Israel', ['Tel Aviv', 'اسرائیل']),
  'IN': _Country('India', ['Mumbai', 'Chennai', 'New Delhi', 'هند']),
  'IR': _Country('Iran', ['Tehran', 'ایران', 'تهران']),
  'IT': _Country('Italy', ['Milan', 'Rome', 'ایتالیا']),
  'JP': _Country('Japan', ['Tokyo', 'Osaka', 'ژاپن']),
  'KP': _Country('North Korea', ['Pyongyang', 'کره شمالی']),
  'KR': _Country('South Korea', [
    'Republic of Korea',
    'Seoul',
    'Busan',
    'کره جنوبی',
    'سئول',
    'سئول',
  ]),
  'MX': _Country('Mexico', ['Mexico City', 'مکزیک']),
  'MY': _Country('Malaysia', ['Kuala Lumpur', 'مالزی']),
  'NL': _Country('Netherlands', ['Holland', 'Amsterdam', 'Rotterdam', 'هلند']),
  'NO': _Country('Norway', ['Oslo', 'نروژ']),
  'NZ': _Country('New Zealand', ['Auckland', 'نیوزیلند']),
  'PL': _Country('Poland', ['Warsaw', 'لهستان']),
  'PT': _Country('Portugal', ['Lisbon', 'پرتغال']),
  'RO': _Country('Romania', ['Bucharest', 'رومانی']),
  'RU': _Country('Russia', [
    'Russian Federation',
    'Moscow',
    'Saint Petersburg',
    'روسیه',
  ]),
  'SE': _Country('Sweden', ['Stockholm', 'سوئد']),
  'SG': _Country('Singapore', ['سنگاپور']),
  'TH': _Country('Thailand', ['Bangkok', 'تایلند']),
  'TR': _Country('Turkey', ['Türkiye', 'Istanbul', 'Ankara', 'ترکیه']),
  'TW': _Country('Taiwan', ['Taipei', 'تایوان']),
  'UA': _Country('Ukraine', ['Kyiv', 'Kiev', 'اوکراین']),
  'US': _Country('United States', [
    'United States of America',
    'USA',
    'New York',
    'Los Angeles',
    'Dallas',
    'Chicago',
    'Miami',
    'Seattle',
    'San Jose',
    'Ashburn',
    'آمریکا',
    'ایالات متحده',
  ]),
  'VN': _Country('Vietnam', ['Hanoi', 'Ho Chi Minh City', 'ویتنام']),
  'ZA': _Country('South Africa', [
    'Johannesburg',
    'Cape Town',
    'آفریقای جنوبی',
  ]),
};

// ISO 3166-1 alpha-2 flags bundled as true-ratio local PNG images.
// UK is accepted as a display alias and normalised to GB above.
final Set<String> _flagCountries = {
  ...'AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ CA CC CD CF CG CH CI CK CL CM CN CO CR CU CV CW CX CY CZ DE DJ DK DM DO DZ EC EE EG EH ER ES ET FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU ID IE IL IM IN IO IQ IR IS IT JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ UA UG UM US UY UZ VA VC VE VG VI VN VU WF WS YE YT ZA ZM ZW'
      .split(' '),
};
