import 'dart:convert';
import 'dart:math';

import 'config_builder.dart';
import 'models.dart';
import 'library_limits.dart';
import 'pptp.dart';
import 'protocols.dart';
import 'shared_entry.dart';
import 'import_options.dart';
import 'wireguard_importer.dart';
import 'openvpn_importer.dart';

export 'import_options.dart';
export 'openvpn_importer.dart' show OpenVpnCredentialsRequired;

/// Only the documented link dialects are accepted. Unknown options are rejected
/// instead of silently changing the tunnel's transport or TLS requirements.
class ProfileImporter {
  static List<VpnProfile> parse(
    String input, {
    String? name,
    ImportOptions options = const ImportOptions(),
  }) {
    return _parse(input, name: name, options: options).toList();
  }

  static Future<List<VpnProfile>> parseAsync(
    String input, {
    String? name,
    ImportOptions options = const ImportOptions(),
  }) => _collect(_parse(input, name: name, options: options));

  static Future<List<T>> _collect<T>(Iterable<T> entries) async {
    final result = <T>[];
    for (final entry in entries) {
      result.add(entry);
      if (result.length % 24 == 0) await Future<void>.delayed(Duration.zero);
    }
    return result;
  }

  static Iterable<VpnProfile> _parse(
    String input, {
    String? name,
    required ImportOptions options,
  }) sync* {
    final text = input.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    if (text.isEmpty) {
      throw const FormatException('The configuration is empty.');
    }
    final shared = SharedEntry.tryParse(text);
    if (shared != null) {
      final config = shared.profileConfig;
      if (config == null) {
        throw const FormatException('This Raah share contains a subscription.');
      }
      yield _raw(
        config,
        name: name ?? shared.name,
      ).copyWith(sourceLink: shared.originalLink);
      return;
    }
    if (text.length > 2 * 1024 * 1024) {
      throw const FormatException(
        'Configuration files must be 2 MB or smaller.',
      );
    }
    if (WireGuardImporter.looksLike(text)) {
      yield _raw(WireGuardImporter.parse(text), name: name);
      return;
    }
    if (RegExp(
      r'^\s*(?:(?:--)?(?:client\s*$|remote\s+|dev\s+|auth-user-pass\s*$)|<ca>|<secret>)',
      multiLine: true,
    ).hasMatch(text)) {
      yield _raw(
        OpenVpnImporter.parse(
          text,
          username: options.username,
          password: options.password,
        ),
        name: name,
      );
      return;
    }
    if (text.startsWith('{') || text.startsWith('[')) {
      final dynamic json;
      try {
        json = jsonDecode(text);
      } catch (_) {
        throw const FormatException('Invalid JSON.');
      }
      if (json is List) {
        if (json.isEmpty || json.length > maxLibraryProfiles) {
          throw const FormatException(
            'Import between 1 and $maxLibraryProfiles profiles at a time.',
          );
        }
        yield* json.map((x) => _raw(_map(x), name: name));
        return;
      }
      yield _raw(_map(json), name: name);
      return;
    }
    if (!text.contains('://')) {
      try {
        final decoded = _decode64(text);
        if (!decoded.contains('://')) throw const FormatException();
        yield* _parse(decoded, name: name, options: options);
        return;
      } catch (_) {
        throw const FormatException(
          'Enter a supported link or JSON configuration.',
        );
      }
    }
    final lines = text
        .split(RegExp(r'[\r\n]+'))
        .where((x) => x.trim().isNotEmpty)
        .toList();
    if (lines.length > maxLibraryProfiles) {
      throw const FormatException(
        'Import up to $maxLibraryProfiles profiles at a time.',
      );
    }
    yield* lines.map((x) => _link(x.trim(), name: name, options: options));
  }

  /// Providers can mix usable profile links with informational lines and other
  /// client formats. Standalone imports remain strict.
  static ({List<VpnProfile> profiles, int skipped}) parseSubscription(
    String input,
  ) {
    return _subscriptionResult(_subscriptionEntries(input));
  }

  static Future<({List<VpnProfile> profiles, int skipped})>
  parseSubscriptionAsync(String input) async =>
      _subscriptionResult(await _collect(_subscriptionEntries(input)));

  static ({List<VpnProfile> profiles, int skipped}) _subscriptionResult(
    Iterable<VpnProfile?> entries,
  ) {
    final profiles = <VpnProfile>[];
    var skipped = 0;
    for (final entry in entries) {
      if (entry == null) {
        skipped++;
      } else {
        profiles.add(entry);
      }
    }
    if (profiles.isEmpty) {
      throw const FormatException(
        'No supported server profiles were found in this subscription.',
      );
    }
    return (profiles: profiles, skipped: skipped);
  }

  static Iterable<VpnProfile?> _subscriptionEntries(String input) sync* {
    var text = input.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    if (text.length > 2 * 1024 * 1024) {
      throw const FormatException('The subscription exceeds the 2 MB limit.');
    }
    if (!text.contains('://') &&
        RegExp(r'^[A-Za-z0-9+/_=\s-]+$').hasMatch(text)) {
      try {
        text = _decode64(text).replaceFirst(RegExp(r'^\uFEFF'), '').trim();
      } on FormatException {
        // The normal parser below will reject plain text without any profiles.
      }
    }
    var entries = 0;
    VpnProfile? parseEntry(VpnProfile Function() parse) {
      if (++entries > maxLibraryProfiles) {
        throw const FormatException(
          'A subscription can contain up to $maxLibraryProfiles entries.',
        );
      }
      try {
        return parse();
      } on FormatException {
        return null;
      }
    }

    if (text.startsWith('[') && !WireGuardImporter.looksLike(text)) {
      final Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        throw const FormatException(
          'The subscription response is not valid JSON.',
        );
      }
      if (decoded is List) {
        for (final entry in decoded) {
          yield parseEntry(() => _raw(_map(entry)));
        }
      }
    } else if (text.startsWith('{') || !text.contains('://')) {
      try {
        yield* _parse(text, options: const ImportOptions());
      } on FormatException {
        // Report a fixed message without provider response content.
      }
    } else {
      for (final raw in const LineSplitter().convert(text)) {
        final line = raw.trim();
        if (line.isEmpty ||
            line.startsWith('#') ||
            line.startsWith(';') ||
            line.startsWith('//')) {
          continue;
        }
        yield parseEntry(() => _link(line, options: const ImportOptions()));
      }
    }
  }

  /// Structural validation for the JSON editor. The pinned native core performs
  /// its complete schema and cryptographic checks again before starting TUN.
  static VpnProfile validateConfig(
    String text, {
    required VpnProfile original,
    String? name,
  }) {
    if (name != null && name.trim().isEmpty) {
      throw const FormatException('Enter a profile name.');
    }
    if (!text.trim().startsWith('{')) {
      throw const FormatException(
        'The editor accepts a single JSON configuration.',
      );
    }
    final parsed = parse(text, name: name ?? original.name);
    if (parsed.length != 1) {
      throw const FormatException('Edit one profile at a time.');
    }
    final value = parsed.single;
    _validateEditorNodes(value.config);
    try {
      ConfigBuilder.build(
        value,
        VpnSettings(strictRoute: value.protocol == 'pptp'),
        platform: 'windows',
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException(
        'Invalid DNS, route, or inbounds configuration.',
      );
    }
    return VpnProfile(
      id: original.id,
      name: value.name,
      protocol: value.protocol,
      server: value.server,
      port: value.port,
      config: value.config,
      importedAt: original.importedAt,
      sourceLink: jsonEncode(value.config) == jsonEncode(original.config)
          ? original.sourceLink
          : null,
    );
  }

  static String? routingWarning(VpnProfile profile) {
    if (profile.protocol != 'wireguard') return null;
    final endpoints = profile.config['endpoints'];
    if (endpoints is! List) return null;
    final prefixes = <String>[];
    for (final endpoint in endpoints.whereType<Map>()) {
      if (endpoint['type'] != 'wireguard' || endpoint['peers'] is! List) {
        continue;
      }
      for (final peer in (endpoint['peers'] as List).whereType<Map>()) {
        final value = peer['allowed_ips'];
        if (value is String) {
          prefixes.add(value);
        } else if (value is List) {
          prefixes.addAll(value.whereType<String>());
        }
      }
    }
    if (prefixes.contains('0.0.0.0/0') && prefixes.contains('::/0')) {
      return null;
    }
    final route = profile.config['route'];
    final rules = route is Map && route['rules'] is List
        ? route['rules'] as List
        : const [];
    if (prefixes.contains('0.0.0.0/0') &&
        rules.any(
          (r) => r is Map && r['ip_version'] == 6 && r['action'] == 'reject',
        )) {
      return 'This configuration tunnels IPv4 and blocks IPv6 to prevent it from bypassing the VPN.';
    }
    if (prefixes.contains('::/0') &&
        rules.any(
          (r) => r is Map && r['ip_version'] == 4 && r['action'] == 'reject',
        )) {
      return 'This configuration tunnels IPv6 and blocks IPv4 to prevent it from bypassing the VPN.';
    }
    if (route is Map && route['final'] == 'wg-bypass') {
      return 'This configuration tunnels only the AllowedIPs networks. Other destinations connect directly.';
    }
    return 'AllowedIPs does not cover every destination. Review the advanced routes.';
  }

  static Map<String, dynamic> _map(dynamic value) {
    if (value is! Map) {
      throw const FormatException('The configuration must be a JSON object.');
    }
    return Map<String, dynamic>.from(value);
  }

  static VpnProfile _raw(Map<String, dynamic> json, {String? name}) {
    final config = _map(jsonDecode(jsonEncode(json)));
    if (config['type'] is String) {
      final type = config['type'] as String;
      return _raw({
        supportedEndpointTypes.contains(type) ? 'endpoints' : 'outbounds': [
          config,
        ],
      }, name: name);
    }
    final outbounds = _nodes(config, 'outbounds');
    final endpoints = _nodes(config, 'endpoints');
    if (outbounds.isEmpty && endpoints.isEmpty) {
      throw const FormatException(
        'Add an outbound or endpoint to the configuration.',
      );
    }
    final tags = <String>{};
    var count = 0;
    for (final node in [...outbounds, ...endpoints]) {
      final type = node['type'];
      if (!(outbounds.contains(node)
              ? supportedOutboundTypes
              : supportedEndpointTypes)
          .contains(type)) {
        throw FormatException('Unsupported protocol type: $type');
      }
      if (type == 'openconnect') {
        for (final hook in ['csd', 'hip', 'tncc']) {
          final value = node[hook];
          if (value is Map &&
              (value['wrapper_path']?.toString().isNotEmpty ?? false)) {
            throw const FormatException(
              'Imported configurations cannot run an external OpenConnect wrapper.',
            );
          }
        }
      }
      _validateBuiltInOutbound(node);
      final tag = node['tag']?.toString() ?? 'profile-${count++}';
      if (tag.isEmpty || !tags.add(tag) || tag.startsWith('raah-')) {
        throw const FormatException(
          'Use unique configuration tags that do not start with raah-.',
        );
      }
      node['tag'] = tag;
    }
    config['outbounds'] = outbounds;
    if (endpoints.isNotEmpty) config['endpoints'] = endpoints;
    final nodes = [...outbounds, ...endpoints];
    final remote = nodes
        .where(
          (n) => !{
            'direct',
            'block',
            'dns',
            'selector',
            'urltest',
            'shadowtls',
          }.contains(n['type']),
        )
        .toList();
    if (remote.isEmpty) {
      throw const FormatException('Add at least one VPN or proxy outbound.');
    }
    final first = remote.first;
    final route = config['route'];
    if (route != null && route is! Map) {
      throw const FormatException('route must be a JSON object.');
    }
    final inbounds = config['inbounds'];
    if (inbounds != null && inbounds is! List) {
      throw const FormatException('inbounds must be an array.');
    }
    // Imported TUN settings cannot silently compete with the managed VPN TUN.
    if (inbounds is List &&
        inbounds.any((x) => x is Map && x['type'] == 'tun')) {
      throw const FormatException(
        'Remove the TUN inbound from the JSON. The app creates the TUN and per-app rules.',
      );
    }
    return _profile(config, first, name: name);
  }

  static List<Map<String, dynamic>> _nodes(
    Map<String, dynamic> config,
    String key,
  ) {
    final value = config[key];
    if (value == null) return [];
    if (value is! List) throw FormatException('$key must be an array.');
    return value.map(_map).toList();
  }

  static VpnProfile _profile(
    Map<String, dynamic> config,
    Map<String, dynamic> first, {
    String? name,
  }) {
    final protocol = first['type'] as String;
    final peers = first['peers'];
    final peer = peers is List && peers.isNotEmpty && peers.first is Map
        ? Map<String, dynamic>.from(peers.first as Map)
        : const <String, dynamic>{};
    final servers = first['servers'];
    final remote = servers is List && servers.isNotEmpty && servers.first is Map
        ? Map<String, dynamic>.from(servers.first as Map)
        : const <String, dynamic>{};
    final server =
        first['server']?.toString() ??
        peer['address']?.toString() ??
        remote['server']?.toString() ??
        '';
    final portSpecs = first['server_ports'];
    final firstPort = portSpecs is List && portSpecs.isNotEmpty
        ? portSpecs.first.toString()
        : portSpecs is String
        ? portSpecs
        : '';
    final hoppingPort = int.tryParse(firstPort.split(':').first) ?? 0;
    final port = first['server_port'] is int
        ? first['server_port'] as int
        : peer['port'] is int
        ? peer['port'] as int
        : remote['server_port'] is int
        ? remote['server_port'] as int
        : hoppingPort;
    final now = DateTime.now();
    return VpnProfile(
      id: '${now.microsecondsSinceEpoch}-${Random.secure().nextInt(0x7fffffff)}',
      name: name?.trim().isNotEmpty == true
          ? name!.trim()
          : (server.isNotEmpty ? server : protocol.toUpperCase()),
      protocol: protocol,
      server: server,
      port: port,
      config: config,
      importedAt: now,
    );
  }

  /// Return a saved URL only if it still represents the effective settings.
  static String? originalLinkFor(VpnProfile profile) {
    final source = profile.sourceLink;
    if (source == null ||
        !source.contains('://') ||
        source.startsWith('raah://') ||
        RegExp(r'[\r\n]').hasMatch(source)) {
      return null;
    }
    try {
      final restored = _decodeLink(source);
      if (jsonEncode(restored.config) == jsonEncode(profile.config)) {
        return source;
      }
    } on FormatException {
      // The effective configuration can still be shared as JSON.
    }
    return null;
  }

  static VpnProfile _link(
    String text, {
    String? name,
    ImportOptions options = const ImportOptions(),
  }) => _decodeLink(
    text,
    name: name,
    options: options,
  ).copyWith(sourceLink: text);

  static VpnProfile _decodeLink(
    String text, {
    String? name,
    ImportOptions options = const ImportOptions(),
  }) {
    if (text.startsWith('vmess://')) return _vmess(text, name: name);
    if (text.startsWith('ss://')) return _shadowsocks(text, name: name);
    final Uri uri;
    try {
      uri = Uri.parse(text);
    } catch (_) {
      throw const FormatException('Invalid link.');
    }
    if (uri.scheme.toLowerCase() == 'tor') {
      if (!uri.hasAuthority ||
          uri.authority.isNotEmpty ||
          uri.path.isNotEmpty ||
          uri.hasQuery) {
        throw const FormatException(
          'Use tor:// with an optional profile name.',
        );
      }
      return _raw({
        'type': 'tor',
        'tag': 'proxy',
      }, name: name ?? (uri.hasFragment ? uri.fragment : 'Tor'));
    }
    if (uri.host.isEmpty) {
      throw const FormatException('Enter a server address.');
    }
    if (uri.queryParametersAll.values.any((values) => values.length > 1)) {
      throw const FormatException('Link options must appear only once.');
    }
    final q = uri.queryParameters;
    _aliased(q, ['sni', 'serverName', 'peer']);
    _safeTls(q);
    final scheme = uri.scheme.toLowerCase();
    final type = switch (scheme) {
      'hy2' => 'hysteria2',
      'socks5' || 'socks4' || 'socks4a' => 'socks',
      'https' => 'http',
      _ => scheme,
    };
    if (type != 'http' && uri.path.isNotEmpty && uri.path != '/') {
      throw const FormatException(
        'Specify the transport in the link query or JSON. This protocol does not support a link path.',
      );
    }
    final defaultPort = switch (type) {
      'socks' => 1080,
      'ssh' => 22,
      'l2tp' => 500,
      'pptp' => 1723,
      _ => scheme == 'http' ? 80 : 443,
    };
    final port = uri.hasPort ? uri.port : defaultPort;
    _checkPort(port);
    final outbound = <String, dynamic>{
      'type': type,
      'tag': 'proxy',
      'server': uri.host,
      'server_port': port,
    };
    final auth = Uri.decodeComponent(uri.userInfo);
    switch (type) {
      case 'vless':
        _query(q, {
          'security',
          'type',
          'sni',
          'serverName',
          'fp',
          'pbk',
          'sid',
          'flow',
          'path',
          'host',
          'serviceName',
          'alpn',
          'encryption',
          'fm',
          'pcs',
          'packetEncoding',
          'headerType',
          'allowInsecure',
          'insecure',
        });
        final headerType = q['headerType'] ?? '';
        if (!{'', 'none', 'http'}.contains(headerType)) {
          throw const FormatException('Unsupported VLESS TCP header type.');
        }
        _uuid(auth);
        if (q['encryption'] != null && q['encryption'] != 'none') {
          throw const FormatException('VLESS only supports encryption=none.');
        }
        outbound['uuid'] = auth;
        if (q['flow']?.isNotEmpty == true) {
          if (q['flow'] != 'xtls-rprx-vision') {
            throw const FormatException('Invalid VLESS flow.');
          }
          outbound['flow'] = q['flow'];
        }
        _tls(outbound, q, uri.host, defaultEnabled: false);
        _transport(outbound, q);
        if (headerType == 'http') {
          if (outbound.containsKey('transport') || outbound['flow'] != null) {
            throw const FormatException(
              'VLESS TCP HTTP headers require raw TCP without Vision.',
            );
          }
          final defaultHost = uri.host.contains(':')
              ? '[${uri.host}]'
              : uri.host;
          final host = q['host']?.isNotEmpty == true ? q['host']! : defaultHost;
          final path = q['path']?.isNotEmpty == true ? q['path']! : '/';
          if (host.length > 512 ||
              !RegExp(r'^[A-Za-z0-9_.:\[\]-]+$').hasMatch(host) ||
              path.length > 2048 ||
              !path.startsWith('/') ||
              !RegExp(r'^[!-~]+$').hasMatch(path)) {
            throw const FormatException('Invalid VLESS TCP HTTP host or path.');
          }
          outbound['tcp_http_header'] = {'host': host, 'path': path};
        }
        if (q.containsKey('fm')) {
          if (outbound.containsKey('transport')) {
            throw const FormatException('VLESS TCP headers require raw TCP.');
          }
          outbound['tcp_header'] = _vlessTcpHeader(q['fm']!);
        }
        if (q.containsKey('pcs')) {
          if (q['security'] != 'tls') {
            throw const FormatException('VLESS certificate pins require TLS.');
          }
          (outbound['tls'] as Map)['certificate_sha256'] = _hexBase64(
            q['pcs']!,
            minBytes: 32,
            maxBytes: 32,
          );
        }
      case 'trojan':
        _query(q, {
          'security',
          'type',
          'sni',
          'serverName',
          'fp',
          'path',
          'host',
          'serviceName',
          'alpn',
          'allowInsecure',
          'insecure',
        });
        _required(auth, 'Trojan password');
        outbound['password'] = auth;
        _tls(outbound, q, uri.host, defaultEnabled: true);
        _transport(outbound, q);
      case 'anytls':
        _query(q, {
          'sni',
          'peer',
          'alpn',
          'fp',
          'insecure',
          'allowInsecure',
          'idle_session_check_interval',
          'idle_session_timeout',
          'min_idle_session',
        });
        _required(auth, 'AnyTLS password');
        outbound['password'] = auth;
        _tls(
          outbound,
          {...q, if (q['sni'] == null && q['peer'] != null) 'sni': q['peer']!},
          uri.host,
          defaultEnabled: true,
        );
        for (final field in [
          'idle_session_check_interval',
          'idle_session_timeout',
        ]) {
          if (q[field] != null) {
            _duration(q[field]!, field);
            outbound[field] = q[field];
          }
        }
        if (q['min_idle_session'] != null) {
          final count = int.tryParse(q['min_idle_session']!);
          if (count == null || count < 0) {
            throw const FormatException(
              'min_idle_session must be nonnegative.',
            );
          }
          outbound['min_idle_session'] = count;
        }
      case 'hysteria':
        _query(q, {
          'auth',
          'peer',
          'sni',
          'obfs',
          'upmbps',
          'downmbps',
          'alpn',
          'protocol',
          'mport',
          'hop_interval',
          'insecure',
          'allowInsecure',
        });
        if (q['protocol'] != null && q['protocol'] != 'udp') {
          throw const FormatException(
            'The current Hysteria engine supports protocol=udp only.',
          );
        }
        if (auth.isNotEmpty && q['auth'] != null && auth != q['auth']) {
          throw const FormatException(
            'The Hysteria link password and auth option conflict.',
          );
        }
        final password = q['auth'] ?? auth;
        _required(password, 'Hysteria password');
        outbound['auth_str'] = password;
        for (final field in ['upmbps', 'downmbps']) {
          final rate = int.tryParse(q[field] ?? '');
          if (rate == null || rate <= 0) {
            throw FormatException('Hysteria requires a positive $field value.');
          }
          outbound[field == 'upmbps' ? 'up_mbps' : 'down_mbps'] = rate;
        }
        if (q['obfs'] != null) outbound['obfs'] = q['obfs'];
        if (q['mport'] != null) {
          outbound['server_ports'] = _ports(q['mport']!);
          outbound.remove('server_port');
        }
        if (q['hop_interval'] != null) {
          _duration(q['hop_interval']!, 'hop_interval');
          outbound['hop_interval'] = q['hop_interval'];
        }
        _tls(
          outbound,
          {...q, if (q['sni'] == null && q['peer'] != null) 'sni': q['peer']!},
          uri.host,
          defaultEnabled: true,
        );
      case 'snell':
        _query(q, {
          'version',
          'psk',
          'userkey',
          'obfs',
          'obfs_mode',
          'obfs-host',
          'obfs_host',
          'mode',
          'reuse',
          'network',
          'encoding',
        });
        final version = int.tryParse(q['version'] ?? '');
        if (version != 4 && version != 6) {
          throw const FormatException('Specify Snell version 4 or 6.');
        }
        if (auth.isNotEmpty && q['psk'] != null && auth != q['psk']) {
          throw const FormatException(
            'The Snell PSK values in the link conflict.',
          );
        }
        var psk = q['psk'] ?? auth;
        if (q['encoding'] != null) {
          if (q['encoding'] != 'base64') {
            throw const FormatException('Snell only supports encoding=base64.');
          }
          try {
            psk = _decode64(psk);
          } catch (_) {
            throw const FormatException('Invalid encoded Snell PSK.');
          }
        }
        outbound.addAll({'version': version, 'psk': psk});
        if (q['userkey'] != null) outbound['userkey'] = q['userkey'];
        if (q['reuse'] != null) {
          if (!{'true', 'false', '0', '1'}.contains(q['reuse'])) {
            throw const FormatException('Snell reuse must be true or false.');
          }
          outbound['reuse'] = {'true', '1'}.contains(q['reuse']);
        }
        if (q['network'] != null) {
          if (!{'tcp', 'udp'}.contains(q['network'])) {
            throw const FormatException('Snell network must be tcp or udp.');
          }
          outbound['network'] = q['network'];
        }
        if (version == 4) {
          if (q['mode'] != null) {
            throw const FormatException(
              'The mode option is available in Snell 6 only.',
            );
          }
          final mode = _aliased(q, ['obfs', 'obfs_mode']) ?? 'none';
          if (!{'none', 'http'}.contains(mode)) {
            throw const FormatException(
              'Snell 4 supports obfs=none or obfs=http.',
            );
          }
          outbound['obfs_mode'] = mode;
          if (q['obfs-host'] != null || q['obfs_host'] != null) {
            if (mode != 'http') {
              throw const FormatException(
                'Snell obfs_host requires obfs=http.',
              );
            }
            outbound['obfs_host'] = _aliased(q, ['obfs-host', 'obfs_host']);
          }
        } else {
          if ([
            'obfs',
            'obfs_mode',
            'obfs-host',
            'obfs_host',
          ].any(q.containsKey)) {
            throw const FormatException('Use mode for Snell 6.');
          }
          final mode = q['mode'] ?? 'default';
          if (!{'default', 'unshaped', 'unsafe-raw'}.contains(mode)) {
            throw const FormatException('Invalid Snell 6 mode.');
          }
          outbound['mode'] = mode;
        }
        _validateSnell(outbound);
      case 'ssh':
        _query(q, {'hostkey', 'host_key'});
        final colon = auth.indexOf(':');
        final user = auth.isNotEmpty
            ? (colon < 0 ? auth : auth.substring(0, colon))
            : options.username ?? '';
        final password = colon < 0
            ? options.password
            : auth.substring(colon + 1);
        _required(user, 'SSH username');
        outbound['user'] = user;
        if (password?.isNotEmpty == true) outbound['password'] = password;
        if (options.privateKey?.isNotEmpty == true) {
          outbound['private_key'] = options.privateKey;
          if (options.privateKeyPassphrase?.isNotEmpty == true) {
            outbound['private_key_passphrase'] = options.privateKeyPassphrase;
          }
        }
        if (password?.isNotEmpty != true &&
            options.privateKey?.isNotEmpty != true) {
          throw const FormatException(
            'SSH requires a password or private key.',
          );
        }
        final hostKey = _aliased(q, ['hostkey', 'host_key']) ?? options.hostKey;
        if (hostKey == null || !_validHostKey(hostKey)) {
          throw const FormatException(
            'SSH requires an OpenSSH public host key to verify the server.',
          );
        }
        outbound['host_key'] = [hostKey.trim()];
      case 'hysteria2':
        _query(q, {
          'sni',
          'obfs',
          'obfs-password',
          'mport',
          'alpn',
          'insecure',
          'allowInsecure',
        });
        _required(auth, 'Hysteria 2 password');
        outbound['password'] = auth;
        _tls(outbound, q, uri.host, defaultEnabled: true);
        if (q['mport'] != null) {
          outbound['server_ports'] = _ports(q['mport']!);
          outbound.remove('server_port');
        }
        if (q['obfs'] != null) {
          if (q['obfs'] != 'salamander') {
            throw const FormatException('Unsupported obfs type.');
          }
          _required(q['obfs-password'] ?? '', 'obfs password');
          outbound['obfs'] = {
            'type': 'salamander',
            'password': q['obfs-password'],
          };
        }
      case 'tuic':
        _query(q, {
          'sni',
          'alpn',
          'congestion_control',
          'udp_relay_mode',
          'allow_insecure',
          'insecure',
          'allowInsecure',
        });
        final colon = auth.indexOf(':');
        if (colon < 0) {
          throw const FormatException('TUIC requires a UUID and password.');
        }
        final uuid = auth.substring(0, colon);
        final password = auth.substring(colon + 1);
        _uuid(uuid);
        _required(password, 'TUIC password');
        outbound.addAll({'uuid': uuid, 'password': password});
        _tls(outbound, q, uri.host, defaultEnabled: true);
        if (q['congestion_control'] != null) {
          if (!{'cubic', 'new_reno', 'bbr'}.contains(q['congestion_control'])) {
            throw const FormatException('Invalid congestion_control.');
          }
          outbound['congestion_control'] = q['congestion_control'];
        }
        if (q['udp_relay_mode'] != null) {
          if (!{'native', 'quic'}.contains(q['udp_relay_mode'])) {
            throw const FormatException('Invalid udp_relay_mode.');
          }
          outbound['udp_relay_mode'] = q['udp_relay_mode'];
        }
      case 'socks':
        _query(q, {});
        outbound['version'] = scheme == 'socks4'
            ? '4'
            : scheme == 'socks4a'
            ? '4a'
            : '5';
        _credentials(outbound, auth);
      case 'http':
        _query(q, {'sni'});
        _credentials(outbound, auth);
        if (uri.path.isNotEmpty && uri.path != '/') {
          outbound['path'] = Uri.decodeComponent(uri.path);
        }
        if (scheme == 'https') {
          outbound['tls'] = {
            'enabled': true,
            'server_name': q['sni'] ?? uri.host,
          };
        }
      case 'sstp' || 'softether' || 'l2tp' || 'pptp':
        _query(q, {
          if (type == 'l2tp') 'psk',
          if (type == 'sstp' || type == 'softether') 'sni',
          if (type == 'softether') 'hub',
        });
        final colon = uri.userInfo.indexOf(':');
        final user = colon < 0
            ? uri.userInfo
            : uri.userInfo.substring(0, colon);
        outbound['username'] = user.isEmpty
            ? options.username
            : Uri.decodeComponent(user);
        outbound['password'] = colon < 0
            ? options.password
            : Uri.decodeComponent(uri.userInfo.substring(colon + 1));
        if (type == 'softether') outbound['hub'] = q['hub'];
        if (type == 'l2tp') {
          outbound['psk'] = q['psk'];
        } else if (type != 'pptp') {
          _tls(outbound, q, uri.host, defaultEnabled: true);
        }
      default:
        throw FormatException(
          'The app cannot import $scheme links. Use a sing-box JSON configuration.',
        );
    }
    final label =
        name ??
        (uri.fragment.isNotEmpty ? Uri.decodeComponent(uri.fragment) : null);
    return _raw({
      'outbounds': [outbound],
    }, name: label);
  }

  static void _credentials(Map<String, dynamic> node, String auth) {
    if (auth.isEmpty) return;
    final i = auth.indexOf(':');
    node['username'] = i < 0 ? auth : auth.substring(0, i);
    node['password'] = i < 0 ? '' : auth.substring(i + 1);
  }

  static VpnProfile _vmess(String text, {String? name}) {
    final Map<String, dynamic> j;
    try {
      j = _map(jsonDecode(_decode64(text.substring(8))));
    } catch (_) {
      throw const FormatException('Invalid VMess link.');
    }
    final host = j['add']?.toString() ?? '';
    _required(host, 'Server address');
    final uuid = j['id']?.toString() ?? '';
    _uuid(uuid);
    final port = int.tryParse(j['port']?.toString() ?? '') ?? 0;
    _checkPort(port);
    final node = <String, dynamic>{
      'type': 'vmess',
      'tag': 'proxy',
      'server': host,
      'server_port': port,
      'uuid': uuid,
      'security': j['scy']?.toString().isNotEmpty == true ? j['scy'] : 'auto',
      'alter_id': int.tryParse(j['aid']?.toString() ?? '0') ?? 0,
    };
    if (j['allowInsecure'] == true || j['allowInsecure']?.toString() == '1') {
      throw const FormatException(
        'Enable TLS certificate verification in the configuration.',
      );
    }
    final tls = j['tls']?.toString() ?? '';
    if (tls.isNotEmpty && tls != 'none' && tls != 'tls') {
      throw const FormatException('Unsupported TLS option in VMess link.');
    }
    final q = <String, String>{
      'type': j['net']?.toString() ?? 'tcp',
      'path': j['path']?.toString() ?? '',
      'host': j['host']?.toString() ?? '',
      'serviceName': j['path']?.toString() ?? '',
    };
    if (tls == 'tls') {
      node['tls'] = {
        'enabled': true,
        'server_name': j['sni']?.toString().isNotEmpty == true
            ? j['sni']
            : host,
      };
    }
    _transport(node, q);
    return _raw({
      'outbounds': [node],
    }, name: name ?? j['ps']?.toString());
  }

  static VpnProfile _shadowsocks(String text, {String? name}) {
    var rest = text.substring(5);
    final hash = rest.indexOf('#');
    final label = hash >= 0
        ? Uri.decodeComponent(rest.substring(hash + 1))
        : null;
    if (hash >= 0) rest = rest.substring(0, hash);
    if (!rest.contains('@')) {
      try {
        rest = _decode64(rest);
      } catch (_) {
        throw const FormatException('Invalid Shadowsocks link.');
      }
    }
    final uri = Uri.tryParse('ss://$rest');
    if (uri == null || uri.host.isEmpty || !uri.hasPort) {
      throw const FormatException(
        'Enter a Shadowsocks server address and port.',
      );
    }
    _query(uri.queryParameters, {});
    _checkPort(uri.port);
    var credentials = Uri.decodeComponent(uri.userInfo);
    if (!credentials.contains(':')) {
      try {
        credentials = _decode64(credentials);
      } catch (_) {
        throw const FormatException('Invalid Shadowsocks method or password.');
      }
    }
    final i = credentials.indexOf(':');
    if (i < 1) {
      throw const FormatException('Enter a Shadowsocks method and password.');
    }
    final method = credentials.substring(0, i),
        password = credentials.substring(i + 1);
    _required(password, 'Shadowsocks password');
    return _raw({
      'outbounds': [
        {
          'type': 'shadowsocks',
          'tag': 'proxy',
          'server': uri.host,
          'server_port': uri.port,
          'method': method,
          'password': password,
        },
      ],
    }, name: name ?? label);
  }

  static void _transport(Map<String, dynamic> node, Map<String, String> q) {
    switch (q['type'] ?? 'tcp') {
      case '' || 'tcp' || 'raw':
        break;
      case 'ws':
        node['transport'] = {
          'type': 'ws',
          'path': q['path']?.isNotEmpty == true ? q['path'] : '/',
          if (q['host']?.isNotEmpty == true) 'headers': {'Host': q['host']},
        };
      case 'grpc':
        _required(q['serviceName'] ?? '', 'gRPC serviceName');
        node['transport'] = {'type': 'grpc', 'service_name': q['serviceName']};
      case 'httpupgrade':
        node['transport'] = {
          'type': 'httpupgrade',
          'path': q['path'] ?? '/',
          if (q['host']?.isNotEmpty == true) 'host': q['host'],
        };
      default:
        throw const FormatException(
          'Import a JSON configuration to use this transport.',
        );
    }
  }

  static void _tls(
    Map<String, dynamic> node,
    Map<String, String> q,
    String host, {
    required bool defaultEnabled,
  }) {
    final security = q['security'] ?? (defaultEnabled ? 'tls' : 'none');
    if (!{'none', 'tls', 'reality', ''}.contains(security)) {
      throw const FormatException('Unsupported security mode in link.');
    }
    if (q['packetEncoding']?.isNotEmpty == true) {
      node['packet_encoding'] = q['packetEncoding'];
    }
    if (security == 'none' || security.isEmpty) return;
    final tls = <String, dynamic>{
      'enabled': true,
      'server_name': q['sni'] ?? q['serverName'] ?? host,
    };
    if (q['alpn']?.isNotEmpty == true) tls['alpn'] = q['alpn']!.split(',');
    if (q['fp']?.isNotEmpty == true) {
      tls['utls'] = {'enabled': true, 'fingerprint': q['fp']};
    }
    if (security == 'reality') {
      _required(q['pbk'] ?? '', 'Reality public key');
      tls['reality'] = {
        'enabled': true,
        'public_key': q['pbk'],
        'short_id': q['sid'] ?? '',
      };
      tls.putIfAbsent('utls', () => {'enabled': true, 'fingerprint': 'chrome'});
    }
    node['tls'] = tls;
  }

  static Map<String, String> _vlessTcpHeader(String value) {
    const unsupported = FormatException(
      'VLESS FinalMask requires one static TCP header-custom exchange.',
    );
    final Map<String, dynamic> mask;
    try {
      mask = _map(jsonDecode(value));
    } on FormatException {
      throw unsupported;
    }
    final tcp = mask['tcp'];
    if (mask.length != 1 || tcp is! List || tcp.length != 1) {
      throw unsupported;
    }
    final header = _map(tcp.single);
    if (header.length != 2 || header['type'] != 'header-custom') {
      throw unsupported;
    }
    final settings = _map(header['settings']);
    if (settings.keys.any(
          (key) => !{'clients', 'servers', 'errors'}.contains(key),
        ) ||
        (settings.containsKey('errors') &&
            (settings['errors'] is! List ||
                (settings['errors'] as List).isNotEmpty))) {
      throw unsupported;
    }
    String packet(String direction) {
      final sequences = settings[direction];
      if (sequences is! List ||
          sequences.length != 1 ||
          sequences.single is! List ||
          (sequences.single as List).length != 1) {
        throw unsupported;
      }
      final item = _map((sequences.single as List).single);
      if (item.length != 2 ||
          item['type'] != 'hex' ||
          item['packet'] is! String) {
        throw unsupported;
      }
      return _hexBase64(item['packet'] as String, minBytes: 1, maxBytes: 4096);
    }

    return {'client': packet('clients'), 'server': packet('servers')};
  }

  static String _hexBase64(
    String text, {
    required int minBytes,
    required int maxBytes,
  }) {
    if (text.length.isOdd ||
        text.length < minBytes * 2 ||
        text.length > maxBytes * 2 ||
        !RegExp(r'^[0-9a-fA-F]+$').hasMatch(text)) {
      throw const FormatException(
        'Invalid VLESS hexadecimal header or certificate pin.',
      );
    }
    return base64Encode([
      for (var i = 0; i < text.length; i += 2)
        int.parse(text.substring(i, i + 2), radix: 16),
    ]);
  }

  static void _safeTls(Map<String, String> q) {
    for (final key in ['allowInsecure', 'allow_insecure', 'insecure']) {
      if (q[key] != null &&
          !{'0', 'false', ''}.contains(q[key]!.toLowerCase())) {
        throw const FormatException(
          'Remove the insecure option to require TLS certificate verification.',
        );
      }
    }
  }

  static void _duration(String value, String field) {
    if (!RegExp(r'^(?:\d+(?:\.\d+)?(?:ns|us|µs|ms|s|m|h))+$').hasMatch(value)) {
      throw FormatException('$field must be a duration such as 30s or 2m.');
    }
  }

  static String? _aliased(Map<String, String> query, List<String> names) {
    final values = names
        .where(query.containsKey)
        .map((name) => query[name]!)
        .toSet();
    if (values.length > 1) {
      throw FormatException('Conflicting values for ${names.join('/')}.');
    }
    return values.firstOrNull;
  }

  static List<String> _ports(String text) {
    final ports = text
        .split(',')
        .map((x) => x.trim().replaceAll('-', ':'))
        .toList();
    for (final range in ports) {
      final values = range.split(':');
      if (values.isEmpty || values.length > 2) {
        throw const FormatException('Invalid port range.');
      }
      final numbers = values.map(int.tryParse).toList();
      if (numbers.any((x) => x == null || x < 1 || x > 65535) ||
          (numbers.length == 2 && numbers[0]! > numbers[1]!)) {
        throw const FormatException('Invalid port range.');
      }
    }
    return ports
        .map((value) => value.contains(':') ? value : '$value:$value')
        .toList();
  }

  static bool _validHostKey(String key) {
    final parts = key.trim().split(RegExp(r'\s+'));
    if (parts.length < 2 ||
        !RegExp(
          r'^(ssh-(?:ed25519|rsa|dss)|ecdsa-sha2-nistp(?:256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)$',
        ).hasMatch(parts[0])) {
      return false;
    }
    try {
      final bytes = base64.decode(parts[1]);
      if (bytes.length < 8) return false;
      final length =
          (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
      if (length < 1 || length > bytes.length - 4) return false;
      return utf8.decode(bytes.sublist(4, 4 + length)) == parts[0];
    } catch (_) {
      return false;
    }
  }

  static void _validateEditorNodes(Map<String, dynamic> config) {
    final nodes = [
      ..._nodes(config, 'outbounds'),
      ..._nodes(config, 'endpoints'),
    ];
    final tags = nodes.map((n) => n['tag']).toSet();
    for (final node in nodes) {
      final type = node['type'];
      if ({'selector', 'urltest'}.contains(type)) {
        final children = node['outbounds'];
        if (children is! List ||
            children.isEmpty ||
            children.any((x) => !tags.contains(x))) {
          throw const FormatException(
            'selector and urltest outbounds must reference existing tags.',
          );
        }
        continue;
      }
      if (type == 'wireguard') {
        WireGuardImporter.validateEndpoint(node);
        continue;
      }
      if ({'direct', 'block', 'dns', 'tailscale', 'tor'}.contains(type)) {
        continue;
      }
      if (type == 'openvpn-client' &&
          node['servers'] is List &&
          (node['servers'] as List).isNotEmpty) {
        continue;
      }
      final server = node['server'];
      if (server is! String ||
          server.trim().isEmpty ||
          RegExp(r'\s').hasMatch(server)) {
        throw FormatException('$type requires a valid server address.');
      }
      final port = node['server_port'];
      if (type != 'openconnect' && !(type == 'ssh' && port == null)) {
        if (port != null) {
          if (port is! int) {
            throw const FormatException('server_port must be an integer.');
          }
          _checkPort(port);
        } else if (node['server_ports'] == null) {
          throw const FormatException('Enter server_port or server_ports.');
        }
      }
      if ({'vless', 'vmess', 'tuic'}.contains(type)) {
        _uuid(node['uuid']?.toString() ?? '');
      }
      if ({
        'trojan',
        'anytls',
        'shadowsocks',
        'tuic',
        'hysteria2',
      }.contains(type)) {
        _required(node['password']?.toString() ?? '', 'password');
      }
      if (type == 'shadowsocks') {
        _required(node['method']?.toString() ?? '', 'method');
      }
      if (type == 'snell') _validateSnell(node);
      if (type == 'ssh') {
        if (node['password']?.toString().isNotEmpty != true &&
            node['private_key']?.toString().isNotEmpty != true &&
            node['private_key_path']?.toString().isNotEmpty != true) {
          throw const FormatException(
            'SSH requires a password or private key.',
          );
        }
        final keys = node['host_key'];
        final values = keys is String
            ? [keys]
            : keys is List
            ? keys
            : [];
        if (values.isEmpty ||
            values.any((k) => k is! String || !_validHostKey(k))) {
          throw const FormatException('SSH requires a valid public host key.');
        }
      }
    }
    final route = config['route'];
    if (route is Map &&
        route['final'] != null &&
        !tags.contains(route['final'])) {
      throw const FormatException(
        'route.final must reference an existing outbound.',
      );
    }
  }

  static void _validateBuiltInOutbound(Map<String, dynamic> node) {
    final type = node['type'];
    if (type == 'pptp') {
      node.addAll(normalizePptpOutbound(node));
      return;
    }
    if (type == 'tor') {
      if (node.keys.any((key) => key != 'type' && key != 'tag')) {
        throw const FormatException('Tor profiles only accept type and tag.');
      }
      return;
    }
    if (!{'ikev2', 'l2tp', 'sstp', 'softether', 'masque'}.contains(type)) {
      return;
    }
    final server = node['server'];
    if (server is! String || server.isEmpty || RegExp(r'\s').hasMatch(server)) {
      throw FormatException('$type requires a valid server address.');
    }
    final port =
        node['server_port'] ?? (type == 'ikev2' || type == 'l2tp' ? 500 : 443);
    if (port is! int) {
      throw const FormatException('server_port must be an integer.');
    }
    _checkPort(port);
    node['server_port'] = port;

    bool hasString(String key) =>
        node[key] is String && (node[key] as String).isNotEmpty;
    if (type == 'ikev2') {
      if (hasString('psk')
          ? !hasString('local_id') ||
                node.containsKey('username') ||
                node.containsKey('password')
          : !hasString('username') || !hasString('password')) {
        throw const FormatException(
          'IKEv2 requires username/password or a pre-shared key and local ID.',
        );
      }
      return;
    }
    if (type == 'l2tp') {
      if (!hasString('psk') ||
          !hasString('username') ||
          !hasString('password')) {
        throw const FormatException(
          'L2TP/IPsec requires a pre-shared key, username, and password.',
        );
      }
      return;
    }
    if ((type == 'sstp' || type == 'softether') &&
        (!hasString('username') || !hasString('password'))) {
      throw FormatException('$type requires a username and password.');
    }
    if (type == 'softether' && !hasString('hub')) {
      throw const FormatException('SoftEther requires a virtual hub name.');
    }
    if (type == 'masque' &&
        !{null, 'connect-ip', 'connect-udp'}.contains(node['mode'])) {
      throw const FormatException(
        'MASQUE mode must be connect-ip or connect-udp.',
      );
    }
    final tls = node['tls'];
    if (tls != null &&
        (tls is! Map || tls['enabled'] == false || tls['insecure'] == true)) {
      throw FormatException('$type requires TLS certificate verification.');
    }
  }

  static void _validateSnell(Map<String, dynamic> node) {
    if (node['version'] != 4 && node['version'] != 6) {
      throw const FormatException('Snell version must be 4 or 6.');
    }
    final psk = node['psk'];
    if (psk is! String || psk.isEmpty) {
      throw const FormatException('Enter the Snell PSK.');
    }
    if (node['version'] == 6 &&
        (utf8.encode(psk).length < 12 || utf8.encode(psk).length > 255)) {
      throw const FormatException(
        'A Snell 6 PSK must be between 12 and 255 bytes.',
      );
    }
  }

  static void _query(Map<String, String> q, Set<String> allowed) {
    final unknown = q.keys.where((k) => !allowed.contains(k)).toList();
    if (unknown.isNotEmpty) {
      throw FormatException(
        'Unsupported link options (${unknown.join(', ')}). Use a JSON configuration.',
      );
    }
  }

  static void _required(String value, String field) {
    if (value.isEmpty) throw FormatException('$field is required.');
  }

  static void _checkPort(int port) {
    if (port < 1 || port > 65535) {
      throw const FormatException('Port must be between 1 and 65535.');
    }
  }

  static void _uuid(String uuid) {
    if (!RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(uuid)) {
      throw const FormatException('Invalid UUID.');
    }
  }

  static String _decode64(String text) => utf8.decode(
    base64Url.decode(
      base64Url.normalize(
        text
            .replaceAll(RegExp(r'\s'), '')
            .replaceAll('+', '-')
            .replaceAll('/', '_'),
      ),
    ),
  );
}
