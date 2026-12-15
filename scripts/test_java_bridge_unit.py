#!/usr/bin/env python3
"""Compile and execute production Rust bridge + java_bridge NativeNet/Channel wiring tests."""
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
cargo = shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")
env = os.environ.copy()
env["CARGO_TARGET_DIR"] = str(ROOT / "build/rust-target")
env["PATH"] = f"{Path(cargo).parent}{os.pathsep}{env.get('PATH', '')}"

cmd = [
    cargo,
    "test",
    "--manifest-path",
    str(ROOT / "rust/Cargo.toml"),
    "-p",
    "mangashelf-native",
    "--test",
    "java_bridge_net_unit",
    "--",
    "--test-threads=1",
]
res = subprocess.run(cmd, cwd=ROOT, env=env, check=True, capture_output=True, text=True)
print(res.stdout.strip())
print("PASS: Rust JavaBridge NativeNet & NativeChannel wiring verified")
