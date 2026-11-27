import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/openvpn_importer.dart';

const _fingerprint =
    '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f';
const _tlsBase =
    'client\ndev tun\nremote vpn.example.com 1194 udp\npeer-fingerprint $_fingerprint\n';
Map<String, dynamic> _endpoint(
  String text, {
  String? username,
  String? password,
}) =>
    (OpenVpnImporter.parse(
                  text,
                  username: username,
                  password: password,
                )['endpoints']
                as List)
            .single
        as Map<String, dynamic>;

String _static() =>
    '''
dev tun
remote 192.0.2.1 1194
ifconfig 10.8.0.2 10.8.0.1
cipher AES-256-CBC
auth SHA256
secret [inline] 1
<secret>
-----BEGIN OpenVPN Static key V1-----
${List.filled(16, List.filled(32, '0').join()).join('\n')}
-----END OpenVPN Static key V1-----
</secret>
''';

void main() {
  test('application-owned persistence and diagnostics options are consumed explicitly', () {
    final e = _endpoint(
      '${_tlsBase}persist-key\npersist-tun\nverb 3\nmute 20\nmute-replay-warnings\nresolv-retry infinite\n',
    );
    expect(e['mode'], 'tls');
    expect(e['server'], 'vpn.example.com');
    expect(e.keys, isNot(contains('verb')));
  });
  test('TLS import maps authentication, framing, routing and timings', () {
    final e = _endpoint(
      '''$_tlsBase
nobind
auth-user-pass
auth-retry nointeract
verify-x509-name "vpn service" name
remote-cert-tls server
data-ciphers AES-256-GCM:AES-128-GCM
data-ciphers-fallback AES-256-CBC
auth SHA256
tun-mtu 1400
mssfix 1350 mtu
replay-window 128 30
route 10.12.34.56 255.255.0.0 vpn_gateway
route-ipv6 2001:db8::/32
redirect-gateway def1 ipv6
pull-filter ignore "dhcp-option "
keepalive 10 60
reneg-sec 0
tls-timeout 3
hand-window 45
explicit-exit-notify
''',
      username: 'alice',
      password: 'secret',
    );
    expect(e['mode'], 'tls');
    expect(e['system'], false);
    expect(e['username'], 'alice');
    expect(e['password'], 'secret');
    expect(e['data_ciphers'], ['AES-256-GCM', 'AES-128-GCM']);
    expect(e['routes'], ['10.12.0.0/16', '2001:db8::/32']);
    expect(e['redirect_gateway_flags'], ['def1', 'ipv6']);
    expect(e['pull_filters'], [
      {'action': 'ignore', 'text': 'dhcp-option '},
    ]);
    expect(e['ping_interval'], '10s');
    expect(e['ping_restart'], '60s');
    expect(e['renegotiate_disabled'], true);
    expect(e['handshake_window'], '45s');
    expect(e['mss_fix'], 1350);
    expect(e['mss_fix_mode'], 'mtu');
    expect((e['tls'] as Map)['server_name'], 'vpn service');
    expect((e['tls'] as Map)['peer_fingerprint'], [_fingerprint]);
  });
  test('multiple remotes preserve order, default port and address family', () {
    final e = _endpoint('''client
proto udp6
rport 443
remote first.example.com
remote second.example.com 1195 tcp4-client
remote [2001:db8::1] 1196 udp6
remote-random
peer-fingerprint $_fingerprint
''');
    expect(e.containsKey('server'), false);
    expect(e['servers'], [
      {'server': 'first.example.com', 'server_port': 443, 'network': 'udp6'},
      {'server': 'second.example.com', 'server_port': 1195, 'network': 'tcp4'},
      {'server': '2001:db8::1', 'server_port': 1196, 'network': 'udp6'},
    ]);
    expect(e['remote_random'], true);
  });
  test(
    'quoted values, comments and continued lines retain token semantics',
    () {
      final e = _endpoint('''; comment
--client
--dev tun # comment
remote vpn.example.com \\
443 tcp-client
verify-x509-name 'CN=VPN Example' subject
peer-fingerprint $_fingerprint
''');
      expect(e['server_port'], 443);
      expect(e['network'], 'tcp');
      expect((e['tls'] as Map)['server_name'], 'CN=VPN Example');
    },
  );
  test('inline certificate and TLS auth preserve content and key direction', () {
    const ca =
        '-----BEGIN CERTIFICATE-----\nsynthetic-test-certificate\n-----END CERTIFICATE-----';
    final e = _endpoint('''$_tlsBase
ca [inline]
tls-auth [inline] 1
<ca>
$ca
</ca>
<tls-auth>
test-control-key
</tls-auth>
''');
    expect((e['tls'] as Map)['certificate'], [ca]);
    expect((e['tls'] as Map)['control_wrap'], {
      'type': 'tls_auth',
      'key': ['test-control-key'],
      'direction': 'client',
    });
  });
  test(
    'inline auth preserves password spaces and rejects conflicting form input',
    () {
      final text = '''$_tlsBase
<auth-user-pass>
alice
 password with spaces 
</auth-user-pass>
''';
      final e = _endpoint(text);
      expect(e['username'], 'alice');
      expect(e['password'], ' password with spaces ');
      expect(
        () => _endpoint(text, username: 'alice', password: 'other'),
        throwsFormatException,
      );
    },
  );
  test(
    'username-password authentication explicitly asks for missing credentials',
    () {
      expect(
        () => _endpoint('${_tlsBase}auth-user-pass\n'),
        throwsA(isA<OpenVpnCredentialsRequired>()),
      );
      expect(
        () => _endpoint(_tlsBase, username: 'alice', password: 'secret'),
        throwsFormatException,
      );
      expect(
        () => _endpoint(
          '${_tlsBase}auth-user-pass [inline]\n',
          username: 'alice',
          password: 'secret',
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'static key profiles preserve local peer addresses and explicit cipher',
    () {
      final e = _endpoint(_static());
      expect(e['mode'], 'static_key');
      expect(e['address'], ['10.8.0.2/32']);
      expect(e['peer_address'], '10.8.0.1');
      expect(e['cipher'], 'AES-256-CBC');
      expect(e['key_direction'], 'client');
      expect(e.containsKey('tls'), false);
    },
  );
  test(
    'script hooks and external file paths are rejected without reading files',
    () {
      for (final directive in [
        'up /tmp/program',
        'down "C:\\program.exe"',
        'plugin evil.so',
        'management 127.0.0.1 7505',
        'script-security 2',
        'config other.ovpn',
        'ca other.crt',
        'cert other.crt',
        'key other.key',
        'auth-user-pass passwords.txt',
        'tls-crypt another.key',
      ]) {
        expect(
          () => _endpoint('$_tlsBase$directive\n'),
          throwsFormatException,
          reason: directive,
        );
      }
    },
  );
  test(
    'unsupported directives report their line and are not silently discarded',
    () {
      try {
        _endpoint('${_tlsBase}persist-local-ip\n');
        fail('must reject');
      } on FormatException catch (e) {
        expect(e.message, contains('persist-local-ip'));
        expect(e.message, contains('line 5'));
      }
      for (final directive in [
        'resolv-retry 30',
        'dhcp-option DNS 1.1.1.1',
        'redirect-gateway block-local',
        'static-challenge "OTP" 0',
        'auth-retry interact',
        'dev tap',
      ]) {
        expect(
          () => _endpoint('$_tlsBase$directive\n'),
          throwsFormatException,
          reason: directive,
        );
      }
    },
  );
  test('ambiguous legacy TLS cipher, competing compression and duplicate fields fail', () {
    for (final directives in [
      'cipher AES-256-CBC',
      'compress stub\ncomp-lzo no',
      'remote-random\nremote-random',
      'proto udp\nproto tcp-client',
      'redirect-private\nredirect-gateway',
    ]) {
      expect(
        () => _endpoint('$_tlsBase$directives\n'),
        throwsFormatException,
        reason: directives,
      );
    }
  });
  test(
    'malformed inline material, unknown TLS values and invalid addresses fail',
    () {
      for (final directives in [
        'ca [inline]',
        '<ca>\nmissing close',
        'tls-version-min 0.9',
        'tls-cert-profile unknown',
        'tls-version-min 1.3\ntls-version-max 1.2',
        'remote extra.example.com 70000',
        'route 10.0.0.0 255.0.255.0',
        'route-ipv6 1:2:3:4:5:6:7:8:/64',
      ]) {
        expect(
          () => _endpoint('$_tlsBase$directives\n'),
          throwsFormatException,
          reason: directives,
        );
      }
    },
  );
  test('explicit engine compatibility values are preserved and defaults unchanged', () {
    final e = _endpoint(
      '${_tlsBase}tls-version-min 1.0\ntls-version-max 1.1\ntls-cert-profile insecure\n',
    );
    expect((e['tls'] as Map)['version_min'], '1.0');
    expect((e['tls'] as Map)['version_max'], '1.1');
    expect((e['tls'] as Map)['certificate_profile'], 'insecure');
    expect(
      (_endpoint(_tlsBase)['tls'] as Map).containsKey('version_min'),
      false,
    );
  });
  test('port cannot silently change local binding semantics', () {
    expect(() => _endpoint('${_tlsBase}port 443\n'), throwsFormatException);
    expect(
      _endpoint(
        'client\nnobind\nport 443\nremote vpn.example.com\npeer-fingerprint $_fingerprint\n',
      )['server_port'],
      443,
    );
  });
  test('private key encryption and multiple control wrappers are rejected', () {
    expect(
      () => _endpoint('''$_tlsBase
<cert>
synthetic cert
</cert>
<key>
-----BEGIN ENCRYPTED PRIVATE KEY-----
synthetic key
-----END ENCRYPTED PRIVATE KEY-----
</key>
'''),
      throwsFormatException,
    );
    expect(
      () => _endpoint('''$_tlsBase
<tls-crypt>
one
</tls-crypt>
<tls-auth>
two
</tls-auth>
'''),
      throwsFormatException,
    );
  });
  final checker = Platform.environment['RAAH_SING_BOX_CHECK'];
  if (checker != null) {
    test(
      'generated TLS and static configs pass pinned sing-box schema validation',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'raah-ovpn-schema-',
        );
        try {
          final configs = [
            OpenVpnImporter.parse(_tlsBase),
            OpenVpnImporter.parse(_static()),
            OpenVpnImporter.parse(
              '${_tlsBase}auth-user-pass\n',
              username: 'test',
              password: 'test',
            ),
            OpenVpnImporter.parse('''client
proto udp6
remote first.example.com 1194
remote second.example.com 443 tcp4-client
remote-random
peer-fingerprint $_fingerprint
verify-x509-name VPN name
remote-cert-tls server
'''),
            OpenVpnImporter.parse('''$_tlsBase
auth-user-pass [inline]
<auth-user-pass>
schema-user
schema-password
</auth-user-pass>
'''),
            OpenVpnImporter.parse('''$_tlsBase
tls-auth [inline] 1
<tls-auth>
-----BEGIN OpenVPN Static key V1-----
${List.filled(16, List.filled(32, '0').join()).join('\n')}
-----END OpenVPN Static key V1-----
</tls-auth>
'''),
          ];
          for (var i = 0; i < configs.length; i++) {
            final file = File('${directory.path}/$i.json');
            await file.writeAsString(jsonEncode(configs[i]));
            final result = await Process.run(checker, [
              'check',
              '-c',
              file.path,
            ]);
            expect(result.exitCode, 0, reason: result.stderr.toString());
          }
        } finally {
          await directory.delete(recursive: true);
        }
      },
    );
  }
}
