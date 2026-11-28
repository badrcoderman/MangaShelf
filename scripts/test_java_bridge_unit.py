#!/usr/bin/env python3
"""Compile and execute production MSJNIBridge + MSJavaBridge NativeNet/Channel wiring tests."""
import os
from pathlib import Path
import shlex
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
CC = shlex.split(os.environ.get("CC", "cc"))
JNI_INC = ROOT / "runtime-native/third_party/openjdk-jni/src/java.base/share/native/include"
JNI_MD = ROOT / "runtime-native/third_party/openjdk-jni/src/java.base/unix/native/include"

with tempfile.TemporaryDirectory(prefix="mangashelf-java-bridge-") as tmp:
    exe = Path(tmp) / "java_bridge_net_unit"
    cmd = CC + [
        "-std=c11", "-Wall", "-Wextra", "-Werror", "-pthread",
        "-I", str(ROOT / "Sources/CSafeArchive/include"),
        "-I", str(ROOT / "runtime-native"),
        "-I", str(JNI_INC),
        "-I", str(JNI_MD),
        str(ROOT / "Sources/CSafeArchive/MSJNIBridge.c"),
        str(ROOT / "runtime-native/MSJavaBridge.c"),
        str(ROOT / "runtime-native/tests/java_bridge_net_unit.c"),
        "-o", str(exe),
    ]
    subprocess.run(cmd, check=True)
    res = subprocess.run([str(exe)], check=True, capture_output=True, text=True)
    print(res.stdout.strip())
