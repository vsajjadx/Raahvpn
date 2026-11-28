import 'dart:convert';

import 'iran_routing.dart';
import 'models.dart';
import 'pptp.dart';

class ConfigBuilder {
  static const _serverDns = 'raah-server-dns';
  static const _bootstrapDns = 'raah-bootstrap';
  static Map<String, dynamic> build(
    VpnProfile profile,
    VpnSettings settings, {
    required String platform,
    IranRouting? iranRouting,
  }) {
    final iran = settings.bypassIran ? iranRouting : null;
    if (settings.bypassIran && iran == null) {
      throw const FormatException(
        'The bundled Iranian routing rules could not be loaded.',
      );
    }
    if (settings.mtu < 1280 || settings.mtu > 9000) {
      throw const FormatException('MTU must be between 1280 and 9000.');
    }
    if (settings.routingMode != RoutingMode.all && settings.apps.isEmpty) {
      throw const FormatException(
        'Select at least one app to use split tunneling.',
      );
    }
    final config = Map<String, dynamic>.from(
      jsonDecode(jsonEncode(profile.config)) as Map,
    );
    final outbounds = (config['outbounds'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x as Map))
        .toList();
    final endpoints = (config['endpoints'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x as Map))
        .toList();
    final nodes = [...outbounds, ...endpoints];
    if (nodes.any((node) => node['type'] == 'pptp')) {
      if (platform != 'windows') {
        throw const FormatException('PPTP is available only on Windows.');
      }
      if (config.keys.any((key) => key != 'outbounds') || outbounds.length != 1) {
        throw const FormatException('Import PPTP as a standalone profile.');
      }
      if (settings.usesDirectRouting ||
          settings.dns != DnsProvider.cloudflare ||
          settings.mtu != 1500 ||
          !settings.strictRoute) {
        throw const FormatException(
          'PPTP requires All apps, Strict routing, default DNS and MTU, and bypass options off.',
        );
      }
      return {
        'outbounds': [normalizePptpOutbound(outbounds.single)],
      };
    }
    for (final node in nodes.where((node) => node['type'] == 'tor')) {
      if (node.keys.any((key) => key != 'type' && key != 'tag')) {
        throw const FormatException('Tor profiles only accept type and tag.');
      }
    }
    if (nodes.any(
      (node) =>
          node['type'] == 'openconnect' &&
          ['csd', 'hip', 'tncc'].any(
            (hook) =>
                node[hook] is Map &&
                ((node[hook] as Map)['wrapper_path']?.toString().isNotEmpty ??
                    false),
          ),
    )) {
      throw const FormatException(
        'External OpenConnect wrappers are unsupported.',
      );
    }
    final route = Map<String, dynamic>.from(config['route'] as Map? ?? {});
    final selected =
        nodes
            .where((x) => x['type'] == 'selector' || x['type'] == 'urltest')
            .firstOrNull ??
        nodes
            .where(
              (x) =>
                  !{'direct', 'block', 'dns', 'shadowtls'}.contains(x['type']),
            )
            .firstOrNull;
    if (selected == null) {
      throw const FormatException('The configuration has no usable outbound.');
    }
    final configuredTarget = route['final'] as String? ?? selected['tag'] as String;
    final target = settings.strictRoute &&
            configuredTarget == 'wg-bypass' &&
            _hasWireGuardDefaultRouteWithoutOtherFamily(endpoints)
        ? selected['tag'] as String
        : configuredTarget;
    if (!nodes.any((x) => x['tag'] == target)) {
      throw const FormatException(
        'route.final must reference an existing outbound.',
      );
    }
    bool routesDirect(String tag, [Set<String>? visited]) {
      if (tag == 'raah-direct' || tag == IranRouting.direct) return true;
      final seen = visited ?? <String>{};
      if (!seen.add(tag)) return false;
      final node = nodes.where((node) => node['tag'] == tag).firstOrNull;
      if (node?['type'] == 'direct') return true;
      if (node?['type'] != 'selector' && node?['type'] != 'urltest') return false;
      return [
        if (node?['default'] case final String tag) tag,
        ...(node?['outbounds'] as List? ?? []).whereType<String>(),
      ].any((member) => routesDirect(member, seen));
    }
    if (settings.strictRoute &&
        (routesDirect(target) || _usesDirectRoute(route['rules'], routesDirect))) {
      throw const FormatException(
        'Strict routing blocks direct routes in this profile. Turn it off only if the profile is meant to bypass the VPN.',
      );
    }
    outbounds.add({'type': 'direct', 'tag': 'raah-direct'});
    if (iran != null) {
      final ruleSets = route['rule_set'] as List? ?? [];
      if (ruleSets.any(
            (ruleSet) =>
                ruleSet is Map &&
                {
                  IranRouting.domains,
                  IranRouting.addresses,
                }.contains(ruleSet['tag']),
          ) ||
          nodes.any((node) => node['tag'] == IranRouting.direct)) {
        throw const FormatException(
          'Imported routing tags conflict with Iranian bypass.',
        );
      }
      route['rule_set'] = [...ruleSets, ...iran.ruleSets];
      outbounds.add({
        'type': 'direct',
        'tag': IranRouting.direct,
        'domain_resolver': IranRouting.dns,
      });
    }
    config['outbounds'] = outbounds;
    final inbounds = (config['inbounds'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x as Map))
        .toList();
    if (inbounds.any((x) => x['type'] == 'tun' || x['tag'] == 'raah-tun')) {
      throw const FormatException(
        'Remove the extra TUN inbound from the configuration.',
      );
    }
    inbounds.add({
      'type': 'tun',
      'tag': 'raah-tun',
      'interface_name': platform == 'windows' ? 'Raah' : 'tun0',
      // Capture IPv6 even when disabled, then reject it below to prevent a leak.
      'address': ['172.28.0.1/30', 'fdfe:dcba:9876::1/126'],
      'mtu': settings.mtu,
      'auto_route': true,
      'strict_route': settings.strictRoute,
      'stack': 'mixed', 'dns_mode': 'hijack',
      'dns_address': ['172.28.0.2', 'fdfe:dcba:9876::2'],
    });
    config['inbounds'] = inbounds;
    final rules = <Map<String, dynamic>>[
      {'action': 'sniff'},
      {'protocol': 'dns', 'action': 'hijack-dns'},
      if (!settings.ipv6) {'ip_version': 6, 'action': 'reject'},
    ];
    if (platform == 'windows' && settings.routingMode != RoutingMode.all) {
      final paths = <String>[], names = <String>[];
      for (final app in settings.apps) {
        final value = app.path?.trim().isNotEmpty == true
            ? app.path!.trim()
            : app.id.trim();
        if (value.contains('\\') || value.contains('/')) {
          if (!RegExp(r'^[A-Za-z]:[\\/]').hasMatch(value) ||
              !value.toLowerCase().endsWith('.exe')) {
            throw const FormatException(
              'Enter the full path to the Windows executable.',
            );
          }
          paths.add(value);
        } else {
          if (!RegExp(
            r'^[^\\/:*?"<>|]+\.exe$',
            caseSensitive: false,
          ).hasMatch(value)) {
            throw const FormatException(
              'The Windows app name must end in .exe.',
            );
          }
          names.add(value);
        }
      }
      final matches = <Map<String, dynamic>>[
        if (paths.isNotEmpty) {'process_path': paths},
        if (names.isNotEmpty) {'process_name': names},
      ];
      rules.add({
        'type': 'logical',
        'mode': 'or',
        'rules': matches,
        'invert': settings.routingMode == RoutingMode.include,
        'action': 'route',
        'outbound': 'raah-direct',
      });
      route['find_process'] = true;
    }
    if (platform == 'android' && settings.routingMode != RoutingMode.all) {
      for (final app in settings.apps) {
        if (!RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$')
            .hasMatch(app.id)) {
          throw const FormatException('Invalid Android package ID.');
        }
      }
    }
    if (settings.bypassLan) {
      rules.add({
        'ip_is_private': true,
        'action': 'route',
        'outbound': 'raah-direct',
      });
    }
    if (iran != null) {
      rules.add({
        'rule_set': [IranRouting.domains, IranRouting.addresses],
        'action': 'route',
        'outbound': IranRouting.direct,
      });
      final app = IranRouting.appMatch(platform);
      if (app.isNotEmpty) {
        rules.add({...app, 'action': 'route', 'outbound': IranRouting.direct});
      }
    }
    final existingRules = route['rules'];
    if (existingRules != null && existingRules is! List) {
      throw const FormatException('route.rules must be an array.');
    }
    route['rules'] = [...rules, ...existingRules as List? ?? []];
    route['final'] = target;
    // The Android platform protect(fd) callback is installed by sing-box only
    // when auto_detect_interface is enabled. Otherwise outbound sockets can
    // re-enter our own VPN instead of reaching the physical network.
    if (platform == 'windows' || platform == 'android') {
      route['auto_detect_interface'] = true;
    }
    final dns = config['dns'];
    if (dns != null && dns is! Map) {
      throw const FormatException('dns must be a JSON object.');
    }
    final dnsMap = Map<String, dynamic>.from(dns as Map? ?? {});
    final servers = (dnsMap['servers'] as List? ?? [])
        .map((x) => Map<String, dynamic>.from(x as Map))
        .toList();
    if (servers.any((x) => (x['tag']?.toString() ?? '').startsWith('raah-'))) {
      throw const FormatException(
        'Use imported DNS tags that do not start with raah-.',
      );
    }
    final defaultResolver = route['default_domain_resolver'];
    if ({_serverDns, _bootstrapDns}.contains(dnsMap['final']) ||
        defaultResolver == _serverDns ||
        (defaultResolver is Map && defaultResolver['server'] == _serverDns) ||
        _usesBootstrapDns(dnsMap['rules']) ||
        _usesBootstrapDns(route['rules'])) {
      throw const FormatException(
        'Network DNS is reserved for VPN server names.',
      );
    }
    if (settings.strictRoute) {
      _removeDnsClientSubnet(dnsMap);
      _removeDnsClientSubnet(route['rules']);
      for (final server in servers) {
        _removeDnsClientSubnet(server);
        final type = server['type'];
        if (type == 'hosts' || type == 'fakeip') continue;
        if (!{'udp', 'tcp', 'tls', 'https', 'quic', 'h3'}.contains(type)) {
          throw const FormatException(
            'Strict routing requires imported DNS servers to use a supported transport through the VPN.',
          );
        }
        final detour = server['detour'];
        if (detour == null || detour == '') {
          server['detour'] = target;
        } else if (detour is! String || routesDirect(detour)) {
          throw const FormatException(
            'Strict routing blocks DNS detours that bypass the VPN.',
          );
        }
        final tls = server['tls'];
        if (tls is Map && (tls['enabled'] == false || tls['insecure'] == true)) {
          throw const FormatException(
            'Strict routing requires verification of imported DNS certificates.',
          );
        }
      }
      if (!settings.ipv6) dnsMap['strategy'] = 'ipv4_only';
    }
    var usesNetworkDns = false;
    for (final node in outbounds) {
      final server = node['server'];
      final detour = node['detour'];
      // Only the first hop needs the device resolver. A chained proxy can
      // resolve its server through the preceding proxy.
      if ((node['type'] == 'vless' || node['type'] == 'shadowsocks') &&
          (detour == null || detour == '') &&
          server is String &&
          !server.contains(':') &&
          !RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(server) &&
          !node.containsKey('domain_resolver')) {
        node['domain_resolver'] = _serverDns;
        usesNetworkDns = true;
      }
    }
    // Preserve encrypted bootstrap for other outbounds and named DNS endpoints.
    // Application DNS uses the selected VPN outbound.
    servers.add({
      'type': 'https',
      'tag': _bootstrapDns,
      'server': '1.1.1.1',
      'server_port': 443,
      'path': '/dns-query',
      'tls': {'enabled': true, 'server_name': 'cloudflare-dns.com'},
      // DNS transports dial directly when detour is omitted. sing-box 1.14
      // rejects a detour to an otherwise unconfigured direct outbound at start.
    });
    if (usesNetworkDns) {
      servers.add({'tag': _serverDns, 'type': 'local'});
    }

    if (dns == null ||
        dns['servers'] == null ||
        ((dns)['servers'] as List).isEmpty) {
      final uri = _dnsUri(settings);
      final host = uri.host;
      final ipLiteral =
          host.contains(':') ||
          RegExp(r'^\d{1,3}(\.\d{1,3}){3}$').hasMatch(host);
      servers.insert(0, {
        'type': 'https',
        'tag': 'raah-dns',
        'server': host,
        'server_port': uri.hasPort ? uri.port : 443,
        'path': uri.path.isEmpty ? '/dns-query' : uri.path,
        'tls': {'enabled': true, 'server_name': host},
        if (!ipLiteral) 'domain_resolver': _bootstrapDns,
        'detour': target,
      });
      dnsMap['final'] = 'raah-dns';
      dnsMap['strategy'] = settings.ipv6 ? 'prefer_ipv4' : 'ipv4_only';
    }
    if (iran != null) {
      servers.add({'tag': IranRouting.dns, 'type': 'local'});
      dnsMap['rules'] = [
        {
          'rule_set': [IranRouting.domains],
          'action': 'route',
          'server': IranRouting.dns,
        },
        ...dnsMap['rules'] as List? ?? [],
      ];
    }
    if (nodes.any((node) => node['type'] == 'tor' && node['tag'] == target)) {
      final fake = servers.whereType<Map>()
          .where((server) => server['type'] == 'fakeip').firstOrNull;
      final fakeTag = fake?['tag'] as String? ?? 'raah-tor-onion';
      if (fake == null) {
        servers.add({
          'type': 'fakeip',
          'tag': fakeTag,
          'inet4_range': '198.18.0.0/15',
          if (settings.ipv6) 'inet6_range': 'fc00::/18',
        });
      }
      dnsMap['rules'] = [
        {
          'domain_suffix': ['.onion'],
          'query_type': [if (settings.ipv6) 'AAAA', 'A'],
          'action': 'route',
          'server': fakeTag,
        },
        {'domain_suffix': ['.onion'], 'action': 'reject'},
        ...dnsMap['rules'] as List? ?? [],
      ];
    }
    dnsMap['servers'] = servers;
    config['dns'] = dnsMap;
    route.putIfAbsent('default_domain_resolver', () => _bootstrapDns);
    config['route'] = route;
    config['log'] = {'level': 'warn', 'timestamp': true};
    return config;
  }

  static bool _hasWireGuardDefaultRouteWithoutOtherFamily(
    List<Map<String, dynamic>> endpoints,
  ) {
    final endpoint = endpoints.singleOrNull;
    if (endpoint?['type'] != 'wireguard') return false;
    final peers = endpoint?['peers'] as List? ?? [];
    final prefixes = [
      for (final peer in peers.whereType<Map>())
        ...switch (peer['allowed_ips']) {
          final String prefix => [prefix],
          final List prefixes => prefixes.whereType<String>(),
          _ => const <String>[],
        },
    ];
    return (prefixes.contains('0.0.0.0/0') &&
            prefixes.every((prefix) => !prefix.contains(':'))) ||
        (prefixes.contains('::/0') &&
            prefixes.every((prefix) => prefix.contains(':')));
  }

  static bool _usesDirectRoute(Object? value, bool Function(String) isDirect) {
    if (value is Map) {
      final outbound = value['outbound'];
      return (outbound is String && isDirect(outbound)) ||
          value.values.any((child) => _usesDirectRoute(child, isDirect));
    }
    return value is List &&
        value.any((child) => _usesDirectRoute(child, isDirect));
  }

  static bool _usesBootstrapDns(Object? value) {
    if (value is Map) {
      return {_serverDns, _bootstrapDns}.contains(value['server']) ||
          value.values.any(_usesBootstrapDns);
    }
    return value is List && value.any(_usesBootstrapDns);
  }

  static void _removeDnsClientSubnet(Object? value) {
    if (value is Map) {
      value.remove('client_subnet');
      for (final child in value.values) {
        _removeDnsClientSubnet(child);
      }
    } else if (value is List) {
      for (final child in value) {
        _removeDnsClientSubnet(child);
      }
    }
  }

  static Uri _dnsUri(VpnSettings settings) {
    final text = switch (settings.dns) {
      DnsProvider.cloudflare => 'https://1.1.1.1/dns-query',
      DnsProvider.quad9 => 'https://9.9.9.9/dns-query',
      DnsProvider.custom => settings.customDns.trim(),
    };
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      throw const FormatException(
        'Enter a valid HTTPS URL for custom DNS, without credentials or a query.',
      );
    }
    return uri;
  }
}
