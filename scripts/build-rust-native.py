#!/usr/bin/env python3
"""Build MangaShelf's Rust native static/shared libraries for host, iOS device, or iOS Simulator."""
import argparse
import os
import platform
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUST_MANIFEST = ROOT / "rust" / "Cargo.toml"
CARGO_TARGET = ROOT / "build" / "rust-target"


def cargo_bin() -> str:
    env_bin = shutil.which("cargo")
    if env_bin:
        return env_bin
    home_cargo = Path.home() / ".cargo" / "bin" / "cargo"
    if home_cargo.is_file():
        return str(home_cargo)
    raise RuntimeError("cargo is not installed. Ensure Rust/Cargo is on PATH or in ~/.cargo/bin.")


def rustup_bin() -> str | None:
    env_bin = shutil.which("rustup")
    if env_bin:
        return env_bin
    home_rustup = Path.home() / ".cargo" / "bin" / "rustup"
    if home_rustup.is_file():
        return str(home_rustup)
    return None


def ensure_target(triple: str):
    rustup = rustup_bin()
    if not rustup:
        return
    installed = subprocess.check_output([rustup, "target", "list", "--installed"], text=True).splitlines()
    if triple not in installed:
        subprocess.run([rustup, "target", "add", triple], check=True)


def host_triple() -> str:
    sys_name = platform.system()
    mach = platform.machine()
    if sys_name == "Darwin":
        return "aarch64-apple-darwin" if mach == "arm64" else "x86_64-apple-darwin"
    if sys_name == "Linux":
        return "aarch64-unknown-linux-gnu" if mach == "aarch64" else "x86_64-unknown-linux-gnu"
    raise RuntimeError(f"Unsupported host platform: {sys_name}/{mach}")


def archive_members(archive: Path):
    data = archive.read_bytes()
    if not data.startswith(b"!<arch>\n"):
        raise RuntimeError(f"Not an ar archive: {archive}")
    long_names = b""
    cursor = 8
    while cursor < len(data):
        header = data[cursor:cursor + 60]
        if len(header) != 60 or header[58:] != b"`\n":
            raise RuntimeError(f"Truncated or invalid ar header in {archive}")
        size = int(header[48:58].decode("ascii").strip())
        body = data[cursor + 60:cursor + 60 + size]
        cursor += 60 + size + size % 2
        raw_name = header[:16].decode("ascii").strip()
        if raw_name == "//":
            long_names = body
            continue
        if raw_name in ("/", "/SYM64/"):
            continue
        if raw_name.startswith("#1/"):
            length = int(raw_name[3:])
            name = body[:length].rstrip(b"\0").decode("utf-8", "replace")
            body = body[length:]
        elif raw_name.startswith("/") and raw_name[1:].isdigit():
            offset = int(raw_name[1:])
            name = long_names[offset:].split(b"\n", 1)[0].rstrip(b"/").decode("utf-8", "replace")
        else:
            name = raw_name.rstrip("/")
        yield name, body


def verify_embedded_codec_exports(archive: Path):
    required = {
        "JNI_OnLoad_mslzstd", "JNI_OnUnload_mslzstd", "msl_zstd_shutdown",
        "Java_com_squareup_zstd_JniZstdKt_createJniZstd",
        "Java_com_squareup_zstd_JniZstdKt_jniGetErrorName",
        "Java_com_squareup_zstd_JniZstdKt_createZstdCompressor",
        "Java_com_squareup_zstd_JniZstdKt_createZstdDecompressor",
        "Java_com_squareup_zstd_JniZstdCompressor_setParameter",
        "Java_com_squareup_zstd_JniZstdCompressor_compressStream2",
        "Java_com_squareup_zstd_JniZstdCompressor_close",
        "Java_com_squareup_zstd_JniZstdDecompressor_decompressStream",
        "Java_com_squareup_zstd_JniZstdDecompressor_close",
    }
    # Apple nm cannot read every bundled LLVM bitcode member (e.g. compiler_builtins),
    # so inspect only the Mach-O codec objects embedded from mangashelf-zstd-jni.
    codec_objects = [(name, body) for name, body in archive_members(archive)
                     if "mslzstd_jni" in name]
    if not codec_objects:
        raise RuntimeError(f"Embedded codec objects missing from {archive}")
    nm = shutil.which("nm") or "nm"
    defined = set()
    with tempfile.TemporaryDirectory(prefix="msl-codec-verify-") as tmp:
        for index, (name, body) in enumerate(codec_objects):
            object_path = Path(tmp) / f"codec-{index}.o"
            object_path.write_bytes(body)
            args = [nm, "-gU", str(object_path)] if platform.system() == "Darwin" else [nm, "-g", "--defined-only", str(object_path)]
            output = subprocess.check_output(args, text=True)
            for line in output.splitlines():
                fields = line.split()
                if len(fields) >= 3 and fields[-2] in "TDBRSVW":
                    defined.add(fields[-1].removeprefix("_"))
    missing = sorted(required - defined)
    if missing:
        raise RuntimeError(f"Embedded codec JNI exports missing from {archive}: {', '.join(missing)}")
    if any(name.startswith("Java_mangashelf_host_ZstdNativeTestHooks") for name in defined):
        raise RuntimeError(f"Embedded codec test hooks leaked into {archive}")


def build_native(target_mode: str, app_engine: bool = False, profile: str = "release") -> Path:
    cargo = cargo_bin()
    cargo_dir = str(Path(cargo).parent)
    env = os.environ.copy()
    env["PATH"] = f"{cargo_dir}{os.pathsep}{env.get('PATH', '')}"
    env["CARGO_TARGET_DIR"] = str(CARGO_TARGET)

    if target_mode == "host":
        triple = host_triple()
        rustflags = env.get("RUSTFLAGS", "")
        if triple == "aarch64-apple-darwin":
            rustflags = (rustflags + " -C target-feature=+crc").strip()
    elif target_mode == "ios":
        triple = "aarch64-apple-ios"
        rustflags = (env.get("RUSTFLAGS", "") + " -C target-feature=+crc").strip()
    elif target_mode == "ios-sim":
        triple = "aarch64-apple-ios-sim"
        rustflags = (env.get("RUSTFLAGS", "") + " -C target-feature=+crc").strip()
    else:
        raise ValueError(f"Unsupported target mode: {target_mode}")

    ensure_target(triple)
    if rustflags:
        env["RUSTFLAGS"] = rustflags

    if target_mode in ("ios", "ios-sim"):
        cmd = [cargo, "rustc", "--manifest-path", str(RUST_MANIFEST), "-p", "mangashelf-native", "--target", triple]
        if profile == "release":
            cmd.append("--release")
        if app_engine:
            # The device engine links a single Rust staticlib. Embedding the codec JNI
            # crate here shares one std/hashbrown copy instead of force-loading two
            # Rust staticlibs with duplicate runtime symbols.
            cmd.extend(["--features", "app-engine,embedded-zstd"])
        cmd.extend(["--lib", "--crate-type", "staticlib"])
    else:
        cmd = [cargo, "build", "--manifest-path", str(RUST_MANIFEST), "-p", "mangashelf-native", "--target", triple]
        if profile == "release":
            cmd.append("--release")
        if app_engine:
            cmd.extend(["--features", "app-engine"])

    subprocess.run(cmd, cwd=ROOT, env=env, check=True)

    artifact_dir = CARGO_TARGET / triple / profile
    out_dir = ROOT / "build" / "rust-lib" / target_mode
    out_dir.mkdir(parents=True, exist_ok=True)

    static_src = artifact_dir / "libmangashelf_native.a"
    if not static_src.is_file():
        raise RuntimeError(f"Expected Rust static library not found: {static_src}")
    static_dst = out_dir / "libmangashelf_native.a"
    shutil.copyfile(static_src, static_dst)
    if app_engine and target_mode in ("ios", "ios-sim"):
        verify_embedded_codec_exports(static_dst)

    if target_mode == "host":
        for ext in (".so", ".dylib"):
            dyn_src = artifact_dir / f"libmangashelf_native{ext}"
            if dyn_src.is_file():
                shutil.copyfile(dyn_src, out_dir / f"libmangashelf_native{ext}")

    return out_dir / "libmangashelf_native.a"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=["host", "ios", "ios-sim"], default="host")
    parser.add_argument("--app-engine", action="store_true")
    parser.add_argument("--profile", choices=["release", "debug"], default="release")
    args = parser.parse_args()
    out = build_native(args.target, app_engine=args.app_engine, profile=args.profile)
    print(f"Built Rust native library: {out}")


if __name__ == "__main__":
    main()
