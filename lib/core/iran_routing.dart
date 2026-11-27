import 'dart:convert';

import 'package:flutter/services.dart';

class IranRouting {
  const IranRouting._(this._prefixes, this._domains);

  static const domains = 'raah-iran-domains';
  static const addresses = 'raah-iran-addresses';
  static const dns = 'raah-iran-dns';
  static const direct = 'raah-iran-direct';

  final List<String> _prefixes;
  final List<String> _domains;

  static Future<IranRouting> load() async {
    final text = await rootBundle.loadString('assets/routing/iran.json');
    final data = jsonDecode(text) as Map<String, dynamic>;
    return IranRouting._(
      (data['ip_cidr'] as List).cast<String>(),
      (data['domain_suffix'] as List).cast<String>(),
    );
  }

  List<Map<String, dynamic>> get ruleSets => [
    {
      'type': 'inline',
      'tag': domains,
      'rules': [
        {'domain_suffix': _domains},
      ],
    },
    {
      'type': 'inline',
      'tag': addresses,
      'rules': [
        {'ip_cidr': _prefixes},
      ],
    },
  ];

  static Map<String, dynamic> appMatch(String platform) => switch (platform) {
    'android' => {
      'package_name': [
        'app.rbmain.a', // Rubika
        'cab.snapp.passenger',
        'com.digikala',
        'com.farsitel.bazaar',
        'ir.eitaa.messenger',
        'ir.medu.shad',
        'ir.mservices.market', // Myket
        'ir.resaneh1.iptv', // Telewebion
        'mobi.mmdt.ottplus', // Soroush Plus
      ],
    },
    'windows' => {
      'process_path_regex': [r'(?i)[\\/]Eitaa(-portable-[0-9.]+)?\.exe$'],
    },
    _ => const {},
  };
}
