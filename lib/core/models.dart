import 'dart:convert';

enum RoutingMode { all, include, exclude }

enum DnsProvider { cloudflare, quad9, custom }

class AppRule {
  const AppRule({required this.id, required this.name, this.path});
  final String id;
  final String name;
  final String? path;
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    if (path != null) 'path': path,
  };
  factory AppRule.fromJson(Map<String, dynamic> json) => AppRule(
    id: json['id'] as String,
    name: json['name'] as String? ?? json['id'] as String,
    path: json['path'] as String?,
  );
}

class VpnSettings {
  const VpnSettings({
    this.routingMode = RoutingMode.all,
    this.apps = const [],
    this.bypassLan = false,
    this.bypassIran = false,
    this.ipv6 = true,
    this.dns = DnsProvider.cloudflare,
    this.customDns = 'https://1.1.1.1/dns-query',
    this.mtu = 1500,
    this.strictRoute = true,
  });
  final RoutingMode routingMode;
  final List<AppRule> apps;
  final bool bypassLan;
  final bool bypassIran;
  final bool ipv6;
  final DnsProvider dns;
  final String customDns;
  final int mtu;
  final bool strictRoute;

  bool get usesDirectRouting =>
      routingMode != RoutingMode.all || bypassLan || bypassIran;

  VpnSettings copyWith({
    RoutingMode? routingMode,
    List<AppRule>? apps,
    bool? bypassLan,
    bool? bypassIran,
    bool? ipv6,
    DnsProvider? dns,
    String? customDns,
    int? mtu,
    bool? strictRoute,
  }) => VpnSettings(
    routingMode: routingMode ?? this.routingMode,
    apps: apps ?? this.apps,
    bypassLan: bypassLan ?? this.bypassLan,
    bypassIran: bypassIran ?? this.bypassIran,
    ipv6: ipv6 ?? this.ipv6,
    dns: dns ?? this.dns,
    customDns: customDns ?? this.customDns,
    mtu: mtu ?? this.mtu,
    strictRoute: strictRoute ?? this.strictRoute,
  );
  Map<String, dynamic> toJson() => {
    'routingMode': routingMode.name,
    'apps': apps.map((a) => a.toJson()).toList(),
    'bypassLan': bypassLan,
    'bypassIran': bypassIran,
    'ipv6': ipv6,
    'dns': dns.name,
    'customDns': customDns,
    'mtu': mtu,
    'strictRoute': strictRoute,
  };
  factory VpnSettings.fromJson(Map<String, dynamic> json) => VpnSettings(
    routingMode: RoutingMode.values.firstWhere(
      (x) => x.name == json['routingMode'],
      orElse: () => RoutingMode.all,
    ),
    apps: (json['apps'] as List? ?? [])
        .map((x) => AppRule.fromJson(Map<String, dynamic>.from(x as Map)))
        .toList(),
    bypassLan: json['bypassLan'] as bool? ?? false,
    bypassIran: json['bypassIran'] as bool? ?? false,
    ipv6: json['ipv6'] as bool? ?? true,
    dns: DnsProvider.values.firstWhere(
      (x) => x.name == json['dns'],
      orElse: () => DnsProvider.cloudflare,
    ),
    customDns: json['customDns'] as String? ?? 'https://1.1.1.1/dns-query',
    mtu: json['mtu'] as int? ?? 1500,
    strictRoute: json['strictRoute'] as bool? ?? true,
  );
}

class VpnProfile {
  VpnProfile({
    required this.id,
    required this.name,
    required this.protocol,
    required this.server,
    required this.port,
    required Map<String, dynamic> config,
    required this.importedAt,
    this.sourceLink,
  }) : config = Map<String, dynamic>.unmodifiable(config);
  final String id;
  final String name;
  final String protocol;
  final String server;
  final int port;
  final Map<String, dynamic> config;
  final DateTime importedAt;
  final String? sourceLink;
  bool get advanced =>
      config.containsKey('dns') ||
      config.containsKey('route') ||
      config.containsKey('inbounds');
  VpnProfile copyWith({
    String? name,
    String? sourceLink,
    bool clearSourceLink = false,
  }) => VpnProfile(
    id: id,
    name: name ?? this.name,
    protocol: protocol,
    server: server,
    port: port,
    config: config,
    importedAt: importedAt,
    sourceLink: clearSourceLink ? null : sourceLink ?? this.sourceLink,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'protocol': protocol,
    'server': server,
    'port': port,
    'config': config,
    if (sourceLink != null) 'sourceLink': sourceLink,
    'importedAt': importedAt.toIso8601String(),
  };
  factory VpnProfile.fromJson(Map<String, dynamic> json) => VpnProfile(
    id: json['id'] as String,
    name: json['name'] as String,
    protocol: json['protocol'] as String,
    server: json['server'] as String,
    port: json['port'] as int,
    config: Map<String, dynamic>.from(json['config'] as Map),
    importedAt: DateTime.parse(json['importedAt'] as String),
    sourceLink: json['sourceLink'] as String?,
  );
  String exportConfig() => const JsonEncoder.withIndent('  ').convert(config);
}

class LogEntry {
  LogEntry(this.message, {this.level = 'info'}) : time = DateTime.now();
  final DateTime time;
  final String message;
  final String level;
}
