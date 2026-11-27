# Contents of the 0.2 source archive

The 0.2 archive includes source code, prebuilt engines, and the compiled Windows UI so the portable build can be rebuilt with Go and Python. A fresh Git checkout may lack these generated files. The scripts also provide ways to build or download them.

| Path | Contents |
| --- | --- |
| `lib/`, `test/` | Flutter source, link, WireGuard, and OpenVPN importers, subscriptions, controller, storage, and tests. |
| `android/` | VpnService and the native bridge, Keystore, encrypted recovery, and system protection status queries. |
| `android/app/libs/libbox.aar` | Version 1.14.4 engine for **arm64-v8a and x86_64**. The archive contains only these 64-bit binaries. |
| `desktop/windows/` | Go/WebView2 host, authenticated HTTP and IPC, file picker, tests, and the PE resource generator. |
| `desktop/windows/web/` | Bundled Flutter UI build used to rebuild the portable package without Flutter. |
| `desktop/windows/vendor/` | Pinned source for Go WebView2, the loader, and x/sys, plus license notices. |
| `native/windows-runtime/` | Go helper that runs the engine and implements DPAPI, persistent WFP, and related policies, with tests and vendored dependencies. |
| `windows/` | Alternate native Flutter/C++ build for Windows, which uses the same helper. |
| `windows/core/` | Official x64 engine, Cronet, the upstream license, and the checksum manifest. |
| `third_party/sing-box-v1.14.4.tar.gz` | Exact upstream engine source. The current build uses it without creating a synthetic Git repository. |
| `scripts/` | Verified engine downloads, AAR and portable Windows build scripts, and related tests. |
| `web/`, `assets/`, `docs/` | UI assets, fonts, licenses, architecture documentation, and test evidence. |

`raah.exe` provides the Windows UI, `raah-runtime.exe` is its runtime helper, and `core/sing-box.exe` is the networking engine. Keep the entire portable package together when moving it. The 0.2 Windows binaries were built on Linux. Windows runtime and VPN traffic tests were still pending for that build.

## Provenance and checksums

- Engine `sing-box 1.14.4`
- Upstream commit `c005f35300ce76427dc285481ec5695f5b179cd2`
- SHA-256 of the official Windows amd64 archive `99185d75d314a07dbba4a130c8ad986cbeb629a07927975636b341ca61f991df`
- SHA-256 of the bundled source archive `42a0b10a9bf456a98a0ee44ca998398d201ad15e73b1726d131e34380bf102ef`
- SHA-256 of the bundled AAR for both architectures `5599706592fb75a83c43758f6f3bf36799e6cae96076a7e3f254a89aea869d33`

The build report and accompanying checksum file record the hashes of the final release files. Rebuilt binaries may have different hashes depending on the tool versions, environment, and build options.

## Rebuild the portable Windows app without Flutter

Run this from the archive root in Bash with Go 1.25.5 and Python 3.10 or later.

```sh
bash scripts/build_windows_portable.sh --skip-web
```

If the required Go executable is unavailable on `PATH`, set `RAAH_GO=/path/to/go`. When `build/web/` is absent, the script keeps the existing UI in `desktop/windows/web/`. It uses the vendored Go dependencies and takes the prebuilt engine from `windows/core/`. If the engine is missing, first run `python3 scripts/fetch_windows_core.py`. To include Dart changes, install Flutter and run the same build script without `--skip-web` to rebuild the web UI.

You can also build directly on Windows in PowerShell with Go and Python.

```powershell
New-Item -ItemType Directory -Force dist/windows-portable | Out-Null
python desktop/windows/make_resources.py --manifest desktop/windows/app.manifest --icon windows/runner/resources/app_icon.ico --output desktop/windows/app_windows_amd64.syso
$env:GOOS='windows'
$env:GOARCH='amd64'
$env:CGO_ENABLED='0'
Push-Location desktop/windows
go build -buildvcs=false -trimpath -ldflags '-H windowsgui -s -w' -o ../../dist/windows-portable/raah.exe .
Pop-Location
Push-Location native/windows-runtime
go build -buildvcs=false -trimpath -ldflags '-H windowsgui -s -w' -o ../../dist/windows-portable/raah-runtime.exe .
Pop-Location
Copy-Item windows/core -Destination dist/windows-portable/ -Recurse -Force
Copy-Item desktop/windows/network-unlock.cmd -Destination dist/windows-portable/
```

When moving or distributing the package, include the licenses and guides as specified in the packaging script. Install WebView2 Evergreen Runtime on the device that will run the app. The EXE bundles the UI and WebView2Loader, and the browser runtime is a separate installation. The `raah.exe --network-unlock` command works without WebView2 Evergreen Runtime.

## Rebuild for Android

Use the bundled AAR and the Android and Flutter toolchain described in the README.

```sh
flutter pub get
flutter build apk --release --target-platform android-arm64,android-x64
```

To rebuild the AAR from the exact source included in the archive, run the following command.

```sh
RAAH_ANDROID_TARGET=android/arm64,android/amd64 bash scripts/build_android_core.sh
```

The script first verifies the hash of the bundled source, embeds the pinned version in the binary, and falls back to a pinned Git checkout only when the source archive is missing. Both `gomobile` and `gobind` are pinned to `v0.1.13`. If you omit the target, the script builds for all upstream architectures. The build environment used for the 0.2 archive blocked downloads of 32-bit dependencies, so those binaries are absent from the archive.

The engine's Go modules, SDKs, and Flutter dependencies may require internet access on the first build. The vendored dependencies cover the host and helper. Install the Android SDK and NDK and the JDK separately.

## Licensing and distribution

Raah and sing-box are licensed under GPL-3.0-or-later. The WFP bindings are adapted from sing-tun under the same license. The host also includes MIT-, ISC-, and BSD-licensed components, and the fonts use OFL and Apache licenses. The archive includes the upstream engine source, the code changes, the build tools, and both vendored Go dependency trees. For public distribution, complete the inventory of Cronet and Chromium components and the engine's Go modules according to the requirements of that distribution.

Keep the licenses, upstream notices, and font license texts with the package. The APK is signed with a development key, and the Windows executables lack Authenticode signatures. See [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).

## Engine patch for Android and Windows

Both engines use the verified upstream 1.14.4 source archive plus
`patches/sing-box-1.14.4-clash-delay-context.patch`. The patch preserves the
core certificate store and time source when the Clash API measures HTTPS delay.
Its regression test trusts a private CA only in the core context and also
checks that an untrusted certificate is rejected. `scripts/build_android_core.sh`
applies and tests this patch in an isolated source directory before compilation.
The archived upstream source itself is unchanged. Include both the patch and
build scripts when distributing corresponding source. The Reality client also
preserves hybrid TLS 1.3 key shares for current Xray servers. On Windows, run
`scripts/fetch_windows_core.py` to prepare verified Cronet, then build the patched
core with `RAAH_WINDOWS_CORE_OUTPUT="$PWD/windows/core" bash scripts/build_windows_core.sh`.
