# Raah VPN

Raah is a multi-protocol VPN client for Android 7 and later and Windows 10/11 x64. Use your own server profiles or subscriptions with a compact, English-language interface and a dark theme.

[Download Raah VPN for Android and Windows](https://github.com/vsajjadx/Raahvpn/releases)

## Screenshots

<img src="docs/screenshots/connection-windows.png" alt="Raah connected on Windows" width="340"> <img src="docs/screenshots/connection-android.png" alt="Raah connected on Android" width="340">

<img src="docs/screenshots/servers-windows.png" alt="Server picker with Real Delay measurements" width="340">

The screenshots use demonstration profiles.

## Features

- Route all apps, select apps to send through the VPN, or select apps to bypass it. Raah identifies apps by package name on Android and executable path on Windows.
- Import connection links, WireGuard `.conf` files, OpenVPN `.ovpn` files, and sing-box JSON. Open the QR shortcut on the home screen to scan with the Android camera or select an image on either platform.
- Store HTTPS subscriptions and profiles in encrypted storage. Refresh the selected subscription from the connection screen to update profiles and any usage figures supplied by the provider.
- Measure Real Delay over HTTPS and use **Fastest server** for a one-time selection. Enable **Switch fastest** to use measured backups if the active connection fails.
- Use encrypted DNS, IPv6, custom MTU, and optional LAN bypass. The connection screen displays the connected country flag and a compact offline map with an approximate IP location when available.
- Toggle the VPN from Android Quick Settings or minimize the Windows app to the system tray.

The bundled engine is based on **sing-box 1.14.4**. It includes VLESS/Reality, VMess, Trojan, Shadowsocks, SSH, WireGuard, OpenVPN, Tor, IKEv2/IPsec, L2TP/IPsec, SSTP, SoftEther, and standard MASQUE. Windows also supports PPTP through its system RAS adapter. See the supported import formats and protocol requirements in the [protocol reference](docs/PROTOCOLS.md).

## Install and connect

On Windows, **extract the entire ZIP** and run `raah.exe`. Keep `raah-runtime.exe` and `core/` next to it. The app requests administrator access to create the TUN interface and manage its network rules. Microsoft Edge WebView2 Evergreen Runtime is required. The portable executables are unsigned.

On Android, install the **ARM64** APK and approve Android's VPN prompt on first connect. The preview APK uses a development signing certificate. The build instructions below also cover x86_64.

Import a valid profile or subscription, select a server, and connect. Verify the downloaded files against `SHA256SUMS.txt` on the release page.

## Library backup and import

Open **Settings → Profile storage** to export or import a ZIP containing saved profiles, their configurations, and subscriptions. Import merges the ZIP into the current library. The ZIP contains connection secrets and subscription tokens, so store it privately.

Use **+ → Import files** on the connection screen to open a backup or supported configuration files. You can also drop files onto that screen from Windows Explorer or from an Android file manager that supports cross-app dragging. The library supports up to 5,000 profiles and 1,024 subscriptions within the storage size limit.

## Network protection

On Windows, strict routing protects eligible full-tunnel sessions. A persistent Windows Filtering Platform policy enabled in an earlier Raah release can remain active after exit. If you need to remove that policy, run `network-unlock.cmd` and approve the administrator prompt. The recovery command works without WebView2. See the [device validation guide](docs/DEVICE_VALIDATION.md).

Set Always-on VPN and Block connections without VPN in Android system settings. Raah can restore the encrypted configuration after unlock while VPN permission remains valid and device policy permits it. Disconnecting manually clears recovery for that connection. See the [architecture guide](docs/ARCHITECTURE.md).

## Build Windows x64

The portable build runs on Linux, macOS, or a compatible Bash environment with Flutter **3.50.0** and Dart **3.14.0**, Go **1.25.5**, and Python 3.11 or later.

```sh
flutter pub get
python3 scripts/fetch_windows_core.py
RAAH_WINDOWS_CORE_OUTPUT="$PWD/windows/core" bash scripts/build_windows_core.sh
bash scripts/build_windows_portable.sh
```

The output is in `dist/windows-portable/`, including both executables, the core, Cronet, licenses, and the network recovery command. Keep the folder together when moving it. The Go dependencies are vendored. The host embeds the compiled Flutter interface, and a Python tool generates the Windows icon and manifest resources. The core embeds Wintun 0.14.1. Keep `libcronet.dll` next to `sing-box.exe`.

Use `bash scripts/build_windows_portable.sh --skip-web` when you already have a compiled interface in `build/web/` or `desktop/windows/web/`. Rebuild the Flutter web interface after changing Dart code. The `--host-only` option builds the host for development.

The alternative Flutter/C++ runner requires Windows, Visual Studio 2022 with Desktop development with C++, and the Windows SDK. Build the patched core and place the native helper at `windows/raah-runtime.exe` first. The portable build script can build the helper.

```powershell
flutter config --enable-windows-desktop
flutter pub get
flutter build windows --release
```

## Build Android

Install Flutter **3.50.0**, JDK 17, Go **1.25.5**, Android SDK 36, NDK **28.0.13004108** for libbox, and NDK **28.2.13676358** for JNI. Configure `JAVA_HOME`, `ANDROID_HOME`, and `PATH`.

```sh
sdkmanager "platform-tools" "platforms;android-36" "build-tools;36.0.0" "ndk;28.0.13004108" "ndk;28.2.13676358"
sdkmanager --licenses
flutter pub get
RAAH_ANDROID_TARGET=android/arm64,android/amd64 bash scripts/build_android_core.sh
flutter build apk --release --target-platform android-arm64,android-x64
```

Find the APK at `build/app/outputs/flutter-apk/app-release.apk`. For ARM64 only, pass `RAAH_ANDROID_TARGET=android/arm64` and `--target-platform android-arm64`. The build script verifies the included upstream source archive and falls back to the exact upstream commit `c005f35300ce76427dc285481ec5695f5b179cd2` when needed. It pins gomobile and gobind to `v0.1.13`.

The repository uses development signing by default. Configure your own release key for production Android builds.

## Development and testing

```sh
flutter analyze
flutter test
flutter run -d chrome
(cd desktop/windows && go test -race ./...)
(cd native/windows-runtime && go test ./...)
```

Chrome provides a UI preview. The native Windows host uses an authenticated local bridge to control the VPN and serves CanvasKit and fallback fonts locally.

The release checks cover the Flutter tests, native host, Android APK signature, and both archives. Physical device behavior can be checked with the [device validation guide](docs/DEVICE_VALIDATION.md). See the [build verification report](docs/BUILD_VERIFICATION.md), [source distribution guide](docs/SOURCE_DISTRIBUTION.md), and [CI workflow](.github/workflows/build.yml) for details.

Raah and sing-box are distributed under **GPL-3.0-or-later**. See the [license](LICENSE) and [third-party notices](THIRD_PARTY_NOTICES.md).
