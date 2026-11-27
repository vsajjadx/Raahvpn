#!/usr/bin/env bash
# Cross-build the Go/WebView2 Windows application and its native VPN helper.
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
go_bin="${RAAH_GO:-go}"
flutter_bin="${RAAH_FLUTTER:-flutter}"
skip_web=false
host_only=false
for argument in "$@"; do
  case "$argument" in
    --skip-web) skip_web=true ;;
    --host-only) host_only=true ;;
    *) echo "Unknown option: $argument" >&2; exit 1 ;;
  esac
done
cd "$project_dir"
if [[ "$skip_web" != true ]]; then
  "$flutter_bin" build web --release
fi
mkdir -p desktop/windows/web dist/windows-portable
if [[ -f build/web/main.dart.js ]]; then
  # The folder contains generated embedded UI assets only.
  find desktop/windows/web -mindepth 1 -maxdepth 1 ! -name .keep -exec rm -rf -- {} +
  cp -R build/web/. desktop/windows/web/
elif [[ "$skip_web" == true && -f desktop/windows/web/main.dart.js ]]; then
  echo 'Reusing the compiled Flutter interface bundled in desktop/windows/web/.'
else
  echo 'Flutter web output is missing. Run flutter build web --release.' >&2
  exit 1
fi

(
  cd desktop/windows
  python3 make_resources.py --manifest app.manifest \
    --icon ../../windows/runner/resources/app_icon.ico --output app_windows_amd64.syso
  GOOS=windows GOARCH=amd64 CGO_ENABLED=0 "$go_bin" build -buildvcs=false -trimpath -ldflags '-H windowsgui -s -w' -o ../../dist/windows-portable/raah.exe .
)
if [[ "$host_only" == true ]]; then
  echo 'Built Windows host: dist/windows-portable/raah.exe (helper not packaged in host-only mode).'
  exit 0
fi
if [[ ! -f native/windows-runtime/go.mod ]]; then
  echo 'The native Windows helper source is missing.' >&2
  exit 1
fi
(
  cd native/windows-runtime
  GOOS=windows GOARCH=amd64 CGO_ENABLED=0 "$go_bin" build -buildvcs=false -trimpath -ldflags '-H windowsgui -s -w' -o ../../dist/windows-portable/raah-runtime.exe .
)
cp dist/windows-portable/raah-runtime.exe windows/raah-runtime.exe
if [[ ! -f windows/core/sing-box.exe || ! -f windows/core/libcronet.dll || ! -f windows/core/tor/tor.exe ]] ||
   ! grep -q '"tor_patch_sha256"' windows/core/engine-manifest.json; then
  echo 'Stage the patched core and its bundled Tor runtime with scripts/build_windows_core.sh.' >&2
  exit 1
fi
mkdir -p dist/windows-portable/core
cp -Rf windows/core/. dist/windows-portable/core/
cp README.md LICENSE THIRD_PARTY_NOTICES.md dist/windows-portable/
cp -R docs dist/windows-portable/
cp assets/fonts/OFL.txt dist/windows-portable/Vazirmatn-OFL.txt
cp web/fonts/ROBOTO-LICENSE.txt dist/windows-portable/Roboto-LICENSE.txt
mkdir -p dist/windows-portable/licenses
cp desktop/windows/licenses/* dist/windows-portable/licenses/
cp -f native/windows-runtime/internal/wfp/LICENSE dist/windows-portable/licenses/WFP-bindings-GPL.txt
cp desktop/windows/network-unlock.cmd dist/windows-portable/network-unlock.cmd
cat > dist/windows-portable/START-HERE.txt <<'TXT'
Raah VPN for Windows 10/11 x64

Extract this entire directory before running raah.exe. Keep raah-runtime.exe
and the complete core directory beside it. Administrator access is required.

The interface uses Microsoft Edge WebView2 Evergreen Runtime. If it is absent,
the app offers to open Microsoft's official download page after your click.

Import your own working VPN configuration. No server/account is supplied.
Persistent network protection is opt-in. If it remains enabled after a crash,
run network-unlock.cmd and approve Administrator access to remove Raah's rules.

This build was cross-compiled on Linux. Real Windows connectivity and firewall
behavior still require device validation. See docs/BUILD_VERIFICATION.md.
TXT
echo 'Built portable Windows x64 application in dist/windows-portable/.'
