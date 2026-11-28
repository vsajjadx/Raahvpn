# Third-party software and distribution

Raah's original source is licensed under **GPL-3.0-or-later**. Copyright (C) 2026 Raah contributors. The full GPL version 3 is in [LICENSE](LICENSE). This file identifies major components; it is not an exhaustive license inventory for every transitive dependency of a particular build.

## VPN core

- L2TP/IPsec includes MIT-licensed [Veepin source](https://github.com/xen0bit/veepin/tree/bcac1789f0a7eaa7687b2777d6d6765fb87158e0) for IKEv1, ESP, L2TP, and PPP. The source changes and MIT notice are included in `patches/sing-box-1.14.4-l2tp.patch`.
- The bundled Iran domain and IP routing data comes from [Chocolate4U/Iran-sing-box-rules](https://github.com/Chocolate4U/Iran-sing-box-rules/tree/99e8211732df9597b413bfb5a1f0d59b4d9d0e2a) (GPL-3.0). Raah decompiles `geosite-ir.srs` and `geoip-ir.srs` to JSON and normalizes the country-code suffixes.
- **sing-box 1.14.4**, Copyright (C) 2022 nekohasekai, GPL-3.0-or-later. Source commit: [`c005f35300ce76427dc285481ec5695f5b179cd2`](https://github.com/SagerNet/sing-box/tree/c005f35300ce76427dc285481ec5695f5b179cd2). The upstream notice is preserved in [docs/licenses/sing-box.LICENSE](docs/licenses/sing-box.LICENSE). Upstream also restricts using its name or implying association without prior consent; Raah is an independent client and is not an official sing-box product.
- Windows obtains `libcronet.dll` from the verified official `sing-box-1.14.4-windows-amd64.zip` (SHA-256 `99185d75d314a07dbba4a130c8ad986cbeb629a07927975636b341ca61f991df`). `scripts/build_windows_core.sh` builds `sing-box.exe` from the verified source with the complete upstream Windows feature tags. The installed manifest identifies the actual binary and patch.
- Both platforms apply `patches/sing-box-1.14.4-clash-delay-context.patch`. It preserves the TLS 1.3 key shares selected by Reality fingerprints for compatibility with current Xray servers, and retains the engine's trust store in Real Delay. Certificate verification remains enabled.
- Android builds libbox from that pinned source plus the patch above using `github.com/sagernet/gomobile v0.1.13`. The core's `go.mod`/`go.sum`, build scripts, build tags and all included dependencies determine the additional notices and corresponding source required by a given distribution.
- The bundled protocol patches add Tor 0.4.9.17, IKEv2, SSTP, SoftEther and standard MASQUE. Tor's runtime manifest identifies the signed Tor Project and Guardian Project packages, licenses and sources. IKEv2 includes the MIT-licensed go-ipsec and go-tun2net sources in `third_party/ikev2-dependencies.tar.gz` and uses MPL-2.0 layeh.com/radius. SSTP uses MIT-licensed SwiftSSTP and Veepin code. SoftEther uses the Apache-2.0 Secon engine. Their full license notices and pinned source references ship under `licenses`.
- **Wintun 0.14.1** is embedded in the pinned sing-tun Windows implementation. The Go wrapper files identify an MIT license; the **prebuilt Wintun DLL has a separate license**. The official prebuilt-binaries license is preserved in [docs/licenses/WINTUN-PREBUILT.txt](docs/licenses/WINTUN-PREBUILT.txt), retrieved from [the official 0.14.1 package](https://www.wintun.net/builds/wintun-0.14.1.zip). Do not describe the DLL itself as MIT-licensed.
- **Cronet/Chromium**, included by upstream as `libcronet.dll` and in relevant libbox builds, includes BSD-style and multiple third-party licenses. Consult the pinned [`cronet-go`](https://github.com/SagerNet/cronet-go) module and its referenced Chromium revision for the complete notice set and source/build requirements. Copying `libcronet.dll` alone does not supply those notices.

## Interface and application dependencies

Flutter/Dart and Flutter packages retain their individual licenses. Flutter collects package license entries into its runtime license registry. The precise resolved dependency set is recorded in `pubspec.lock`.

| Component | License / source |
| --- | --- |
| Flutter, Dart, Flutter localizations, Material UI | BSD-style; [Flutter](https://github.com/flutter/flutter), [Dart SDK](https://github.com/dart-lang/sdk) |
| flutter_secure_storage | BSD-3-Clause; [package](https://pub.dev/packages/flutter_secure_storage/license) |
| shared_preferences | BSD-3-Clause; [package](https://pub.dev/packages/shared_preferences/license) |
| path_provider | BSD-3-Clause; [package](https://pub.dev/packages/path_provider/license) |
| path | BSD-3-Clause; [package](https://pub.dev/packages/path/license) |
| file_picker | MIT; [package](https://pub.dev/packages/file_picker/license) |
| zxing2 0.2.4 | BSD-3-Clause; [package](https://pub.dev/packages/zxing2/license) |
| ZXing Android Embedded 4.3.0 and ZXing core 3.4.1 | Apache License 2.0; [license and notices](docs/licenses/ZXING-ANDROID.txt), [Android scanner](https://github.com/journeyapps/zxing-android-embedded/tree/v4.3.0), and [ZXing core](https://github.com/zxing/zxing/tree/zxing-3.4.1) |
| Vazirmatn font, Copyright 2022 The Vazirmatn Project Authors | SIL Open Font License 1.1; full text in [assets/fonts/OFL.txt](assets/fonts/OFL.txt), [source](https://github.com/rastikerdar/vazirmatn) |
| Roboto fallback font bundled with the web preview | Apache License 2.0; full text in [web/fonts/ROBOTO-LICENSE.txt](web/fonts/ROBOTO-LICENSE.txt), [source](https://github.com/googlefonts/roboto-2) |
| Country flag images from FlagCDN | Public domain flag artwork, with [source attribution](assets/flags/ATTRIBUTION.md). |

## Offline IP map

The map uses the [DB-IP City Lite database](https://db-ip.com/) under CC BY 4.0 and public-domain [Natural Earth data](https://www.naturalearthdata.com/). Source versions, modifications, and regeneration instructions are recorded in [the bundled attribution](assets/ip_map/ATTRIBUTION.md).

## Before distributing binaries

Retain this notice, the GPL, upstream notices, both font licenses and all notices required by the actual compiled dependency set. For GPL-covered binaries, provide the complete corresponding source in a form and delivery method satisfying GPLv3, including relevant modifications and build/install scripts. For an Android build embedding libbox, the GPL obligations apply to the combined distributed program. The Windows client is also offered under GPL-3.0-or-later. The delivery archive includes the exact primary sing-box source in `third_party/sing-box-v1.14.4.tar.gz`; see [source distribution details](docs/SOURCE_DISTRIBUTION.md) for its provenance and architecture limits.

The CI artifact is a development build, not a complete public-distribution compliance bundle: a full transitive license/source inventory, Chromium/Cronet notices, production signing and release packaging must be completed before a public release. A source URL in this document is provenance information and does not by itself discharge every corresponding-source obligation.

## Windows portable host and native helper (0.2)

- **go-webview2**, pinned `v0.0.0-20260205173254-56598839c808`, MIT; copyright John Chadwick and portions Serge Zaitsev. Source is vendored in `desktop/windows/vendor/github.com/jchv/go-webview2`; full notice in [desktop/windows/licenses/go-webview2-MIT.txt](desktop/windows/licenses/go-webview2-MIT.txt).
- **go-winloader**, pinned `v0.0.0-20250406163304-c1995be93bd1`, **ISC**; full notice in [desktop/windows/licenses/go-winloader-ISC.txt](desktop/windows/licenses/go-winloader-ISC.txt). It is vendored with the host.
- **Microsoft WebView2Loader SDK binaries**, redistributed with a BSD 3-Clause notice in the pinned package; the exact notice is preserved in [desktop/windows/licenses/WebView2-SDK-BSD.txt](desktop/windows/licenses/WebView2-SDK-BSD.txt). This is the loader, not a bundled Evergreen browser runtime. Evergreen is obtained by the user from Microsoft under its applicable terms.
- **golang.org/x/sys**, BSD-style; the host pins `v0.0.0-20210218145245-beda7e5e158e`, and the native helper pins `v0.47.0`. Sources and licenses are vendored in their respective Go modules. The host's notice is preserved in [desktop/windows/licenses/golang-x-sys-BSD.txt](desktop/windows/licenses/golang-x-sys-BSD.txt).
- **WFP bindings/constants** in `native/windows-runtime/internal/wfp` are adapted from [SagerNet/sing-tun `040db71fcd33`](https://github.com/SagerNet/sing-tun/tree/040db71fcd33/internal/winsys), **GPL-3.0-or-later**. Provenance and upstream license are preserved in that directory. The local wrappers, policy planner and helper are provided under the project's GPL license.

The portable packaging script preserves these notices in `licenses/`. Both Go modules include vendor source for reproducible dependency access without fetching modules. The handwritten COFF resource generator copies the original icon images and manifest; it does not introduce a third-party resource compiler. Go's toolchain and runtime retain their own BSD-style license; its full text is preserved in [desktop/windows/licenses/Go-runtime-BSD.txt](desktop/windows/licenses/Go-runtime-BSD.txt).
