#!/usr/bin/env python3
"""Test the production Rust callback bridge regression suite."""
import argparse
import datetime
import json
import os
import shutil
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VALIDATION = ROOT / "validation"


def cargo_bin() -> str:
    return shutil.which("cargo") or str(Path.home() / ".cargo/bin/cargo")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--no-leak-check", action="store_true", help="retained for CLI compatibility")
    _ = parser.parse_args()
    VALIDATION.mkdir(exist_ok=True)

    env = os.environ.copy()
    env["CARGO_TARGET_DIR"] = str(ROOT / "build/rust-target")
    env["PATH"] = f"{Path(cargo_bin()).parent}{os.pathsep}{env.get('PATH', '')}"

    runs = []
    for mode, extra in [("debug-checked", []), ("release", ["--release"])]:
        cmd = [
            cargo_bin(),
            "test",
            "--manifest-path",
            str(ROOT / "rust/Cargo.toml"),
            "-p",
            "mangashelf-native",
            "--test",
            "bridge_regression",
            *extra,
            "--",
            "--test-threads=1",
        ]
        completed = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True, text=True, timeout=120)
        passed = completed.returncode == 0
        runs.append(
            {
                "mode": mode,
                "command": cmd,
                "exit_code": completed.returncode,
                "stdout": completed.stdout,
                "stderr": completed.stderr,
                "passed": passed,
            }
        )
        print(f"{mode}: {'PASS' if passed else 'FAIL'}")
        if completed.stdout:
            print(completed.stdout.strip())
        if not passed and completed.stderr:
            print(completed.stderr.strip())

    report = {
        "recorded_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "scope": "production Rust bridge.rs regression tests; no Swift/JNI/iOS build",
        "runs": runs,
        "passed": all(r["passed"] for r in runs),
    }
    destination = VALIDATION / "bridge-test-results.json"
    destination.write_text(json.dumps(report, indent=2) + "\n")
    print(f"Report: {destination}")
    return 0 if report["passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
