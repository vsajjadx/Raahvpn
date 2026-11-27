# Build verification

## Raah VPN 0.3.18

**2026-11-27.** The release was built and checked on Linux.

| Check | Result |
| --- | --- |
| Flutter | Static analysis reported zero issues. All 131 tests passed. |
| Android ARM64 | Gradle assembled the release APK for version 0.3.18 and version code 21. The APK signature, archive integrity, ARM64 engine, and bundled Tor library passed inspection. |
| Windows x64 | The portable host and helper cross-compiled. The ZIP, engine manifest, bundled runtimes, and embedded Flutter interface passed inspection. |
| Windows QR import | The Go host tests passed. In Chromium with the authenticated host bridge and a test file picker, profile and subscription QR imports passed along with preview, invalid image, and cancellation checks. |

The release includes SHA-256 checksums. Physical device tunnel behavior is covered by the [device validation guide](DEVICE_VALIDATION.md).

## Raah VPN 0.2

**2026-11-15.** This report records build and test results from Linux. Android and Windows device validation remained outstanding.

| Check | Result |
| --- | --- |
| UI toolchain | Flutter 3.50.0, Dart 3.14.0, and app version 0.2.0+2. |
| Flutter analysis | `flutter analyze` reported zero issues. |
| Flutter tests | **77 tests passed** across the core (60), subscriptions (4), and UI (13). The final run included the optional engine check. |
| Generated configurations | **144 checks passed** with the official 1.14.4 engine across 24 cases, Android and Windows, and all/include/exclude modes. These checks leave device networking untouched. |
| Protocol payloads | **12 local round trips passed across 11 protocol families.** The tests exercised the app's actual importer and an authenticated loopback server, and verified the nonce in the response. Snell 4 and 6 are two cases. [Protocol report](PROTOCOL_ROUNDTRIPS.json) |
| Go host bridge | Seven functional HTTP/IPC tests passed with the race detector. They covered tokens, Origin and Host checks, input limits, TLS, redirects, out-of-order responses, and concurrent disconnection. The suite also includes a supporting fixture. `go vet` passed for the Windows target. |
| Go helper policy | **11 tests passed** for configuration and policy guards and recovery. The Windows x64 cross-build and `go vet` passed. These tests left Windows Filtering Platform (WFP) inactive. |
| Windows binaries | The native PE x64 host and helper were built on Linux. The host icon and manifest requesting Administrator privileges were verified. The binaries lack Authenticode signatures. The alternate Flutter/C++ build was outside the scope of this run. |
| Regular browser | The UI and routing were checked in Chromium at desktop and mobile widths of 1440 and 390. CanvasKit and Roboto were served locally. The report recorded zero JavaScript errors or failed requests. VPN access requires a native host. |
| Host UI bridge | Tests used the host's actual HTML and server to verify the native flag, storage keys, reads and writes, and profile and DNS restoration after reload. They used an **in-memory test backend** that deliberately rejects connection requests. DPAPI and WFP require separate validation. [Host report](HOST_BROWSER_VERIFICATION.json) |
| Android AAR | The full pinned engine was built for **arm64-v8a and x86_64** with all protocol tags retained. |
| APKs | Three optimized, non-debuggable release APKs were built for ARM64, x64, and both architectures together. All use version 0.2.0 and version code 2, with valid APK v2 signatures using the **Android Debug** certificate. |
| Android instrumentation tests | Four tests were compiled and a test APK was built. The tests cover Keystore tamper detection, deletion of the configuration and key, snapshot suppression, and the engine version. Device execution remained outstanding. |

A passing engine `check`, a successful local payload round trip, and an actual tunnel test verify different behavior. TUN, system routes, UDP payloads, Windows APIs, Android VPN consent, and public servers require separate verification. SSH, WireGuard, and OpenVPN were outside the scope of the payload tests. The Keystore test result covers compilation only.

**No Android or Windows device was available for this run. TUN, per-app routing, reboot and lockdown behavior, DPAPI, and WFP still needed device testing.** The Linux environment lacked KVM, and no emulator or image was downloaded. The download for the 32-bit Cronet dependency returned HTTP 503. The two 64-bit builds retained full engine functionality. [Device validation procedure](DEVICE_VALIDATION.md)

## Final APKs

| File | Bytes | SHA-256 |
| --- | ---: | --- |
| `raah-0.2.0-android-arm64-dev.apk` | 36,857,989 | `68ade96482c9a0543b3571a47577c6240a9b3da23dd283d72d0bbbf10f78320c` |
| `raah-0.2.0-android-x64-dev.apk` | 38,965,982 | `5edfd25a94f4545dd63bcb32c88a635bd11f7b726c55226a05b2cb5a0101b94c` |
| `raah-0.2.0-android-64bit-dev.apk` | 74,459,512 | `71e9efca387a8def2f7bd063ede9a6a39fa51cebea1ba8378b77f4e0f186cf32` |

Verification covered `minSdk` 24, `targetSdk` 36, packaged architectures, the presence of `libapp`, `libflutter`, and `libbox`, icon resources, and the final license text inside the APKs. All APKs use the same development certificate. Replace it before public distribution. The final raw Android report and checksums accompany the delivered files.

Windows binary hashes and PE resource checks are recorded alongside this document in `WINDOWS_BUILD_VERIFICATION.json`. The host report covers browser testing with the test backend. Verify Windows execution separately. Check the workflow run in the user's account for CI results.
