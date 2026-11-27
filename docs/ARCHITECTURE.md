# Architecture and runtime boundaries

The Flutter UI and the logic for profiles, imports, subscriptions, and rules are shared across platforms. Raah uses sing-box 1.14.4 for networking and relies on it for protocols and cryptography. Each platform has a native adapter that manages tunnel lifecycle and permissions.

## Android

Flutter communicates with Kotlin through MethodChannel and EventChannel. After the user grants VPN permission through the system prompt, `VpnService` creates the TUN interface and passes its descriptor to libbox. Outbound sockets use `protect` to keep traffic from looping back into the VPN. The foreground service displays a persistent notification and cleans up the TUN interface, the network callback, and the engine on disconnect or permission revocation. The service publishes the connection result once the engine is running and the TUN descriptor is available.

Include mode uses `addAllowedApplication`, and exclude mode uses `addDisallowedApplication`. The two modes are mutually exclusive. A removed or invalid package causes startup to fail. Android allows one active VPN per user profile. Whether you can select an app in a work profile or another user's profile depends on the current profile's access to it.

To support service recovery, the app encrypts the active configuration with **AES-256-GCM and an Android Keystore key** and writes it atomically to a private directory excluded from backup. Recovery requires an unlocked user profile, valid VPN permission, and permission to restore the connection. The app uses `START_STICKY` after service termination and a boot receiver for Always-on on versions with the required APIs. An explicit disconnect clears recovery permission and the connection's saved configuration. A startup error can leave the configuration available for a later attempt.

The app blocks the known libbox 1.14.4 snapshot at `configuration.json` and disables power and OOM reporting. These safeguards depend on paths in that version and need review when the engine is upgraded. Profile encryption may leave internal endpoint data, caches, or files explicitly requested by advanced JSON outside its scope. The app sets `allowBackup=false`.

Android controls Always-on and lockdown. Raah opens the system settings for users to manage them. On API 29 and above, it reads the actual state from a connected `VpnService`, using a short probe without a TUN interface when needed. If the read fails, it reports the state as unknown. Automatic recovery may fail before the first unlock or on devices with manufacturer restrictions.

## Portable Windows app

`raah.exe` is a pure Go host that embeds the Flutter web build and displays it through WebView2. `raah-runtime.exe` runs alongside it and manages the engine and system protection. The Flutter/C++ Windows build uses the same helper. The portable build generates the x64 PE executable and its icon and manifest resources on Linux, with no need for a Windows C compiler.

The host listens only on `127.0.0.1` on a random port. Embedded assets are served under a random path, and the token is injected only into the local index page. The API requires exact Host and Origin matches, a random bearer token, size-limited JSON, and commands from an allowlist. External pages receive no public bindings. Content Security Policy and the absence of CORS keep other pages from accessing the API. The host relays requests to the helper as concurrent JSON-RPC calls over standard input and output so a pending connection attempt can be canceled.

The helper validates the configuration with the engine, restricts its temporary directory to the current user and SYSTEM through an ACL, then starts the engine. It reports the connection as ready once the TUN interface is up and the authenticated loopback controller is available. It attempts to delete the configuration file at that point and also runs cleanup after exit. Windows Job Objects tie the lifetime of the helper and engine subprocesses to their owning processes. WFP rules enforce the kill switch.

Per-app routing uses `process_path` and `process_name`. Browser helpers, services, and multiprocess applications may need multiple rules. Windows can resolve DNS through a shared service, which can make it impossible to identify the requesting app. Some excluded apps may still use the tunnel's DNS.

## Persistent WFP protection

Protection is off by default and activates only when the user enables it. Raah uses fixed GUIDs for its provider, sublayer, and filters. All replacements take place in a single transaction so an error preserves the previous rules. The reported protection state comes from the rules currently installed on the system.

IPv4 and IPv6 rules use the `ALE_AUTH_CONNECT` and `ALE_AUTH_RECV_ACCEPT` layers. Narrow allow rules for loopback, the engine, the TUN interface, and essential DHCP and NDP traffic precede the final block rule. The helper manages only Raah's firewall rules and leaves general Windows Firewall settings alone. It updates the interface identifier after recreating the TUN interface. The block rule remains in effect while the tunnel is down.

This mode requires a full-tunnel configuration. It rejects app exclusions, LAN bypass, direct routes, selectors that include a direct outbound, and direct DNS. The engine itself needs network access to establish the VPN, so the protection policy validates the configuration and restricts direct routing.

The persistent rules survive app exit and crashes. `raah.exe --network-unlock` and `network-unlock.cmd` remove only Raah's rules and work without the WebView2 UI. The `raah-runtime.exe protection off` command can also restore network access directly and requires administrator privileges. Protection before the Base Filtering Engine (BFE) starts and successful reauthorization of every existing flow remain unverified on Windows.

## Profiles and subscriptions

Android uses Flutter secure storage for the vault and the Android Keystore for service recovery. The Windows helper stores selected application keys using the current user's DPAPI and a private ACL. The helper also handles the WebView2 host's settings so they survive random port changes that would reset access to localStorage. In a standard browser, profiles and subscriptions stay in session memory only.

Subscriptions require HTTPS with certificate validation. Requests allow up to three redirects, all over HTTPS, with a 20-second timeout and a maximum response size of 2 MiB. Subscription URLs may contain secret tokens and are stored with profiles in the encrypted vault. An update parses the entire response before saving profiles and their subscription associations together. An invalid response leaves existing data intact. Subscription updates run when the user requests them.

Import advanced JSON only from trusted sources. DNS and endpoint settings and additional inbounds can change network behavior. Raah uses the bundled Tor client and accepts only `type` and `tag` in Tor outbounds. Configuration options that execute external files are blocked. Treat exported profiles as confidential. Malware running as the same user or an administrator may be able to access data protected by encryption at rest.
