import 'dart:convert';

/// Imports wg-quick configuration without evaluating shell hooks or changing
/// the machine's interfaces. The resulting endpoint remains under app TUN.
class WireGuardImporter {
  static bool looksLike(String text) => RegExp(
    r'^\s*\[(?:Interface|Peer)\]',
    multiLine: true,
    caseSensitive: false,
  ).hasMatch(text);

  static Map<String, dynamic> parse(String text) {
    final interface = <String, String>{};
    final peers = <Map<String, String>>[];
    Map<String, String>? current;
    var lineNumber = 0;
    for (final source in text.split(RegExp(r'\r?\n'))) {
      lineNumber++;
      final line = source.split('#').first.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('[')) {
        if (line.toLowerCase() == '[interface]') {
          if (current != null || interface.isNotEmpty) {
            throw FormatException(
              'WireGuard: duplicate or out-of-order Interface section on line $lineNumber.',
            );
          }
          current = interface;
        } else if (line.toLowerCase() == '[peer]') {
          if (current == null) {
            throw const FormatException(
              'WireGuard: place the Interface section before Peer sections.',
            );
          }
          current = <String, String>{};
          peers.add(current);
        } else {
          throw FormatException(
            'WireGuard: unknown section on line $lineNumber.',
          );
        }
        continue;
      }
      if (current == null) {
        throw FormatException(
          'WireGuard: field outside a section on line $lineNumber.',
        );
      }
      final equals = line.indexOf('=');
      if (equals < 1) {
        throw FormatException(
          'WireGuard: use key = value format on line $lineNumber.',
        );
      }
      final key = line.substring(0, equals).trim().toLowerCase();
      final value = line.substring(equals + 1).trim();
      final allowed = identical(current, interface)
          ? {'privatekey', 'address', 'dns', 'mtu', 'listenport', 'table'}
          : {
              'publickey',
              'presharedkey',
              'endpoint',
              'allowedips',
              'persistentkeepalive',
            };
      if (!allowed.contains(key)) {
        throw FormatException(
          'WireGuard: unsupported $key option on line $lineNumber. Hooks and commands are never run.',
        );
      }
      if (value.isEmpty ||
          (current.containsKey(key) &&
              !{'address', 'dns', 'allowedips'}.contains(key))) {
        throw FormatException(
          'WireGuard: empty or duplicate $key on line $lineNumber.',
        );
      }
      current[key] = current.containsKey(key)
          ? '${current[key]},$value'
          : value;
    }
    if (interface.isEmpty || peers.isEmpty) {
      throw const FormatException(
        'WireGuard requires one Interface and at least one Peer.',
      );
    }
    final table = interface['table'];
    if (table != null && table != 'auto') {
      throw const FormatException(
        'Use advanced JSON for a custom Table or Table=off to preserve behavior.',
      );
    }
    final privateKey = _key(interface['privatekey'], 'PrivateKey');
    final addresses = _csv(
      interface['address'],
      'Address',
    ).map((x) => _prefix(x, 'Address')).toList();
    final endpoint = <String, dynamic>{
      'type': 'wireguard',
      'tag': 'proxy',
      'system': false,
      'private_key': privateKey,
      'address': addresses,
      if (interface['mtu'] != null)
        'mtu': _integer(interface['mtu']!, 'MTU', 1280, 9000),
      if (interface['listenport'] != null)
        'listen_port': _integer(
          interface['listenport']!,
          'ListenPort',
          0,
          65535,
        ),
    };
    final converted = <Map<String, dynamic>>[];
    final allowedRoutes = <String>[];
    var full4 = false, full6 = false;
    for (final peer in peers) {
      final publicKey = _key(peer['publickey'], 'PublicKey');
      final allowed = _csv(
        peer['allowedips'],
        'AllowedIPs',
      ).map((x) => _prefix(x, 'AllowedIPs')).toList();
      allowedRoutes.addAll(allowed);
      full4 = full4 || allowed.contains('0.0.0.0/0');
      full6 = full6 || allowed.contains('::/0');
      final remote = peer['endpoint'];
      if (remote == null) {
        throw const FormatException(
          'WireGuard requires an Endpoint for each peer.',
        );
      }
      final uri = Uri.tryParse('wireguard://$remote');
      if (uri == null ||
          uri.host.isEmpty ||
          !uri.hasPort ||
          uri.userInfo.isNotEmpty ||
          uri.path.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          RegExp(r'\s').hasMatch(uri.host)) {
        throw const FormatException(
          'Use host:port or [IPv6]:port as the WireGuard Endpoint.',
        );
      }
      converted.add({
        'address': uri.host,
        'port': _integer(uri.port.toString(), 'Endpoint port', 1, 65535),
        'public_key': publicKey,
        'allowed_ips': allowed,
        if (peer['presharedkey'] != null)
          'pre_shared_key': _key(peer['presharedkey'], 'PresharedKey'),
        if (peer['persistentkeepalive'] != null)
          'persistent_keepalive_interval': _integer(
            peer['persistentkeepalive']!.toLowerCase() == 'off'
                ? '0'
                : peer['persistentkeepalive']!,
            'PersistentKeepalive',
            0,
            65535,
          ),
      });
    }
    endpoint['peers'] = converted;
    final config = <String, dynamic>{
      'endpoints': [endpoint],
    };
    if (!full4 || !full6) {
      // Preserve the file's original route coverage. In particular a corporate
      // 10.0.0.0/8 tunnel must not unexpectedly capture all public traffic.
      config['outbounds'] = [
        {'type': 'direct', 'tag': 'wg-bypass'},
      ];
      final has4 = allowedRoutes.any((p) => !p.contains(':'));
      final has6 = allowedRoutes.any((p) => p.contains(':'));
      config['route'] = {
        'rules': [
          if (full4 && !has6) {'ip_version': 6, 'action': 'reject'},
          if (full6 && !has4) {'ip_version': 4, 'action': 'reject'},
          {
            'ip_cidr': allowedRoutes.toSet().toList(),
            'action': 'route',
            'outbound': 'proxy',
          },
        ],
        'final': 'wg-bypass',
      };
    }
    if (interface['dns'] != null) {
      final addresses = _csv(interface['dns'], 'DNS');
      final servers = <Map<String, dynamic>>[];
      for (var i = 0; i < addresses.length; i++) {
        final address = addresses[i];
        if (!isIpAddress(address)) {
          throw const FormatException(
            'Use IP addresses in WireGuard DNS. Search domains are unsupported.',
          );
        }
        servers.add({
          'type': 'udp',
          'tag': 'wg-dns-$i',
          'server': address,
          'server_port': 53,
          'detour': 'proxy',
        });
      }
      config['dns'] = {'servers': servers, 'final': 'wg-dns-0'};
    }
    return config;
  }

  /// Structural editor checks; the native core also checks before activation.
  static void validateEndpoint(Map<String, dynamic> endpoint) {
    _key(
      endpoint['private_key'] is String
          ? endpoint['private_key'] as String
          : null,
      'PrivateKey',
    );
    final addresses = _list(endpoint['address'], 'address');
    for (final address in addresses) {
      _cidr(address, 'address');
    }
    final peers = endpoint['peers'];
    if (peers is! List || peers.isEmpty) {
      throw const FormatException('WireGuard peers must be a nonempty array.');
    }
    for (final value in peers) {
      if (value is! Map) {
        throw const FormatException('Invalid WireGuard peer.');
      }
      _key(
        value['public_key'] is String ? value['public_key'] as String : null,
        'PublicKey',
      );
      if (value['pre_shared_key'] != null) {
        _key(
          value['pre_shared_key'] is String
              ? value['pre_shared_key'] as String
              : null,
          'PresharedKey',
        );
      }
      if (value['allowed_ips'] != null) {
        for (final prefix in _list(value['allowed_ips'], 'allowed_ips')) {
          _cidr(prefix, 'allowed_ips');
        }
      }
      if (value['port'] != null &&
          (value['port'] is! int ||
              (value['port'] as int) < 1 ||
              (value['port'] as int) > 65535)) {
        throw const FormatException('Invalid WireGuard port.');
      }
    }
  }

  static List<String> _list(dynamic value, String field) {
    final list = value is String
        ? [value]
        : value is List
        ? value
        : null;
    if (list == null ||
        list.isEmpty ||
        list.any((x) => x is! String || x.isEmpty)) {
      throw FormatException('WireGuard requires a valid $field value.');
    }
    return list.cast<String>();
  }

  static List<String> _csv(String? text, String field) {
    if (text == null) throw FormatException('WireGuard requires $field.');
    final values = text.split(',').map((x) => x.trim()).toList();
    if (values.isEmpty || values.any((x) => x.isEmpty)) {
      throw FormatException('Invalid WireGuard $field.');
    }
    return values;
  }

  static int _integer(String text, String field, int min, int max) {
    final value = int.tryParse(text);
    if (value == null || value < min || value > max) {
      throw FormatException('WireGuard $field must be between $min and $max.');
    }
    return value;
  }

  static String _key(String? value, String field) {
    try {
      if (value == null ||
          base64.decode(value).length != 32 ||
          base64.encode(base64.decode(value)) != value) {
        throw const FormatException();
      }
      return value;
    } catch (_) {
      throw FormatException(
        'WireGuard $field must be a Base64-encoded 32-byte key.',
      );
    }
  }

  static void _cidr(String value, String field) {
    final slash = value.lastIndexOf('/');
    if (slash < 1) {
      throw FormatException('WireGuard $field must include a CIDR prefix.');
    }
    final ip = value.substring(0, slash),
        prefix = int.tryParse(value.substring(slash + 1));
    if (!isIpAddress(ip) ||
        prefix == null ||
        prefix < 0 ||
        prefix > (ip.contains(':') ? 128 : 32)) {
      throw FormatException('Invalid WireGuard $field prefix.');
    }
  }

  static String _prefix(String value, String field) {
    final normalized = value.contains('/')
        ? value
        : '$value/${value.contains(':') ? 128 : 32}';
    _cidr(normalized, field);
    return normalized;
  }

  static bool isIpAddress(String ip) {
    if (!ip.contains(':')) {
      final parts = ip.split('.');
      return parts.length == 4 &&
          parts.every(
            (p) =>
                RegExp(r'^(0|[1-9]\d{0,2})$').hasMatch(p) &&
                int.parse(p) <= 255,
          );
    }
    if (ip.contains('%') ||
        ip.contains(':::') ||
        ':'.allMatches(ip).length < 2) {
      return false;
    }
    final compressed = ip.contains('::');
    if (compressed && '::'.allMatches(ip).length != 1) return false;
    if (!compressed && (ip.startsWith(':') || ip.endsWith(':'))) return false;
    if ((ip.startsWith(':') && !ip.startsWith('::')) ||
        (ip.endsWith(':') && !ip.endsWith('::'))) {
      return false;
    }
    final segments = ip.split(':').where((s) => s.isNotEmpty).toList();
    var count = 0;
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      if (segment.contains('.')) {
        if (i != segments.length - 1 || !isIpAddress(segment)) return false;
        count += 2;
      } else {
        if (!RegExp(r'^[a-fA-F0-9]{1,4}$').hasMatch(segment)) return false;
        count++;
      }
    }
    return compressed ? count < 8 : count == 8;
  }
}
