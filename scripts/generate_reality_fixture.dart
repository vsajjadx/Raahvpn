// Generates only a synthetic test configuration supplied on stdin.
import 'dart:convert';
import 'dart:io';

import 'package:raah/core/config_builder.dart';
import 'package:raah/core/models.dart';
import 'package:raah/core/profile_importer.dart';

Future<void> main(List<String> args) async {
  final input = jsonDecode(await stdin.transform(utf8.decoder).join()) as Map;
  final profile = ProfileImporter.parse(input['uri'] as String).single;
  final c = ConfigBuilder.build(
    profile,
    const VpnSettings(),
    platform: input['platform'],
  );
  c['inbounds'] = [];
  c['experimental'] = {
    'clash_api': {
      'external_controller': '127.0.0.1:${input['port']}',
      'secret': 'fixture',
    },
  };
  stdout.write(jsonEncode(c));
}
