class ProtocolInfo {
  const ProtocolInfo(
    this.id,
    this.name,
    this.category, {
    this.uri = false,
    this.note = '',
    this.external = false,
  });
  final String id;
  final String name;
  final String category;
  final bool uri;
  final bool external;
  final String note;
  List<String> get importFormats => external
      ? const []
      : id == 'wireguard'
      ? const ['.conf', 'JSON']
      : id == 'openvpn-client'
      ? const ['.ovpn', 'JSON']
      : uri
      ? const ['LINK', 'JSON']
      : const ['JSON'];
}

const protocols = <ProtocolInfo>[
  ProtocolInfo('vless', 'VLESS + Reality', 'sing-box', uri: true),
  ProtocolInfo('vmess', 'VMess', 'sing-box', uri: true),
  ProtocolInfo('trojan', 'Trojan', 'sing-box', uri: true),
  ProtocolInfo('shadowsocks', 'Shadowsocks', 'sing-box', uri: true),
  ProtocolInfo('hysteria2', 'Hysteria 2', 'sing-box', uri: true),
  ProtocolInfo('tuic', 'TUIC', 'sing-box', uri: true),
  ProtocolInfo('socks', 'SOCKS 4/5', 'sing-box', uri: true),
  ProtocolInfo(
    'http',
    'HTTP / HTTPS',
    'sing-box',
    uri: true,
    note: 'HTTP CONNECT carries TCP only.',
  ),
  ProtocolInfo(
    'wireguard',
    'WireGuard',
    'sing-box',
    note: 'Import .conf or JSON. AllowedIPs routes are preserved.',
  ),
  ProtocolInfo(
    'openvpn-client',
    'OpenVPN',
    'sing-box',
    note: 'Import .ovpn or JSON. Unsupported options cause an import error.',
  ),
  ProtocolInfo(
    'openconnect',
    'OpenConnect',
    'sing-box',
    note: 'JSON for AnyConnect, GlobalProtect, Fortinet, F5, and Pulse. Interactive authentication is unavailable.',
  ),
  ProtocolInfo(
    'tailscale',
    'Tailscale',
    'sing-box',
    note: 'JSON with auth_key. Interactive sign-in is unavailable.',
  ),
  ProtocolInfo('anytls', 'AnyTLS', 'sing-box', uri: true),
  ProtocolInfo(
    'hysteria',
    'Hysteria',
    'sing-box',
    uri: true,
    note: 'Hysteria 1 link with explicit upload and download rates.',
  ),
  ProtocolInfo(
    'shadowtls',
    'ShadowTLS',
    'sing-box',
    note: 'JSON config with an upstream outbound.',
  ),
  ProtocolInfo(
    'ssh',
    'SSH',
    'sing-box',
    uri: true,
    note: 'Requires a verified host public key. SSH carries TCP only.',
  ),
  ProtocolInfo(
    'naive',
    'NaiveProxy',
    'sing-box',
    note: 'Import JSON. Availability depends on the engine build and platform.',
  ),
  ProtocolInfo(
    'tor',
    'Tor',
    'Built in',
    uri: true,
    note: 'Bundled Tor client. Import tor:// to route TCP traffic through Tor.',
  ),
  ProtocolInfo(
    'snell',
    'Snell',
    'sing-box',
    uri: true,
    note: 'Version 4 or 6 with an explicit PSK in a link or JSON.',
  ),
  ProtocolInfo(
    'ikev2',
    'IKEv2 / IPsec',
    'Built in',
    note: 'Import JSON with EAP-MSCHAPv2 credentials or a pre-shared key.',
  ),
  ProtocolInfo(
    'l2tp',
    'L2TP / IPsec',
    'Built in',
    uri: true,
    note: 'Requires an IPsec pre-shared key, username, and password. Carries IPv4 traffic.',
  ),
  ProtocolInfo(
    'pptp',
    'PPTP',
    'Windows',
    uri: true,
    note: 'Windows system adapter. Requires MS-CHAPv2 and MPPE. Carries IPv4 traffic.',
  ),
  ProtocolInfo(
    'sstp',
    'SSTP',
    'Built in',
    uri: true,
    note: 'Uses verified TLS and MS-CHAPv2. Carries IPv4 TCP and UDP.',
  ),
  ProtocolInfo(
    'softether',
    'SoftEther',
    'Built in',
    uri: true,
    note: 'Requires a DHCP-enabled virtual hub and username/password. Carries IPv4 TCP and UDP.',
  ),
  ProtocolInfo(
    'masque',
    'MASQUE',
    'Built in',
    note: 'Import JSON for HTTP/3 CONNECT-IP or UDP-only CONNECT-UDP.',
  ),
];

const supportedOutboundTypes = {
  'vless',
  'vmess',
  'trojan',
  'shadowsocks',
  'hysteria',
  'hysteria2',
  'tuic',
  'socks',
  'http',
  'anytls',
  'ssh',
  'naive',
  'snell',
  'shadowtls',
  'tor',
  'ikev2',
  'l2tp',
  'pptp',
  'sstp',
  'softether',
  'masque',
  'selector',
  'urltest',
  'direct',
  'block',
  'dns',
};
const supportedEndpointTypes = {
  'wireguard',
  'openvpn-client',
  'openconnect',
  'tailscale',
};
