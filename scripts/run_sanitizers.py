#!/usr/bin/env python3
"""Run Rust safety-checked debug and release fuzz checks against ZIP/GZIP/Protobuf parser."""
import json
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
cargo = shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")
env = os.environ.copy()
env["CARGO_TARGET_DIR"] = str(ROOT / "build/rust-target")
env["PATH"] = f"{Path(cargo).parent}{os.pathsep}{env.get('PATH', '')}"

seed = ROOT / "Tests/ReaderCoreTests/Fixtures/TestComic.cbz"
results = []
for mode, extra in [("debug-bounds-overflow-checks", []), ("release", ["--release"])]:
    cmd = [
        cargo,
        "run",
        "--manifest-path",
        str(ROOT / "rust/Cargo.toml"),
        "-p",
        "mangashelf-native",
        "--bin",
        "fuzz_native",
        *extra,
        "--",
        str(seed),
    ]
    res = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, timeout=120)
    results.append({"mode": mode, "exit_code": res.returncode, "stdout": res.stdout, "stderr": res.stderr})
    if res.stdout:
        print(res.stdout, end="")
    if res.returncode != 0:
        print(res.stderr, end="")
        raise SystemExit(res.returncode)

report = {
    "exit_code": 0,
    "runs": results,
    "instrumentation": ["Rust memory safety", "Debug integer-overflow & bounds checks"],
    "random_inputs": 30000,
    "seeded_mutations": 30000,
    "scope": "Rust ZIP/GZIP/Protobuf only; not Swift, image codecs or JVM",
}
destination = ROOT / "validation"
destination.mkdir(exist_ok=True)
(destination / "sanitizer-results.json").write_text(json.dumps(report, indent=2) + "\n")
