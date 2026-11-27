import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/config_builder.dart';
import 'package:raah/core/models.dart';
import 'package:raah/core/profile_importer.dart';

void main() {
  final core = Platform.environment['RAAH_SING_BOX_CHECK'];
  for (final platform in ['windows', 'android']) {
    test(
      'generated $platform DNS initializes in the real engine',
      () async {
        final profile = ProfileImporter.parse(
          'vless://11111111-1111-4111-8111-111111111111@127.0.0.1:443?security=tls&sni=example.invalid',
        ).single;
        final config = ConfigBuilder.build(
          profile,
          const VpnSettings(),
          platform: platform,
        );
        // Exercise service initialization without changing the test machine's
        // routes or creating a privileged TUN device. No remote traffic is sent.
        config['inbounds'] = <dynamic>[];
        final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = socket.port;
        await socket.close();
        config['experimental'] = {
          'clash_api': {
            'external_controller': '127.0.0.1:$port',
            'secret': 'startup-fixture',
          },
        };
        final dir = await Directory.systemTemp.createTemp('raah-startup-');
        Process? process;
        final output = StringBuffer();
        final client = HttpClient()
          ..connectionTimeout = const Duration(milliseconds: 300);
        int? exitCode;
        try {
          final file = File('${dir.path}/config.json');
          await file.writeAsString(jsonEncode(config));
          final check = await Process.run(core!, ['check', '-c', file.path]);
          expect(check.exitCode, 0, reason: '${check.stderr}');
          process = await Process.start(core, ['run', '-c', file.path]);
          final out = process.stdout
              .transform(utf8.decoder)
              .listen(output.write);
          final err = process.stderr
              .transform(utf8.decoder)
              .listen(output.write);
          final finished = process.exitCode.then((code) => exitCode = code);
          var ready = false;
          final deadline = DateTime.now().add(const Duration(seconds: 6));
          while (exitCode == null && DateTime.now().isBefore(deadline)) {
            try {
              final request = await client.getUrl(
                Uri.parse('http://127.0.0.1:$port/version'),
              );
              request.headers.set('Authorization', 'Bearer startup-fixture');
              final response = await request.close().timeout(
                const Duration(milliseconds: 500),
              );
              final body = await utf8.decoder.bind(response).join();
              if (response.statusCode == 200 &&
                  (jsonDecode(body) as Map)['version'].toString().contains(
                    '1.14.4',
                  )) {
                ready = true;
                break;
              }
            } catch (_) {}
            await Future<void>.delayed(const Duration(milliseconds: 80));
          }
          await Future<void>.delayed(const Duration(milliseconds: 300));
          expect(exitCode, isNull, reason: 'Engine exited: $output');
          expect(ready, isTrue, reason: 'Engine API not ready: $output');
          process.kill();
          await finished;
          await out.cancel();
          await err.cancel();
        } finally {
          client.close(force: true);
          process?.kill();
          if (process != null) await process.exitCode;
          await dir.delete(recursive: true);
        }
      },
      skip: core == null
          ? 'Set RAAH_SING_BOX_CHECK to the pinned engine.'
          : false,
    );
  }
}
