#!/usr/bin/env python3
"""Stage the exact upstream Windows x64 core, after checking its SHA-256.

Only Python's standard library is needed. Run this before flutter build windows.
The checksum below is pinned from the official release asset's GitHub digest and
was independently checked against the downloaded archive on 2026-11-15.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import urllib.request
import zipfile

VERSION = "1.14.4"
SOURCE_COMMIT = "c005f35300ce76427dc285481ec5695f5b179cd2"
ARCHIVE = f"sing-box-{VERSION}-windows-amd64.zip"
SHA256 = "99185d75d314a07dbba4a130c8ad986cbeb629a07927975636b341ca61f991df"
URL = f"https://github.com/SagerNet/sing-box/releases/download/v{VERSION}/{ARCHIVE}"
FILES = ("sing-box.exe", "libcronet.dll", "LICENSE")
ROOT = Path(__file__).resolve().parents[1]
MAX_DOWNLOAD = 128 * 1024 * 1024
MAX_EXTRACTED = 256 * 1024 * 1024


def checksum(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def download(destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(URL, headers={"User-Agent": "Raah-build/1"})
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as target:
        temporary = Path(target.name)
        try:
            with urllib.request.urlopen(request, timeout=120) as source:
                size = 0
                while chunk := source.read(1024 * 1024):
                    size += len(chunk)
                    if size > MAX_DOWNLOAD:
                        raise ValueError("Release archive exceeded the download size limit")
                    target.write(chunk)
            target.close()
            if checksum(temporary) != SHA256:
                raise ValueError("SHA-256 mismatch; the untrusted download was not installed")
            os.replace(temporary, destination)
        finally:
            temporary.unlink(missing_ok=True)


def stage(archive: Path, destination: Path) -> None:
    if checksum(archive) != SHA256:
        raise ValueError(f"SHA-256 mismatch for {archive}; expected {SHA256}")
    prefix = f"sing-box-{VERSION}-windows-amd64/"
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
        staging = Path(temporary)
        with zipfile.ZipFile(archive) as bundle:
            # Never extract arbitrary archive paths or follow symlinks.
            for name in FILES:
                member = bundle.getinfo(prefix + name)
                if member.is_dir() or member.file_size > MAX_EXTRACTED:
                    raise ValueError(f"Unexpected release archive entry: {name}")
                target = staging / name
                with bundle.open(member) as source, target.open("wb") as output:
                    shutil.copyfileobj(source, output)
                if target.stat().st_size != member.file_size:
                    raise ValueError(f"Incomplete release archive entry: {name}")
        manifest = {
            "engine": "sing-box",
            "version": VERSION,
            "platform": "windows-amd64",
            "archive_url": URL,
            "archive_sha256": SHA256,
            "source_commit": SOURCE_COMMIT,
            "source_url": f"https://github.com/SagerNet/sing-box/tree/{SOURCE_COMMIT}",
            "wintun": "0.14.1 embedded by sing-tun; no external wintun.dll required",
            "files": {name: checksum(staging / name) for name in FILES},
        }
        (staging / "engine-manifest.json").write_text(
            json.dumps(manifest, indent=2) + "\n", encoding="utf-8"
        )
        destination.mkdir(parents=True, exist_ok=True)
        for file in staging.iterdir():
            os.replace(file, destination / file.name)
    print(f"Verified sing-box {VERSION} (Windows x64) in {destination}")
    print("Keep libcronet.dll beside sing-box.exe; Wintun 0.14.1 is embedded.")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="Use an already downloaded, checksum-verified ZIP")
    parser.add_argument("--output", type=Path, default=ROOT / "windows" / "core")
    args = parser.parse_args()
    archive = args.archive or ROOT / ".build" / "cache" / ARCHIVE
    if args.archive is None:
        if not archive.exists() or checksum(archive) != SHA256:
            download(archive)
    stage(archive, args.output)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, KeyError, zipfile.BadZipFile) as error:
        print(f"Core preparation failed: {error}", file=sys.stderr)
        raise SystemExit(1) from error
