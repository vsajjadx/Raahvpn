# Raah Windows runtime helper

Pure Go, Windows x64, `CGO_ENABLED=0`. The desktop host launches
`raah-runtime.exe serve` and exchanges one JSON request/response per line over
private inherited pipes. `core/sing-box.exe` and its Cronet DLL are beside the
helper. Requests are handled concurrently so `disconnect` can cancel startup.

Supported methods: `capabilities`, `status`, `connect`, `replaceActive`, `disconnect`, `listApps`,
`secureRead`, `secureWrite`, `protectionStatus`, `setProtection`. Responses mirror
the request `id`. Optional status events have `event: "status"` and `data`.

Credentials use current-user DPAPI and a user/SYSTEM-only protected directory.
Only four exact application keys are accepted: `raah.vault.v2`, migration
`raah.profiles.v1`, `raah.setting.raah.settings.v1` and
`raah.setting.raah.selected.v1`; each value is limited to 8 MiB.
Engine errors are redacted. The child engine belongs to a kill-on-close job.

With Strict routing enabled and a full-tunnel sing-box profile, the runtime opens
a temporary WFP policy before launching the engine. It authorizes the managed
adapter once it is ready and keeps blocking physical-network traffic through
engine failure and protected server replacements. A stopped session with an active
block reports `trafficBlocked: true`. Disconnect releases the session filters
after the engine stops, and Windows removes them when the runtime exits.
The engine needs physical connectivity to reach the VPN server, including
hostname bootstrap when required. App split tunneling, explicit direct routes,
and Strict routing off can reach the physical network as configured.
Changing to or from Windows PPTP requires an explicit disconnect.

Persistent WFP protection is **opt-in**, requires Administrator, and supports
full-tunnel mode only. It owns stable provider, sublayer and filter keys, applies
updates transactionally, and never changes global firewall defaults or foreign
rules. It filters both ALE_AUTH_CONNECT and ALE_AUTH_RECV_ACCEPT for IPv4/IPv6.
Turning it on while disconnected blocks ordinary incoming and outgoing traffic
on physical interfaces until the tunnel connects. Physical-interface listeners,
including remote access, can consequently stop accepting connections while it
is enabled. It remains installed after the helper closes or the
machine reboots; boot-stage protection before BFE starts is not guaranteed.
The engine, loopback, DHCP/NDP and the managed TUN interface are permitted.
DHCP exceptions require the system `svchost.exe` application ID and the correct
client/server ports; outgoing requests are restricted to broadcast/multicast
destinations. Incoming DHCPv6 replies require a link-local source. NDP permits
only ICMPv6 types 133–136, code zero, bounded link-local/multicast destinations
or link-local/initial-unspecified sources as appropriate to direction.
Provider/sublayer updates and recovery run in one WFP transaction; failed
updates leave the previous rules in place. Permits do not clear the action
right, so they cannot override unrelated Windows Firewall block policies.
Windows reauthorizes ALE flows on policy changes; the behavior of existing
flows, transition timing and abrupt termination must still be checked on a
Windows device. This source does not claim packet-loss-free transitions or a
verified absence of leaks.

Recovery from an elevated terminal:

```powershell
.\raah-runtime.exe protection off
```

Keep this executable available while protection is enabled. Removing the
application does not automatically remove persistent filters. This recovery
command deletes only Raah-owned keys, without resetting Windows Firewall.

Build on Linux or Windows with Go 1.25.5+:

```sh
go test ./...
CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -buildvcs=false -trimpath -o raah-runtime.exe .
```

The source cross-compiles; actual WFP behavior, DPAPI, WebView host IPC and TUN
connections still require Windows testing. No protection filters are activated
by building or running the portable policy tests on Linux.

On elevated Windows, `RAAH_WFP_WINDOWS_SMOKE=1` enables
`TestSessionProtectionWindowsAPI` to validate both temporary policy shapes with
BFE in uncommitted transactions.

WFP types/constants in `internal/wfp` are adapted from the pinned GPL-covered
sing-tun source, with local DWORD-return wrappers and transaction APIs. See its
`PROVENANCE.txt` and the project's GPL license.
