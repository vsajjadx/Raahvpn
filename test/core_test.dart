import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/config_builder.dart';
import 'package:raah/core/models.dart';
import 'package:raah/core/profile_importer.dart';

const uuid = '12345678-1234-1234-1234-123456789012';
VpnProfile vless() => ProfileImporter.parse(
  'vless://$uuid@example.com:443?security=tls&type=ws&path=%2Fvpn&host=cdn.example.com#My%20VPN',
).single;

void main() {
  group('profile import', () {
    test('VLESS preserves TLS, transport, and credentials', () {
      final p = vless();
      final n = (p.config['outbounds'] as List).single as Map;
      expect(p.protocol, 'vless');
      expect(p.name, 'My VPN');
      expect(p.server, 'example.com');
      expect(p.port, 443);
      expect(n['uuid'], uuid);
      expect(n['tls'], {'enabled': true, 'server_name': 'example.com'});
      expect(n['transport'], {
        'type': 'ws',
        'path': '/vpn',
        'headers': {'Host': 'cdn.example.com'},
      });
    });
    test(
      'VLESS subscription preserves static TCP headers and certificate pin',
      () {
        final mask = jsonEncode({
          'tcp': [
            {
              'type': 'header-custom',
              'settings': {
                'clients': [
                  [
                    {'type': 'hex', 'packet': '0102'},
                  ],
                ],
                'servers': [
                  [
                    {'type': 'hex', 'packet': '0304'},
                  ],
                ],
                'errors': [],
              },
            },
          ],
        });
        final pin = '12' * 32;
        final link =
            'vless://$uuid@example.com:443?security=tls&type=tcp'
            '&fm=${Uri.encodeQueryComponent(mask)}&pcs=$pin';
        final parsed = ProfileImporter.parseSubscription(link);
        final outbound =
            (parsed.profiles.single.config['outbounds'] as List).single as Map;
        expect(outbound['tcp_header'], {'client': 'AQI=', 'server': 'AwQ='});
        expect(
          outbound['tls']['certificate_sha256'],
          base64Encode(List.filled(32, 0x12)),
        );
      },
    );
    test('Reality requires a public key and enables uTLS', () {
      expect(
        () => ProfileImporter.parse(
          'vless://$uuid@example.com:443?security=reality',
        ),
        throwsFormatException,
      );
      final p = ProfileImporter.parse(
        'vless://$uuid@example.com:443?security=reality&pbk=public-key&sid=1234&sni=www.example.com',
      ).single;
      final tls = ((p.config['outbounds'] as List).single as Map)['tls'] as Map;
      expect(tls['utls'], {'enabled': true, 'fingerprint': 'chrome'});
      expect(tls['reality'], {
        'enabled': true,
        'public_key': 'public-key',
        'short_id': '1234',
      });
    });
    test('VMess supports standard base64 JSON', () {
      final payload = base64Url.encode(
        utf8.encode(
          jsonEncode({
            'v': '2',
            'ps': 'VMess test',
            'add': 'vm.example.com',
            'port': '443',
            'id': uuid,
            'aid': '0',
            'net': 'tcp',
            'tls': 'tls',
          }),
        ),
      );
      final p = ProfileImporter.parse('vmess://$payload').single;
      expect(p.name, 'VMess test');
      expect(p.port, 443);
      expect(p.protocol, 'vmess');
    });
    test('SIP002 and legacy Shadowsocks keep passwords containing colon', () {
      final credentials = base64Url
          .encode(utf8.encode('aes-128-gcm:pass:with:colon'))
          .replaceAll('=', '');
      final modern = ProfileImporter.parse(
        'ss://$credentials@ss.example.com:8388#SS',
      ).single;
      final legacy = base64Url.encode(
        utf8.encode('aes-128-gcm:pass:with:colon@ss.example.com:8388'),
      );
      final old = ProfileImporter.parse('ss://$legacy').single;
      for (final p in [modern, old]) {
        final n = (p.config['outbounds'] as List).single as Map;
        expect(n['password'], 'pass:with:colon');
        expect(n['method'], 'aes-128-gcm');
      }
    });
    test('Hysteria2 and TUIC preserve required authentication', () {
      final hy = ProfileImporter.parse(
        'hy2://password@hy.example.com:443?obfs=salamander&obfs-password=other&sni=hy.example.com',
      ).single;
      expect(
        ((hy.config['outbounds'] as List).single as Map)['password'],
        'password',
      );
      final tuic = ProfileImporter.parse(
        'tuic://$uuid:password@tuic.example.com:443?congestion_control=bbr&udp_relay_mode=quic',
      ).single;
      expect(((tuic.config['outbounds'] as List).single as Map)['uuid'], uuid);
    });
    test('HTTP TLS is explicit; SOCKS supports authenticated proxies', () {
      final https = ProfileImporter.parse(
        'https://user:password@proxy.example.com:443',
      ).single;
      expect(((https.config['outbounds'] as List).single as Map)['tls'], {
        'enabled': true,
        'server_name': 'proxy.example.com',
      });
      final socks = ProfileImporter.parse(
        'socks5://user:password@proxy.example.com:1080',
      ).single;
      expect(
        ((socks.config['outbounds'] as List).single as Map)['username'],
        'user',
      );
    });
    test('invalid and unknown security-affecting options are rejected', () {
      for (final value in [
        '',
        'vless://no-uuid@example.com:443',
        'trojan://@host:443',
        'vless://$uuid@example.com:443?security=tls&insecure=1',
        'vless://$uuid@example.com:443?security=tls&unknown=secret',
        'trojan://password@example.com:70000',
      ]) {
        expect(
          () => ProfileImporter.parse(value),
          throwsFormatException,
          reason: value,
        );
      }
    });
    test('subscription base64 and multiline import both parse all entries', () {
      final text =
          'trojan://pass@one.example.com:443\nhy2://pass@two.example.com:443';
      expect(ProfileImporter.parse(text), hasLength(2));
      expect(
        ProfileImporter.parse(base64Url.encode(utf8.encode(text))),
        hasLength(2),
      );
    });
    test('JSON preserves selector dependencies and advanced routes', () {
      final p = ProfileImporter.parse(
        jsonEncode({
          'outbounds': [
            {
              'type': 'selector',
              'tag': 'choose',
              'outbounds': ['proxy'],
            },
            {
              'type': 'trojan',
              'tag': 'proxy',
              'server': 'example.com',
              'server_port': 443,
              'password': 'p',
              'tls': {'enabled': true},
            },
          ],
          'route': {
            'final': 'choose',
            'rules': [
              {
                'domain_suffix': ['example.org'],
                'action': 'route',
                'outbound': 'proxy',
              },
            ],
          },
          'dns': {
            'servers': [
              {'type': 'https', 'tag': 'custom', 'server': '9.9.9.9'},
            ],
            'final': 'custom',
          },
        }),
      ).single;
      final c = ConfigBuilder.build(
        p,
        const VpnSettings(),
        platform: 'windows',
      );
      expect(c['outbounds'], hasLength(3));
      expect((c['route'] as Map)['final'], 'choose');
      expect(((c['route'] as Map)['rules'] as List).last['domain_suffix'], [
        'example.org',
      ]);
      expect((c['dns'] as Map)['final'], 'custom');
      expect(((c['dns'] as Map)['servers'] as List).first['server'], '9.9.9.9');
      expect(((c['dns'] as Map)['servers'] as List).first['detour'], 'choose');
    });
    test('reject conflicting TUN, reserved names and unknown protocol', () {
      for (final value in [
        {
          'outbounds': [
            {'type': 'trojan', 'tag': 'raah-direct', 'server': 'x'},
          ],
        },
        {
          'outbounds': [
            {'type': 'trojan', 'tag': 'p', 'server': 'x'},
          ],
          'inbounds': [
            {'type': 'tun'},
          ],
        },
        {
          'endpoints': [
            {'type': 'masque', 'tag': 'p'},
          ],
        },
        {
          'outbounds': [
            {'type': 'tor', 'tag': 'p', 'executable_path': r'C:\untrusted.exe'},
          ],
        },
        {
          'outbounds': [
            {'type': 'direct', 'tag': 'd'},
          ],
        },
      ]) {
        expect(
          () => ProfileImporter.parse(jsonEncode(value)),
          throwsFormatException,
        );
      }
    });
    test('WireGuard is kept as endpoint', () {
      final p = ProfileImporter.parse(
        jsonEncode({
          'type': 'wireguard',
          'tag': 'wg',
          'private_key': 'test',
          'address': ['10.0.0.2/32'],
          'peers': [
            {
              'address': '1.2.3.4',
              'port': 51820,
              'public_key': 'test',
              'allowed_ips': ['0.0.0.0/0'],
            },
          ],
        }),
      ).single;
      expect(p.protocol, 'wireguard');
      expect(p.server, '1.2.3.4');
      expect(p.config['endpoints'], hasLength(1));
    });
  });
  group('tunnel routing', () {
    test('strict routing rejects profile DNS and traffic that bypass the VPN', () {
      for (final extra in [
        {
          'dns': {
            'servers': [{'type': 'local', 'tag': 'system'}],
          },
        },
        {
          'dns': {
            'servers': [{'type': 'https', 'tag': 'dns', 'server': '1.1.1.1', 'detour': 'raah-direct'}],
          },
        },
        {
          'route': {
            'rules': [{'domain_suffix': ['example.net'], 'outbound': 'raah-direct'}],
          },
        },
        {
          'dns': {
            'rules': [{'domain_suffix': ['example.net'], 'server': 'raah-bootstrap'}],
          },
        },
        {'route': {'default_domain_resolver': 'raah-server-dns'}},
        {
          'route': {
            'default_domain_resolver': {'server': 'raah-server-dns'},
          },
        },
      ]) {
        final profile = vless();
        expect(
          () => ConfigBuilder.build(
            VpnProfile.fromJson({
              ...profile.toJson(),
              'config': {...profile.config, ...extra},
            }),
            const VpnSettings(),
            platform: 'android',
          ),
          throwsFormatException,
        );
      }
    });

    test('strict routing removes DNS client subnet hints', () {
      final profile = vless();
      final config = ConfigBuilder.build(
        VpnProfile.fromJson({
          ...profile.toJson(),
          'config': {
            ...profile.config,
            'dns': {
              'client_subnet': '198.51.100.0/24',
              'servers': [{'type': 'udp', 'tag': 'custom', 'server': '9.9.9.9'}],
              'rules': [{'domain_suffix': ['example.net'], 'server': 'custom', 'client_subnet': '198.51.100.0/24'}],
            },
          },
        }),
        const VpnSettings(ipv6: false),
        platform: 'windows',
      );
      expect(config['dns']['servers'][0]['detour'], 'proxy');
      expect(config['dns']['strategy'], 'ipv4_only');
      expect(jsonEncode(config['dns']), isNot(contains('client_subnet')));
    });

    test(
      'Android enables the native socket-protection gate for TCP and UDP',
      () {
        final config = ConfigBuilder.build(
          vless(),
          const VpnSettings(),
          platform: 'android',
        );
        expect((config['route'] as Map)['auto_detect_interface'], true);
      },
    );

    test('full tunnel captures both IP families and encrypted DNS', () {
      final c = ConfigBuilder.build(
        vless(),
        const VpnSettings(),
        platform: 'windows',
      );
      final tun = (c['inbounds'] as List).single as Map;
      expect(tun['auto_route'], true);
      expect(tun['strict_route'], true);
      expect(tun['address'], hasLength(2));
      expect(tun['dns_mode'], 'hijack');
      final dns = c['dns'] as Map;
      final servers = dns['servers'] as List;
      expect(servers[0]['type'], 'https');
      expect(servers[0]['detour'], 'proxy');
      expect(servers[1]['type'], 'https');
      expect(servers[1]['server_port'], 443);
      expect(servers[1]['path'], '/dns-query');
      expect(servers[1]['tls'], {
        'enabled': true,
        'server_name': 'cloudflare-dns.com',
      });
      expect(servers[1].containsKey('detour'), false);
      expect(servers[1]['server'], '1.1.1.1');
      expect((c['route'] as Map)['default_domain_resolver'], 'raah-bootstrap');
    });
    test(
      'named VLESS and Shadowsocks resolve only the server on network DNS',
      () {
        final credentials = base64Url.encode(
          utf8.encode('chacha20-ietf-poly1305:fixture'),
        );
        final ss = ProfileImporter.parse(
          'ss://$credentials@ss.example.com:8443',
        ).single;
        for (final platform in ['android', 'windows']) {
          for (final profile in [vless(), ss]) {
            final config = ConfigBuilder.build(
              profile,
              const VpnSettings(),
              platform: platform,
            );
            final nodes = config['outbounds'] as List;
            final dns = config['dns'] as Map;
            expect(
              nodes.first['domain_resolver'],
              'raah-server-dns',
              reason: '$platform ${profile.protocol}',
            );
            expect(dns['final'], 'raah-dns');
            final servers = dns['servers'] as List;
            expect(
              servers.singleWhere(
                (server) => server['tag'] == 'raah-server-dns',
              ),
              {'tag': 'raah-server-dns', 'type': 'local'},
            );
            expect(servers.first['detour'], 'proxy');
            expect(
              (config['route'] as Map)['default_domain_resolver'],
              'raah-bootstrap',
            );
          }
        }

        final node = (ss.config['outbounds'] as List).single as Map;
        for (final override in [
          {'server': '192.0.2.5'},
          {'domain_resolver': 'provider'},
          {'detour': 'another-proxy'},
        ]) {
          final profile = VpnProfile.fromJson({
            ...ss.toJson(),
            'config': {
              'outbounds': [
                {...node, ...override},
                if (override['detour'] case final String tag)
                  {...node, 'tag': tag, 'server': '192.0.2.6'},
              ],
              if (override['domain_resolver'] == 'provider')
                'dns': {
                  'servers': [
                    {'tag': 'provider', 'type': 'hosts'},
                  ],
                },
            },
          });
          final config = ConfigBuilder.build(
            profile,
            const VpnSettings(),
            platform: 'android',
          );
          expect(
            (config['outbounds'] as List).first['domain_resolver'],
            override['domain_resolver'],
          );
          expect(
            (config['dns'] as Map)['servers'].any(
              (server) => server['tag'] == 'raah-server-dns',
            ),
            isFalse,
          );
        }
      },
    );

    test('include mode bypasses only nonmatching Windows processes', () {
      final c = ConfigBuilder.build(
        vless(),
        const VpnSettings(
          routingMode: RoutingMode.include,
          apps: [
            AppRule(id: 'chrome.exe', name: 'Chrome'),
            AppRule(
              id: r'C:\Apps\app.exe',
              name: 'App',
              path: r'C:\Apps\app.exe',
            ),
          ],
        ),
        platform: 'windows',
      );
      final rule = ((c['route'] as Map)['rules'] as List)[2] as Map;
      expect(rule['type'], 'logical');
      expect(rule['mode'], 'or');
      expect(rule['invert'], true);
      expect(rule['outbound'], 'raah-direct');
      expect(rule['rules'], [
        {
          'process_path': [r'C:\Apps\app.exe'],
        },
        {
          'process_name': ['chrome.exe'],
        },
      ]);
    });
    test('exclude mode bypasses matching Windows processes', () {
      final c = ConfigBuilder.build(
        vless(),
        const VpnSettings(
          routingMode: RoutingMode.exclude,
          apps: [AppRule(id: 'game.exe', name: 'Game')],
        ),
        platform: 'windows',
      );
      final rule = ((c['route'] as Map)['rules'] as List)[2] as Map;
      expect(rule['invert'], false);
      expect(rule['outbound'], 'raah-direct');
    });
    test('Android app policy handled by native builder; no process rules', () {
      final c = ConfigBuilder.build(
        vless(),
        const VpnSettings(
          routingMode: RoutingMode.include,
          apps: [AppRule(id: 'org.example.app', name: 'App')],
        ),
        platform: 'android',
      );
      final rules = (c['route'] as Map)['rules'] as List;
      expect(rules.every((r) => !(r as Map).containsKey('process_name')), true);
      expect(rules, hasLength(2));
    });
    test('disabled IPv6 remains captured and rejected instead of leaking', () {
      final c = ConfigBuilder.build(
        vless(),
        const VpnSettings(ipv6: false),
        platform: 'windows',
      );
      expect(((c['inbounds'] as List).single as Map)['address'], hasLength(2));
      expect(
        (c['route'] as Map)['rules'],
        contains(equals({'ip_version': 6, 'action': 'reject'})),
      );
      expect((c['dns'] as Map)['strategy'], 'ipv4_only');
    });
    test(
      'empty app lists, invalid identity and unsafe custom DNS fail closed',
      () {
        expect(
          () => ConfigBuilder.build(
            vless(),
            const VpnSettings(routingMode: RoutingMode.include),
            platform: 'windows',
          ),
          throwsFormatException,
        );
        expect(
          () => ConfigBuilder.build(
            vless(),
            const VpnSettings(
              routingMode: RoutingMode.exclude,
              apps: [AppRule(id: 'wrong', name: 'Wrong')],
            ),
            platform: 'windows',
          ),
          throwsFormatException,
        );
        expect(
          () => ConfigBuilder.build(
            vless(),
            const VpnSettings(
              routingMode: RoutingMode.include,
              apps: [AppRule(id: 'invalid package', name: 'Wrong')],
            ),
            platform: 'android',
          ),
          throwsFormatException,
        );
        expect(
          () => ConfigBuilder.build(
            vless(),
            const VpnSettings(
              dns: DnsProvider.custom,
              customDns: 'http://dns.example.com',
            ),
            platform: 'windows',
          ),
          throwsFormatException,
        );
      },
    );
    test('settings and profile roundtrip preserve credentials and policy', () {
      final p = vless();
      expect(
        VpnProfile.fromJson(
          jsonDecode(jsonEncode(p.toJson())) as Map<String, dynamic>,
        ).exportConfig(),
        p.exportConfig(),
      );
      const s = VpnSettings(
        routingMode: RoutingMode.exclude,
        apps: [AppRule(id: 'test.exe', name: 'Test')],
        ipv6: false,
        mtu: 1400,
      );
      expect(
        VpnSettings.fromJson(
          jsonDecode(jsonEncode(s.toJson())) as Map<String, dynamic>,
        ).toJson(),
        s.toJson(),
      );
    });
  });
}
