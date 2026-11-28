#!/usr/bin/env bash
# Build the exact embedded sing-box API consumed by the Kotlin VPN service.
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
core_version="v1.14.4"
core_commit="c005f35300ce76427dc285481ec5695f5b179cd2"
core_dir="${RAAH_CORE_SOURCE:-$project_dir/.build/sing-box}"
mobile_version="v0.1.13"
source_archive="$project_dir/third_party/sing-box-v1.14.4.tar.gz"
source_sha256="42a0b10a9bf456a98a0ee44ca998398d201ad15e73b1726d131e34380bf102ef"

: "${ANDROID_HOME:?Set ANDROID_HOME to an Android SDK with accepted licenses and NDK 28.0.13004108}"

for executable in git go java python3; do
  command -v "$executable" >/dev/null || { echo "Missing prerequisite: $executable" >&2; exit 1; }
done

java_version="$(java --version 2>&1)"
if ! grep -Eq '(^| )17([. ]|$)' <<< "$java_version"; then
  echo 'The upstream libbox builder requires JDK 17. Set JAVA_HOME and PATH to JDK 17.' >&2
  exit 1
fi

mkdir -p "$(dirname -- "$core_dir")" "$project_dir/.build" "$project_dir/android/app/libs"
if [[ -z "${RAAH_CORE_SOURCE:-}" && -f "$source_archive" ]]; then
  actual_sha256="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$source_archive")"
  [[ "$actual_sha256" == "$source_sha256" ]] || { echo 'Bundled source checksum mismatch' >&2; exit 1; }
  source_stage="$(mktemp -d "$project_dir/.build/sing-box-source.XXXXXX")"
  trap 'rm -rf -- "$source_stage"' EXIT
  tar -xzf "$source_archive" -C "$source_stage"
  core_dir="$source_stage/sing-box-v1.14.4"
elif [[ ! -d "$core_dir/.git" ]]; then
  git clone --depth 1 --branch "$core_version" https://github.com/SagerNet/sing-box.git "$core_dir"
fi

if [[ -d "$core_dir/.git" ]]; then
  actual_commit="$(git -C "$core_dir" rev-parse HEAD)"
  if [[ "$actual_commit" != "$core_commit" ]]; then
    echo "Refusing incompatible core $actual_commit. Expected $core_commit ($core_version)." >&2
    exit 1
  fi
  git -C "$core_dir" diff --quiet HEAD -- || { echo 'Refusing modified engine sources' >&2; exit 1; }
  # Archive the verified commit to isolate app patches and ignore untracked files.
  # The checkout stays pristine, so repeated builds remain reproducible.
  source_stage="$(mktemp -d "$project_dir/.build/sing-box-source.XXXXXX")"
  trap 'rm -rf -- "$source_stage"' EXIT
  git -C "$core_dir" archive HEAD | tar -xf - -C "$source_stage"
  core_dir="$source_stage"
fi

# Treat the extracted tree as its own root even inside a Git checkout.
# Otherwise git apply can silently skip patches outside its current subdirectory.
git -C "$core_dir" init --quiet

# Apply the app patches only after verifying the pristine upstream source.
for patch in sing-box-1.14.4-clash-delay-context.patch sing-box-1.14.4-bundled-tor.patch; do
  git -C "$core_dir" apply --check "$project_dir/patches/$patch"
  git -C "$core_dir" apply "$project_dir/patches/$patch"
done

bash "$project_dir/scripts/stage_bundled_protocols.sh" "$core_dir" "$project_dir/android/app/src/main/assets/licenses"
cd "$core_dir"
go test -tags with_clash_api -ldflags=-checklinkname=0 ./experimental/clashapi ./protocol/tor ./protocol/vless -run 'TestRaah' -count=1
# Reuse only tools whose Go module metadata matches the pinned upstream fork.
mobile_bin="$(go env GOPATH)/bin"
for mobile_tool in gomobile gobind; do
  if [[ ! -x "$mobile_bin/$mobile_tool" ]] || \
      ! go version -m "$mobile_bin/$mobile_tool" | grep -Eq "github.com/sagernet/gomobile[[:space:]]+$mobile_version([[:space:]]|$)"; then
    go install "github.com/sagernet/gomobile/cmd/$mobile_tool@$mobile_version"
  fi
done
export PATH="$mobile_bin:$PATH"
# Same modern API24 build flags as upstream, without its unused API21 legacy variant.
# Version is explicit, so a verified source archive does not need synthetic Git metadata.
export ANDROID_NDK_HOME="${ANDROID_NDK_HOME:-$ANDROID_HOME/ndk/28.0.13004108}"
[[ -f "$ANDROID_NDK_HOME/source.properties" ]] || { echo 'Android NDK is missing' >&2; exit 1; }
core_tags='with_gvisor,with_quic,with_wireguard,with_utls,with_naive_outbound,with_clash_api,with_usbip,with_openvpn,with_openconnect,badlinkname,tfogo_checklinkname0,with_tailscale,ts_omit_logtail,ts_omit_ssh,ts_omit_drive,ts_omit_taildrop,ts_omit_webclient,ts_omit_doctor,ts_omit_capture,ts_omit_kube,ts_omit_aws,ts_omit_synology,ts_omit_bird'
core_ldflags='-X github.com/sagernet/sing-box/constant.Version=1.14.4 -X runtime.godebugDefault=multipathtcp=0,tlssha1=1 -checklinkname=0 -s -w -buildid='
gomobile bind -v -o libbox.aar -target "${RAAH_ANDROID_TARGET:-android}" -androidapi 24 \
  -javapkg=io.nekohasekai -libname=box -trimpath -buildvcs=false \
  -ldflags "$core_ldflags" -tags "$core_tags" ./experimental/libbox

python3 "$project_dir/scripts/fetch_bundled_tor.py" android
cp libbox.aar "$project_dir/android/app/libs/libbox.aar.tmp"
mv -f "$project_dir/android/app/libs/libbox.aar.tmp" "$project_dir/android/app/libs/libbox.aar"
cp LICENSE "$project_dir/android/app/libs/sing-box.LICENSE"
mkdir -p "$project_dir/android/app/src/main/assets/licenses"
cp LICENSE "$project_dir/android/app/src/main/assets/licenses/sing-box.txt"
cp "$project_dir/LICENSE" "$project_dir/android/app/src/main/assets/licenses/GPL-3.0.txt"
cp "$project_dir/THIRD_PARTY_NOTICES.md" "$project_dir/android/app/src/main/assets/licenses/THIRD_PARTY_NOTICES.md"
cp "$project_dir/docs/licenses/ZXING-ANDROID.txt" "$project_dir/android/app/src/main/assets/licenses/"
cp "$project_dir/assets/fonts/OFL.txt" "$project_dir/android/app/src/main/assets/licenses/Vazirmatn-OFL.txt"
cp "$(go env GOROOT)/LICENSE" "$project_dir/android/app/src/main/assets/licenses/Go-runtime-BSD.txt"
printf 'Built sing-box %s (%s) -> android/app/libs/libbox.aar\n' "$core_version" "$core_commit"
