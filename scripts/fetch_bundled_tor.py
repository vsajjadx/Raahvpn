#!/usr/bin/env python3
"""Stage the pinned Tor binaries and license texts used by Raah builds."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import stat
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".build" / "cache"
TOR_VERSION = "0.4.9.17"
WINDOWS_BUNDLE = "16.0.3"
ANDROID_NAME = f"tor-android-{TOR_VERSION}.aar"
ANDROID_URL = f"https://repo.maven.apache.org/maven2/info/guardianproject/tor-android/{TOR_VERSION}/{ANDROID_NAME}"
ANDROID_SHA256 = "9ffd3a8dab490733e1b29c7966922a9078989cd4ee386201a57d6c39d1403ddc"
WINDOWS_NAME = f"tor-expert-bundle-windows-x86_64-{WINDOWS_BUNDLE}.tar.gz"
WINDOWS_URL = f"https://archive.torproject.org/tor-package-archive/torbrowser/{WINDOWS_BUNDLE}/{WINDOWS_NAME}"
WINDOWS_SHA256 = "b70cabe2b93b5b1fd144466e42afaabe7a1a470228912657b3b5776e9cb7a9f1"
GUARDIAN_COMMIT = "3d0ef3f627011a86563afc152b25d72ba560bacc"
ANDROID_LICENSES = {
    "guardian-project": ("guardianproject/tor-android", GUARDIAN_COMMIT, "LICENSE",
                         "ead918e4ca90496c08cae119d90ddd832753139c89d61d0718e8b48bc97d7802"),
    "tor": ("bitmold/tor", "d9c0d454456128d146d9da00164be1cf6c1eef89", "LICENSE",
            "5dc29ea302cc75db6db4a7c88d7b5d4638b4e0f5f1d2e6d21ce71f707470b766"),
    "libevent": ("libevent/libevent", "79ddfb460847999b807cba76d04e73891f29c6ee", "LICENSE",
                 "ff02effc9b331edcdac387d198691bfa3e575e7d244ad10cb826aa51ef085670"),
    "openssl": ("openssl/openssl", "45e844fa2a14ec92d146bd8f5778ac130b6625fb", "LICENSE.txt",
                "7d5450cb2d142651b8afa315b5f238efc805dad827d91ba367d8516bc9d49e7a"),
    "zlib": ("madler/zlib", "99623ef7097352da7993ba614161fd6a311e046e", "LICENSE",
             "e32ff4e00d9d94930537635291da39e7e612703334bf6fde8c7f1686fe8a45a2"),
    "zstd": ("facebook/zstd", "f8745da6ff1ad1e7bab384bd1f9d742439278e99", "LICENSE",
             "7055266497633c9025b777c78eb7235af13922117480ed5c674677adc381c9d8"),
}
ANDROID_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")
MAX_ARCHIVE = 32 * 1024 * 1024


def checksum(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def verified_file(path: Path, url: str, pin: str, *, allow_download: bool = True) -> Path:
    if path.is_file() and checksum(path) == pin:
        return path
    if not allow_download:
        raise ValueError(f"SHA-256 mismatch for {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    request = urllib.request.Request(url, headers={"User-Agent": "Raah-build/1"})
    with tempfile.TemporaryDirectory(dir=path.parent) as directory:
        temporary = Path(directory) / path.name
        with urllib.request.urlopen(request, timeout=90) as source, temporary.open("wb") as target:
            size = 0
            while chunk := source.read(1024 * 1024):
                size += len(chunk)
                if size > MAX_ARCHIVE:
                    raise ValueError(f"Download exceeded size limit for {path.name}")
                target.write(chunk)
        if checksum(temporary) != pin:
            raise ValueError(f"SHA-256 mismatch for {path.name}")
        os.replace(temporary, path)
    return path


def copy_member(source, target: Path, length: int) -> None:
    if length <= 0 or length > MAX_ARCHIVE:
        raise ValueError(f"Unexpected Tor archive member size for {target.name}")
    target.parent.mkdir(parents=True, exist_ok=True)
    with source, target.open("wb") as output:
        shutil.copyfileobj(source, output)
    if target.stat().st_size != length:
        raise ValueError(f"Incomplete Tor archive member {target.name}")


def copy_tar_file(archive: tarfile.TarFile, name: str, target: Path) -> None:
    member = archive.getmember(name)
    if not member.isreg():
        raise ValueError(f"Unexpected Tor archive member type for {name}")
    copy_member(archive.extractfile(member), target, member.size)


def stage(platform: str, destination: Path, local_archive: Path | None) -> None:
    archive_name, url, pin = (ANDROID_NAME, ANDROID_URL, ANDROID_SHA256) if platform == "android" else (
        WINDOWS_NAME, WINDOWS_URL, WINDOWS_SHA256,
    )
    archive = verified_file(local_archive or CACHE / archive_name, url, pin, allow_download=local_archive is None)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as directory:
        staging = Path(directory)
        license_dir = staging / ("assets/licenses/tor" if platform == "android" else "licenses")
        manifest = {
            "engine": "Tor",
            "version": TOR_VERSION,
            "platform": platform,
            "tor_source_url": f"https://archive.torproject.org/tor-package-archive/tor-{TOR_VERSION}.tar.gz",
            "archive_url": url,
            "archive_sha256": pin,
        }
        if platform == "windows":
            with tarfile.open(archive, "r:gz") as release:
                for name in ("tor.txt", "libevent.txt", "openssl.txt", "zlib.txt"):
                    copy_tar_file(release, f"docs/{name}", license_dir / name)
                copy_tar_file(release, "tor/tor.exe", staging / "tor.exe")
            manifest["release_signing_key"] = "EF6E286DDA85EA2A4BA7DE684E2C6E8793298290"
        else:
            with zipfile.ZipFile(archive) as release:
                for abi in ANDROID_ABIS:
                    name = f"jni/{abi}/libtor.so"
                    member = release.getinfo(name)
                    if member.is_dir() or stat.S_ISLNK(member.external_attr >> 16):
                        raise ValueError(f"Unexpected Tor archive member type for {name}")
                    copy_member(release.open(member), staging / name, member.file_size)
            license_dir.mkdir(parents=True, exist_ok=True)
            sources = {}
            for name, (repo, commit, filename, license_pin) in ANDROID_LICENSES.items():
                license_url = f"https://raw.githubusercontent.com/{repo}/{commit}/{filename}"
                license_file = verified_file(CACHE / f"tor-android-{name}-{commit}-LICENSE", license_url, license_pin)
                shutil.copyfile(license_file, license_dir / f"{name}.txt")
                sources[name] = f"https://github.com/{repo}/tree/{commit}"
            manifest["component_sources"] = sources
            manifest["release_signing_key"] = "BBE20FD6DA48A3DD4CC7DF41A801183E69B37AA9"
        manifest["files"] = {
            item.relative_to(staging).as_posix(): checksum(item)
            for item in sorted(staging.rglob("*")) if item.is_file()
        }
        manifest_dir = staging / "assets" if platform == "android" else staging
        (manifest_dir / "tor-runtime-manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        for item in sorted(staging.rglob("*")):
            if item.is_file():
                target = destination / item.relative_to(staging)
                target.parent.mkdir(parents=True, exist_ok=True)
                os.replace(item, target)
    print(f"Verified and staged Tor {TOR_VERSION} for {platform} in {destination}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=("android", "windows"))
    parser.add_argument("--archive", type=Path, help="Use an already downloaded, checksum-verified package")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    default = ROOT / ("android/app/libs/bundled-tor" if args.platform == "android" else "windows/core/tor")
    stage(args.platform, args.output or default, args.archive)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError, KeyError, tarfile.TarError, zipfile.BadZipFile) as error:
        print(f"Bundled Tor preparation failed: {error}", file=sys.stderr)
        raise SystemExit(1) from error
