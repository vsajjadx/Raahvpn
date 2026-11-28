# Protocols and profile imports

These formats are supported by the bundled sing-box 1.14.4 engine and Raah adapters.

| Protocol | Import format | Requirements |
| --- | --- | --- |
| VLESS / Reality | `vless://` or JSON | Match the server UUID, transport, TLS/Reality settings, and flow. Raw TCP links support legacy HTTP framing (`headerType=http`), one static hexadecimal FinalMask header in each direction (`fm`) and a TLS certificate SHA-256 pin (`pcs`). |
| VMess | `vmess://` or JSON | Uses the common encoded JSON format. Unrecognized parameters produce an error. |
| Trojan | `trojan://` or JSON | Requires a password and valid TLS. |
| Shadowsocks | `ss://` or JSON | Supports SIP002 and the engine's ciphers. Plugin compatibility depends on the configuration. |
| Hysteria 2 | `hysteria2://`, `hy2://`, or JSON | Match QUIC and obfuscation settings to the server. |
| Hysteria 1 | `hysteria://` or JSON | Set the upload and download rates and required authentication. |
| TUIC | `tuic://` or JSON | Match the server UUID, password, ALPN, and TLS settings. |
| SOCKS 4/4a/5 | `socks://`, `socks4://`, `socks4a://`, `socks5://`, or JSON | Encryption depends on the surrounding transport. |
| HTTP / HTTPS proxy | `http://`, `https://`, or JSON | HTTP CONNECT carries TCP. Import a proxy URL separately from a subscription URL. |
| AnyTLS | `anytls://` or JSON | Match the password and TLS settings to the server. |
| Snell | `snell://` or JSON | Requires version 4 or 6 and an explicit PSK. The pinned core includes Snell support. |
| SSH | `ssh://` or JSON | Enter the server host key using `hostkey`, `host_key`, or the import form. The outbound carries TCP. |
| ShadowTLS | JSON with `type: shadowtls` | Typically requires an upstream outbound and the corresponding chain. |
| NaiveProxy | JSON with `type: naive` | Keep the matching Cronet library with the engine. |
| WireGuard | `.conf` file or JSON endpoint with `type: wireguard` | Imports `AllowedIPs` and DNS. Shell hooks and unsupported options are rejected. |
| OpenVPN | `.ovpn` file or JSON endpoint with `type: openvpn-client` | Use inline certificates and keys or the username/password form. Interactive MFA challenges are outside this release. |
| OpenConnect | JSON endpoint with `type: openconnect` | Covers engine modes for AnyConnect, GlobalProtect, Fortinet, F5, and Pulse. Requires noninteractive authentication. |
| Tailscale | JSON endpoint with `type: tailscale` | Use an auth key and prepared parameters. Interactive login and the Tailscale SSH server are outside this release. |
| Tor | `tor://` or JSON with `type: tor` | The bundled Tor client carries TCP. |
| IKEv2 / IPsec | JSON with `type: ikev2` | Uses EAP-MSCHAPv2 with a valid certificate or `psk` with `local_id`. ESP uses UDP encapsulation with NAT-T. |
| L2TP / IPsec | `l2tp://user:password@host?psk=key` or JSON with `type: l2tp` | Requires an IPv4 peer with IKEv1 Main Mode, an IPsec pre-shared key, UDP NAT-T, AES-CBC/MODP-2048, and PPP MS-CHAPv2. Carries IPv4 TCP and UDP. Raah initiates key renewal based on the negotiated time limits. |
| PPTP on Windows | `pptp://user:password@host` or standalone JSON with `type: pptp` | Uses Windows RAS with MS-CHAPv2 and MPPE over IPv4 on TCP 1723 and GRE. Requires All apps, Strict routing, default DNS and MTU, and bypass options off. The persistent Windows network protection toggle must be off. The adapter uses its own temporary traffic filters. |
| SSTP | `sstp://user:password@host` or JSON | Requires valid TLS and MS-CHAPv2. Carries IPv4 TCP and UDP. |
| SoftEther | `softether://user:password@host?hub=DEFAULT` or JSON | Requires valid TLS, a username and password, and a hub with DHCP. Carries IPv4 TCP and UDP. |
| MASQUE | JSON with `type: masque` | CONNECT-IP over HTTP/3 is the default. CONNECT-UDP carries UDP. |

## Files and subscriptions

WireGuard imports preserve `AllowedIPs`. A profile for selected networks can route other destinations directly. With a default route for one IP family, the importer blocks the other family. Windows persistent protection rejects direct fallbacks.

The OpenVPN importer handles supported directives and reports a line number for input it cannot convert. Use supported inline blocks for certificates and keys. When the file contains `auth-user-pass`, enter the credentials in the form or an inline block. Scripts, external files, external PKCS#12 bundles, and interactive challenges are outside the importer.

Subscriptions can return JSON or lists of recognized links, including supported Base64 formats. Responses require valid HTTPS and are limited to 2 MiB. A manual refresh validates the complete response before replacing the existing profiles. A refresh can replace local edits to profiles managed by that subscription.

## Protocols outside this release

| Protocol | Status |
| --- | --- |
| PPTP on Android | Direct PPTP needs raw GRE access. Android does not expose it to ordinary VPN apps. |

WebSocket, HTTP/2, gRPC, and Reality/TLS are transport or security options. Use the options specified by the server.

## Advanced JSON

Raah accepts an outbound, a collection of `outbounds` or `endpoints`, or an advanced configuration. Raah creates the TUN interface and reserves `raah-*` tags. It places app routing, DNS interception, IPv6 handling, and split-routing decisions before imported rules. Compatible DNS and route settings are retained and can take precedence over the app's default DNS selection.

Strict routing sends imported DNS through a tunnel outbound and removes DNS client-subnet hints. Bootstrap lookups are for connecting to the VPN infrastructure. Profiles with direct routes or local DNS require turning off Strict routing. Explicit app, LAN, and country exclusions use the direct network. Review configurations from trusted sources. The [sing-box 1.14.4 source](https://github.com/SagerNet/sing-box/tree/v1.14.4) defines the pinned schema.

PPTP profiles use the Windows connection state. Real Delay, exit location, and automatic selection by measured delay are unavailable for PPTP profiles.
