#!/usr/bin/env bash
# Cross-build the pinned patched Windows core with the complete upstream tags.
# Select the staging directory with RAAH_WINDOWS_CORE_OUTPUT.
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
core_commit='c005f35300ce76427dc285481ec5695f5b179cd2'
source_sha256='42a0b10a9bf456a98a0ee44ca998398d201ad15e73b1726d131e34380bf102ef'
cronet_sha256='3217c6260fbca5f16072e0b79735742f40109a63bb0ff88fd6b96dd6b54a2928'
source_archive="$project_dir/third_party/sing-box-v1.14.4.tar.gz"
patch_file="$project_dir/patches/sing-box-1.14.4-clash-delay-context.patch"
tor_patch="$project_dir/patches/sing-box-1.14.4-bundled-tor.patch"
output_dir="${RAAH_WINDOWS_CORE_OUTPUT:-$project_dir/.build/windows-core}"
cronet_file="${RAAH_WINDOWS_CRONET:-$project_dir/windows/core/libcronet.dll}"
python_bin="${RAAH_PYTHON:-python3}"
for executable in git go "$python_bin" tar; do
  command -v "$executable" >/dev/null || { echo "Missing prerequisite: $executable" >&2; exit 1; }
done
checksum() { "$python_bin" -c 'import hashlib,sys; print(hashlib.file_digest(open(sys.argv[1],"rb"),"sha256").hexdigest())' "$1"; }
[[ -f "$cronet_file" && "$(checksum "$cronet_file")" == "$cronet_sha256" ]] || {
  echo 'Missing or mismatched pinned libcronet.dll; run scripts/fetch_windows_core.py.' >&2; exit 1;
}
mkdir -p "$project_dir/.build" "$output_dir"
source_stage="$(mktemp -d "$project_dir/.build/windows-core-source.XXXXXX")"
trap 'rm -rf -- "$source_stage"' EXIT
if [[ -n "${RAAH_CORE_SOURCE:-}" ]]; then
  [[ "$(git -C "$RAAH_CORE_SOURCE" rev-parse HEAD)" == "$core_commit" ]] || { echo 'Unexpected upstream commit' >&2; exit 1; }
  # Archive the pinned commit, ignoring all local modifications and untracked files.
  git -C "$RAAH_CORE_SOURCE" archive "$core_commit" | tar -xf - -C "$source_stage"
  core_dir="$source_stage"
else
  [[ -f "$source_archive" && "$(checksum "$source_archive")" == "$source_sha256" ]] || { echo 'Missing or mismatched bundled source archive' >&2; exit 1; }
  tar -xzf "$source_archive" -C "$source_stage"
  core_dir="$source_stage/sing-box-v1.14.4"
fi
# Treat the extracted tree as its own root even inside a Git checkout.
# Otherwise git apply can silently skip patches outside its current subdirectory.
git -C "$core_dir" init --quiet

# Snapshot the app patches so concurrent edits cannot change build provenance.
cp "$patch_file" "$source_stage/applied.patch"
cp "$tor_patch" "$source_stage/bundled-tor.patch"
for patch in "$source_stage/applied.patch" "$source_stage/bundled-tor.patch"; do
  git -C "$core_dir" apply --check "$patch"
  git -C "$core_dir" apply "$patch"
done
bash "$project_dir/scripts/stage_bundled_protocols.sh" "$core_dir" "$output_dir/licenses"
# Reuse the verified Windows Filtering Platform ABI bindings from the helper.
mkdir -p "$core_dir/protocol/tor/internal/wfp"
cp "$project_dir"/native/windows-runtime/internal/wfp/*.go "$core_dir/protocol/tor/internal/wfp/"
cd "$core_dir"
go test -tags with_clash_api -ldflags=-checklinkname=0 ./experimental/clashapi ./protocol/tor ./protocol/vless -run 'TestRaah' -count=1
core_tags="$(cat release/DEFAULT_BUILD_TAGS_WINDOWS)"
core_ldflags="-X github.com/sagernet/sing-box/constant.Version=1.14.4 $(cat release/LDFLAGS) -s -w -buildid="
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -buildvcs=false -trimpath \
  -tags "$core_tags" -ldflags "$core_ldflags" -o "$source_stage/sing-box.exe" ./cmd/sing-box
"$python_bin" "$project_dir/scripts/fetch_bundled_tor.py" windows --output "$source_stage/tor"
cp "$source_stage/sing-box.exe" "$output_dir/sing-box.exe"
if [[ ! "$cronet_file" -ef "$output_dir/libcronet.dll" ]]; then
  cp "$cronet_file" "$output_dir/libcronet.dll"
fi
cp LICENSE "$output_dir/LICENSE"
mkdir -p "$output_dir/tor"
cp -R "$source_stage/tor/." "$output_dir/tor/"
"$python_bin" - "$output_dir" "$source_stage/applied.patch" "$core_commit" "$core_tags" "$core_ldflags" "$source_sha256" "$source_stage/bundled-tor.patch" "$core_dir/protocol/tor/internal/wfp" "$project_dir" <<'PY'
import hashlib, json, pathlib, subprocess, sys
output, patch = map(pathlib.Path, sys.argv[1:3])
sha = lambda p: hashlib.file_digest(p.open('rb'), 'sha256').hexdigest()
manifest = {
    'engine': 'sing-box', 'version': '1.14.4', 'platform': 'windows-amd64',
    'source_commit': sys.argv[3], 'source_archive_sha256': sys.argv[6],
    'app_patch': 'sing-box-1.14.4-clash-delay-context.patch', 'app_patch_sha256': sha(patch),
    'tor_patch': 'sing-box-1.14.4-bundled-tor.patch', 'tor_patch_sha256': sha(pathlib.Path(sys.argv[7])),
    'tor_wfp_source_sha256': {file.name: sha(file) for file in sorted(pathlib.Path(sys.argv[8]).glob('*.go'))},
    'bundled_protocol_patches': {
        name: sha(pathlib.Path(sys.argv[9]) / 'patches' / f'sing-box-1.14.4-{name}.patch')
        for name in ['netstack', 'sstp', 'softether', 'masque', 'ikev2', 'vless-xray', 'vless-diagnostics', 'vless-http-header', 'exit-ip', 'l2tp']
    },
    'ikev2_dependencies_sha256': sha(pathlib.Path(sys.argv[9]) / 'third_party' / 'ikev2-dependencies.tar.gz'),
    'build_tags': sys.argv[4], 'build_ldflags': sys.argv[5],
    'go_version': subprocess.check_output(['go', 'version'], text=True).strip(),
    'cgo_enabled': False, 'cronet_source_commit': '0d28acc44093df24b2526dea3d6ffefd6b0a54f0',
    'wintun': '0.14.1 embedded by sing-tun; no external wintun.dll required',
    'files': {name: sha(output / name) for name in ['sing-box.exe', 'libcronet.dll', 'LICENSE', 'tor/tor.exe', 'tor/tor-runtime-manifest.json']},
}
(output / 'engine-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
PY
printf 'Staged patched Windows core and bundled Tor at %s.\n' "$output_dir"
