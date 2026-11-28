import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/config_builder.dart';
import 'package:raah/core/models.dart';
import 'package:raah/core/profile_importer.dart';
import 'package:raah/core/wireguard_importer.dart';

String key(int value) => base64.encode(List.filled(32, value));
String wireguard({
  String routes = '0.0.0.0/0, ::/0',
  String extra = '',
  String endpoint = 'vpn.example.com:51820',
}) =>
    '''
[Interface]
PrivateKey = ${key(1)}
Address = 10.7.0.2/32, fd00::2/128
DNS = 10.7.0.1
MTU = 1420
$extra
[Peer]
PublicKey = ${key(2)}
PresharedKey = ${key(3)}
Endpoint = $endpoint
AllowedIPs = $routes
PersistentKeepalive = 25
''';
String sshHostKey() {
  final algorithm = utf8.encode('ssh-ed25519');
  return 'ssh-ed25519 ${base64.encode([0, 0, 0, algorithm.length, ...algorithm, 0, 0, 0, 32, ...List.filled(32, 5)])}';
}

void main() {
  test('Tor imports without an external executable or a server', () {
    final profile = ProfileImporter.parse('tor://#Tor').single;
    expect(profile.name, 'Tor');
    expect(profile.protocol, 'tor');
    expect(profile.server, isEmpty);
    final config = ConfigBuilder.build(
      profile,
      const VpnSettings(),
      platform: 'android',
    );
    expect((config['outbounds'] as List).first, {
      'type': 'tor',
      'tag': 'proxy',
    });
    expect((config['dns'] as Map)['rules'].first['domain_suffix'], ['.onion']);
    for (final input in [
      'tor://host.example',
      'tor://?executable_path=tor.exe',
      '{"type":"tor","extra_args":["--SocksPort","0.0.0.0:9050"]}',
    ]) {
      expect(() => ProfileImporter.parse(input), throwsFormatException);
    }
  });

  test('L2TP/IPsec imports a link or JSON with all credentials', () {
    final profile = ProfileImporter.parse(
      'l2tp://alice:p%40ss@vpn.example.com?psk=shared%2Bkey#Office',
    ).single;
    final outbound = (profile.config['outbounds'] as List).single;
    expect(profile.name, 'Office');
    expect(profile.protocol, 'l2tp');
    expect(outbound['username'], 'alice');
    expect(outbound['password'], 'p@ss');
    expect(outbound['psk'], 'shared+key');
    expect(outbound['server_port'], 500);
    final fromJson = ProfileImporter.parse(
      jsonEncode({
        'type': 'l2tp',
        'server': 'vpn.example.com',
        'username': 'alice',
        'password': 'pass',
        'psk': 'shared',
      }),
    ).single;
    expect(fromJson.port, 500);
    expect(
      () => ProfileImporter.parse('l2tp://alice:pass@vpn.example.com'),
      throwsFormatException,
    );
  });

  test('PPTP prepares only a standalone Windows connection', () {
    final profile = ProfileImporter.parse(
      'pptp://alice:p%40ss@vpn.example.com#Office',
    ).single;
    expect(profile.protocol, 'pptp');
    expect(profile.port, 1723);
    expect(
      ConfigBuilder.build(profile, const VpnSettings(), platform: 'windows'),
      {
        'outbounds': [
          {
            'type': 'pptp',
            'server': 'vpn.example.com',
            'server_port': 1723,
            'username': 'alice',
            'password': 'p@ss',
          },
        ],
      },
    );
    expect(
      () => ConfigBuilder.build(
        profile,
        const VpnSettings(),
        platform: 'android',
      ),
      throwsFormatException,
    );
    expect(
      () => ConfigBuilder.build(
        profile,
        const VpnSettings(bypassLan: true),
        platform: 'windows',
      ),
      throwsFormatException,
    );
    expect(
      () => ProfileImporter.parse('pptp://alice:pass@vpn.example.com:443'),
      throwsFormatException,
    );
  });

  test('VLESS accepts explicit no header without inventing a transport', () {
    final profiles = ProfileImporter.parse(
      base64Encode(
        utf8.encode(
          'vless://11111111-1111-4111-8111-111111111111@example.com:443?type=tcp&security=tls&headerType=none&host=example.org&path=%2Fvoip#Server',
        ),
      ),
    );
    final outbound = (profiles.single.config['outbounds'] as List).first as Map;
    expect(outbound['transport'], isNull);
    expect(outbound['tls']['enabled'], true);
  });

  test('VLESS TCP HTTP headers survive a mixed subscription import', () {
    const http =
        'vless://11111111-1111-4111-8111-111111111111@example.com:2096'
        '?type=tcp&security=tls&headerType=http&sni=tls.example.com'
        '&host=header.example.com&path=%2Fgateway#HTTP';
    final ss = base64Url.encode(utf8.encode('chacha20-ietf-poly1305:fixture'));
    final result = ProfileImporter.parseSubscription(
      '$http\nss://$ss@ss.example.com:8443#Shadowsocks',
    );
    expect(result.skipped, 0);
    expect(result.profiles.map((profile) => profile.protocol), [
      'vless',
      'shadowsocks',
    ]);
    for (final platform in ['android', 'windows']) {
      final config = ConfigBuilder.build(
        result.profiles.first,
        const VpnSettings(),
        platform: platform,
      );
      final outbound = (config['outbounds'] as List).first as Map;
      expect(outbound['tcp_http_header'], {
        'host': 'header.example.com',
        'path': '/gateway',
      });
      expect(outbound['tls']['server_name'], 'tls.example.com');
      expect(outbound['transport'], isNull);
    }
    for (final conflicting in [
      http.replaceFirst('type=tcp', 'type=ws'),
      http.replaceFirst('%2Fgateway', '%2F%0D%0AHost%3Aevil'),
    ]) {
      expect(() => ProfileImporter.parse(conflicting), throwsFormatException);
    }
  });

  test(
    'WireGuard .conf imports full tunnel, keys, endpoint and private DNS',
    () {
      final p = ProfileImporter.parse(wireguard()).single;
      expect(p.protocol, 'wireguard');
      expect(p.server, 'vpn.example.com');
      expect(p.port, 51820);
      final endpoint = (p.config['endpoints'] as List).single as Map;
      expect(endpoint['private_key'], key(1));
      expect(endpoint['address'], ['10.7.0.2/32', 'fd00::2/128']);
      expect(endpoint['mtu'], 1420);
      final peer = (endpoint['peers'] as List).single as Map;
      expect(peer['pre_shared_key'], key(3));
      expect(peer['persistent_keepalive_interval'], 25);
      final dns = (p.config['dns'] as Map)['servers'] as List;
      expect(dns.single['server'], '10.7.0.1');
      expect(dns.single['detour'], 'proxy');
      expect(p.config.containsKey('route'), false);
    },
  );
  test('WireGuard partial routes stay partial instead of silently capturing public Internet', () {
    final p = ProfileImporter.parse(wireguard(routes: '10.0.0.0/8, fd00::/8'))
        .single;
    final route = p.config['route'] as Map;
    expect(route['final'], 'wg-bypass');
    expect((route['rules'] as List).single, {
      'ip_cidr': ['10.0.0.0/8', 'fd00::/8'],
      'action': 'route',
      'outbound': 'proxy',
    });
    final compiled = ConfigBuilder.build(
      p,
      const VpnSettings(strictRoute: false),
      platform: 'windows',
    );
    expect((compiled['route'] as Map)['final'], 'wg-bypass');
    expect(
      () => ConfigBuilder.build(p, const VpnSettings(), platform: 'windows'),
      throwsFormatException,
    );
  });
  test('WireGuard default route in one family blocks missing family instead of leaking', () {
    final v4 = ProfileImporter.parse(wireguard(routes: '0.0.0.0/0')).single;
    expect(
      (v4.config['route'] as Map)['rules'],
      contains(equals({'ip_version': 6, 'action': 'reject'})),
    );
    expect(ProfileImporter.routingWarning(v4), contains('IPv6'));
    final v6 = ProfileImporter.parse(wireguard(routes: '::/0')).single;
    expect(
      (v6.config['route'] as Map)['rules'],
      contains(equals({'ip_version': 4, 'action': 'reject'})),
    );
    expect(ProfileImporter.routingWarning(v6), contains('IPv4'));
    expect(
      ProfileImporter.routingWarning(ProfileImporter.parse(wireguard()).single),
      isNull,
    );
  });
  test('WireGuard supports repeated list fields, bare hosts, IPv6 endpoint and keepalive off', () {
    var text = wireguard(endpoint: '[2001:db8::1]:51820');
    text = text.replaceFirst(
      'Address = 10.7.0.2/32, fd00::2/128',
      'Address = 10.7.0.2\nAddress = fd00::2',
    );
    text = text.replaceFirst(
      'PersistentKeepalive = 25',
      'PersistentKeepalive = off',
    );
    final p = ProfileImporter.parse(text).single;
    final endpoint = (p.config['endpoints'] as List).single as Map;
    expect(endpoint['address'], ['10.7.0.2/32', 'fd00::2/128']);
    expect((endpoint['peers'] as List).single['address'], '2001:db8::1');
    expect(
      (endpoint['peers'] as List).single['persistent_keepalive_interval'],
      0,
    );
  });
  test('WireGuard rejects hooks, duplicate secrets, malformed keys and unsupported routing', () {
    for (final text in [
      wireguard(extra: 'PostUp = dangerous-command'),
      wireguard(extra: 'PrivateKey = ${key(4)}'),
      wireguard(extra: 'Table = off'),
      wireguard().replaceFirst(key(1), 'not-a-key'),
      wireguard().replaceFirst('10.7.0.1', 'example.com'),
      wireguard(endpoint: '[2001:db8::1]:70000'),
    ]) {
      expect(() => ProfileImporter.parse(text), throwsFormatException);
    }
  });
  test('IP parser rejects malformed compressed IPv6 and out-of-range IPv4', () {
    for (final value in ['::', '2001:db8::1', '::ffff:192.0.2.1', '1.2.3.4']) {
      expect(WireGuardImporter.isIpAddress(value), true, reason: value);
    }
    for (final value in [
      '2001::db8::1',
      '2001:db8::1:',
      ':2001:db8::1',
      '999.1.2.3',
      '::ffff:999.1.2.3',
      '01.2.3.4',
    ]) {
      expect(WireGuardImporter.isIpAddress(value), false, reason: value);
    }
  });
  test('AnyTLS URI preserves TLS identity and session tuning', () {
    final p = ProfileImporter.parse(
      'anytls://password@example.com:443?sni=front.example.com&idle_session_timeout=2m&min_idle_session=2',
    ).single;
    final node = (p.config['outbounds'] as List).single as Map;
    expect(node['type'], 'anytls');
    expect(node['password'], 'password');
    expect(node['idle_session_timeout'], '2m');
    expect(node['min_idle_session'], 2);
    expect((node['tls'] as Map)['server_name'], 'front.example.com');
    expect(
      () => ProfileImporter.parse('anytls://pass@example.com:443?insecure=1'),
      throwsFormatException,
    );
    expect(
      () => ProfileImporter.parse(
        'anytls://pass@example.com:443?min_idle_session=-1',
      ),
      throwsFormatException,
    );
  });
  test('Hysteria 1 URI keeps explicit rates, auth, obfs and port hopping', () {
    final p = ProfileImporter.parse(
      'hysteria://example.com:443?auth=password&upmbps=20&downmbps=80&peer=front.example.com&obfs=mask&mport=443,8443-8445&protocol=udp',
    ).single;
    final node = (p.config['outbounds'] as List).single as Map;
    expect(node['type'], 'hysteria');
    expect(node['auth_str'], 'password');
    expect(node['up_mbps'], 20);
    expect(node['down_mbps'], 80);
    expect(node['obfs'], 'mask');
    expect(node.containsKey('server_port'), false);
    expect(node['server_ports'], ['443:443', '8443:8445']);
    expect((node['tls'] as Map)['server_name'], 'front.example.com');
    expect(
      () => ProfileImporter.parse('hysteria://pass@example.com:443'),
      throwsFormatException,
    );
    expect(
      () => ProfileImporter.parse(
        'hysteria://pass@example.com:443?upmbps=20&downmbps=80&protocol=faketcp',
      ),
      throwsFormatException,
    );
  });
  test('Hysteria2 port hopping does not conflict with a fixed server port', () {
    final p = ProfileImporter.parse(
      'hy2://pass@example.com:443?mport=443,8443-8445',
    ).single;
    final node = (p.config['outbounds'] as List).single as Map;
    expect(node.containsKey('server_port'), false);
    expect(node['server_ports'], ['443:443', '8443:8445']);
    expect(
      () => ProfileImporter.parse('hy2://pass@example.com:443?mport=9000-8000'),
      throwsFormatException,
    );
  });
  test(
    'SSH URI requires a pinned host key and keeps credentials out of defaults',
    () {
      expect(
        () => ProfileImporter.parse('ssh://user:password@example.com:22'),
        throwsFormatException,
      );
      final p = ProfileImporter.parse(
        'ssh://user:password@example.com',
        options: ImportOptions(hostKey: sshHostKey()),
      ).single;
      final node = (p.config['outbounds'] as List).single as Map;
      expect(p.port, 22);
      expect(node['user'], 'user');
      expect(node['password'], 'password');
      expect(node['host_key'], [sshHostKey()]);
      expect(
        () => ProfileImporter.parse(
          'ssh://user@example.com',
          options: ImportOptions(hostKey: sshHostKey()),
        ),
        throwsFormatException,
      );
    },
  );
  test('Snell URI supports bundled v4 obfuscation and v6 shaping with explicit credentials', () {
    final v4 = ProfileImporter.parse(
      'snell://password@example.com:443?version=4&obfs=http&obfs-host=front.example.com',
    ).single;
    final n4 = (v4.config['outbounds'] as List).single as Map;
    expect(n4['version'], 4);
    expect(n4['psk'], 'password');
    expect(n4['obfs_mode'], 'http');
    expect(n4['obfs_host'], 'front.example.com');
    final v6 = ProfileImporter.parse(
      'snell://example.com:443?version=6&psk=long-enough-password&mode=unshaped&reuse=true',
    ).single;
    final n6 = (v6.config['outbounds'] as List).single as Map;
    expect(n6['version'], 6);
    expect(n6['mode'], 'unshaped');
    expect(n6['reuse'], true);
    for (final uri in [
      'snell://password@example.com:443',
      'snell://short@example.com:443?version=6',
      'snell://long-enough-password@example.com:443?version=6&obfs=http',
    ]) {
      expect(() => ProfileImporter.parse(uri), throwsFormatException);
    }
  });
  test('link import rejects ambiguous repeated options and preserves supported HTTP path', () {
    for (final text in [
      'trojan://password@example.com:443?sni=first&sni=second',
      'anytls://password@example.com:443?sni=first&peer=second',
      'trojan://password@example.com:443/ignored-path',
    ]) {
      expect(() => ProfileImporter.parse(text), throwsFormatException);
    }
    final p = ProfileImporter.parse(
      'https://user:pass@example.com:443/proxy-path',
    ).single;
    expect((p.config['outbounds'] as List).single['path'], '/proxy-path');
  });
  test('OpenVPN file detection forwards separately supplied credentials', () {
    const config =
        'client\ndev tun\nremote vpn.example.com 1194 udp\npeer-fingerprint 000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f\nauth-user-pass\n';
    expect(
      () => ProfileImporter.parse(config),
      throwsA(isA<OpenVpnCredentialsRequired>()),
    );
    final p = ProfileImporter.parse(
      config,
      options: const ImportOptions(username: 'alice', password: 'secret'),
    ).single;
    expect(p.protocol, 'openvpn-client');
    expect(p.server, 'vpn.example.com');
    expect(p.port, 1194);
    final endpoint = (p.config['endpoints'] as List).single as Map;
    expect(endpoint['username'], 'alice');
    expect(endpoint['password'], 'secret');
  });
  test('JSON editor preserves identity, validates required fields and updates metadata', () {
    final original = ProfileImporter.parse(
      'trojan://password@example.com:443',
      name: 'Original',
    ).single;
    final updated = ProfileImporter.validateConfig(
      jsonEncode({
        'outbounds': [
          {
            'type': 'anytls',
            'tag': 'proxy',
            'server': 'new.example.com',
            'server_port': 8443,
            'password': 'new-secret',
            'tls': {'enabled': true},
          },
        ],
      }),
      original: original,
      name: 'Edited',
    );
    expect(updated.id, original.id);
    expect(updated.importedAt, original.importedAt);
    expect(updated.name, 'Edited');
    expect(updated.protocol, 'anytls');
    expect(updated.server, 'new.example.com');
    expect(updated.port, 8443);
    for (final text in [
      '[]',
      '{bad}',
      jsonEncode({
        'outbounds': [
          {
            'type': 'anytls',
            'tag': 'proxy',
            'server': 'new.example.com',
            'server_port': 8443,
          },
        ],
      }),
      jsonEncode({
        'outbounds': [
          {
            'type': 'trojan',
            'tag': 'proxy',
            'server': 'x',
            'server_port': 443,
            'password': 'p',
          },
        ],
        'route': {'final': 'missing'},
      }),
      jsonEncode({
        'outbounds': [
          {
            'type': 'trojan',
            'tag': 'proxy',
            'server': 'x',
            'server_port': 443,
            'password': 'p',
          },
        ],
        'dns': 'invalid',
      }),
    ]) {
      expect(
        () => ProfileImporter.validateConfig(text, original: original),
        throwsFormatException,
      );
    }
  });
  test('OpenConnect executable wrappers are rejected for imported and cached config', () {
    final raw = {
      'endpoints': [
        {
          'type': 'openconnect',
          'tag': 'proxy',
          'server': 'https://vpn.example.com',
          'csd': {'wrapper_path': r'C:\bad.exe'},
        },
      ],
    };
    expect(() => ProfileImporter.parse(jsonEncode(raw)), throwsFormatException);
    final p = VpnProfile(
      id: 'cached',
      name: 'Cached',
      protocol: 'openconnect',
      server: 'vpn.example.com',
      port: 443,
      config: raw,
      importedAt: DateTime(2026),
    );
    expect(
      () => ConfigBuilder.build(p, const VpnSettings(), platform: 'windows'),
      throwsFormatException,
    );
  });
}
