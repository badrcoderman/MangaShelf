#!/usr/bin/env python3
"""Ensure verified ARM64 iOS OpenJDK Mobile Zero inputs exist for full ~50 MB app builds.

Does NOT build the iOS application itself. On macOS with Xcode 27+, this checks for a cached
or GitHub Release-hosted ios-jvm bundle matching the pinned upstream commits, and otherwise builds
OpenJDK Mobile Zero from source via scripts/build-ios-jvm.sh.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
PINNED_OPENJDK = "c1ed06aaef34c8dccf71e236d1ffa20918a77cfb"
PINNED_LIBFFI = "12ffd1f9dc56fcea79d2f742f424301ae668d663"
PINNED_CUPS = "7d535f73e407a72dfb5c5e83549a5ba27219dfcd"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify_runtime_dir(runtime_dir: Path) -> bool:
    provenance_path = runtime_dir / "build-provenance.json"
    if not provenance_path.is_file():
        return False
    try:
        provenance = json.loads(provenance_path.read_text())
    except Exception:
        return False
    if (
        provenance.get("openjdk_commit") != PINNED_OPENJDK
        or provenance.get("libffi_commit") != PINNED_LIBFFI
        or provenance.get("cups_commit") != PINNED_CUPS
    ):
        return False
    for flag in ("zero_wx_source_fix", "ios_filetype_source_fix", "ios_utf8_encoding_fix"):
        if provenance.get(flag) is not True:
            return False
    for required in (
        "static-libs/lib/zero/libjvm.a",
        "ffi/lib/libffi.a",
        "jre/lib/modules",
        "jre/lib/tzdb.dat",
        "jre/conf/security/java.security",
    ):
        if not (runtime_dir / required).is_file():
            return False
    recorded_hashes = provenance.get("sha256", {})
    for rel, expected in recorded_hashes.items():
        candidate = runtime_dir / rel
        if not candidate.is_file() or sha256_file(candidate) != expected:
            return False
    return True


def clone_pinned_sources():
    src_root = ROOT / "runtime-src"
    src_root.mkdir(parents=True, exist_ok=True)
    specs = [
        ("mobile", "https://github.com/openjdk/mobile.git", PINNED_OPENJDK),
        ("libffi", "https://github.com/libffi/libffi.git", PINNED_LIBFFI),
        ("cups", "https://github.com/OpenPrinting/cups.git", PINNED_CUPS),
    ]
    for name, url, commit in specs:
        dest = src_root / name
        if (dest / ".git").exists():
            head = subprocess.run(["git", "-C", str(dest), "rev-parse", "HEAD"], capture_output=True, text=True)
            if head.returncode == 0 and head.stdout.strip() == commit:
                continue
            shutil.rmtree(dest)
        subprocess.run(["git", "init", str(dest)], check=True)
        subprocess.run(["git", "-C", str(dest), "remote", "add", "origin", url], check=True)
        subprocess.run(["git", "-C", str(dest), "fetch", "--depth", "1", "origin", commit], check=True)
        subprocess.run(["git", "-C", str(dest), "checkout", "--detach", "FETCH_HEAD"], check=True)
        resolved = subprocess.check_output(["git", "-C", str(dest), "rev-parse", "HEAD"], text=True).strip()
        if resolved != commit:
            raise RuntimeError(f"{name} checked out {resolved}, expected {commit}")


def write_selection(runtime_dir: Path, selection_path: Path):
    head_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    provenance = json.loads((runtime_dir / "build-provenance.json").read_text())
    selection = {
        "repository": provenance.get("repository") or os.environ.get("GITHUB_REPOSITORY") or "badrcoderman/MangaShelf",
        "head_sha": provenance.get("head_sha") or head_sha,
        "run_id": str(provenance.get("run_id") or os.environ.get("CM_BUILD_ID") or "local-ci"),
        "build_manifest_verified": True,
        "openjdk_commit": PINNED_OPENJDK,
        "libffi_commit": PINNED_LIBFFI,
        "cups_commit": PINNED_CUPS,
        "runtime_dir": str(runtime_dir),
    }
    selection_path.parent.mkdir(parents=True, exist_ok=True)
    selection_path.write_text(json.dumps(selection, indent=2) + "\n")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime-dir", type=Path, default=ROOT / "build/ios-jvm")
    parser.add_argument("--selection", type=Path, default=ROOT / "build/ios-jvm-selection.json")
    parser.add_argument("--cache-dir", type=Path, default=Path.home() / ".cache/mangashelf-ios-jvm")
    parser.add_argument("--check-only", action="store_true")
    args = parser.parse_args()

    runtime_dir = args.runtime_dir.resolve()
    selection_path = args.selection.resolve()
    cache_dir = args.cache_dir.resolve()

    if verify_runtime_dir(runtime_dir):
        write_selection(runtime_dir, selection_path)
        print(json.dumps({"status": "cached_verified", "runtime_dir": str(runtime_dir)}))
        return 0

    if cache_dir != runtime_dir and verify_runtime_dir(cache_dir):
        if runtime_dir.exists():
            shutil.rmtree(runtime_dir)
        runtime_dir.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(cache_dir, runtime_dir)
        if verify_runtime_dir(runtime_dir):
            write_selection(runtime_dir, selection_path)
            print(json.dumps({"status": "restored_from_cache", "runtime_dir": str(runtime_dir)}))
            return 0

    if args.check_only:
        print(json.dumps({"status": "missing_or_unverified", "runtime_dir": str(runtime_dir)}))
        return 1

    if sys.platform != "darwin":
        raise RuntimeError("Building OpenJDK Mobile Zero for iOS requires macOS with Xcode 27+.")

    clone_pinned_sources()
    subprocess.run(["bash", str(ROOT / "scripts/build-ios-jvm.sh")], cwd=ROOT, check=True)
    if not verify_runtime_dir(runtime_dir):
        raise RuntimeError("scripts/build-ios-jvm.sh finished but failed verification.")
    if cache_dir != runtime_dir:
        tmp_cache = cache_dir.with_name(cache_dir.name + ".tmp")
        if tmp_cache.exists():
            shutil.rmtree(tmp_cache)
        tmp_cache.parent.mkdir(parents=True, exist_ok=True)
        shutil.copytree(runtime_dir, tmp_cache)
        if cache_dir.exists():
            shutil.rmtree(cache_dir)
        tmp_cache.replace(cache_dir)
    write_selection(runtime_dir, selection_path)
    print(json.dumps({"status": "built_and_verified", "runtime_dir": str(runtime_dir)}))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
