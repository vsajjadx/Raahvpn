#!/usr/bin/env bash
# Run against the release build's isolated, verified sing-box source tree.
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
core_dir="${1:?Pass the staged sing-box source tree}"
python_bin="${RAAH_PYTHON:-python3}"
archive="$project_dir/third_party/ikev2-dependencies.tar.gz"
expected='130ea43d183f2740cea6fe0ffd43a775949863f47c706bf6d0094b42404eda8f'
actual="$("$python_bin" -c 'import hashlib,sys; print(hashlib.file_digest(open(sys.argv[1],"rb"),"sha256").hexdigest())' "$archive")"
[[ "$actual" == "$expected" ]] || { echo 'IKEv2 dependency checksum mismatch.' >&2; exit 1; }
tar -xzf "$archive" -C "$core_dir"
for protocol in netstack sstp softether masque ikev2 vless-xray vless-diagnostics vless-http-header exit-ip l2tp; do
  patch="$project_dir/patches/sing-box-1.14.4-$protocol.patch"
  git -C "$core_dir" apply --check "$patch"
  git -C "$core_dir" apply "$patch"
done
if [[ -n "${2:-}" ]]; then
  licenses="$2"
  mkdir -p "$licenses"
  cp -f "$core_dir/transport/raahsstp/LICENSE-SwiftSSTP" "$licenses/SSTP-SwiftSSTP.txt"
  cp -f "$core_dir/transport/raahsstp/NOTICE-Veepin" "$licenses/SSTP-Veepin.txt"
  cp -f "$core_dir/transport/raahsstp/PROVENANCE.md" "$licenses/SSTP-source.md"
  cp -f "$core_dir/protocol/softether/internal/LICENSE" "$licenses/SoftEther-Secon.txt"
  cp -f "$core_dir/protocol/softether/internal/NOTICE" "$licenses/SoftEther-source.txt"
  cp -f "$core_dir/third_party/ikev2/go-ipsec/LICENSE" "$licenses/IKEv2-go-ipsec.txt"
  cp -f "$core_dir/third_party/ikev2/go-tun2net/LICENSE" "$licenses/IKEv2-go-tun2net.txt"
  cp -f "$core_dir/third_party/ikev2/LICENSE-radius.txt" "$licenses/IKEv2-radius.txt"
  cp -f "$core_dir/third_party/ikev2/PROVENANCE.md" "$licenses/IKEv2-source.md"
  cp -f "$core_dir/protocol/l2tp/internal/LICENSE" "$licenses/L2TP-Veepin.txt"
  cp -f "$core_dir/protocol/l2tp/internal/PROVENANCE.md" "$licenses/L2TP-source.md"
fi
