#!/usr/bin/env python3
"""Exercise the Rust native/JNI adapter and NativeNet/NativeChannel against a live HotSpot JavaVM."""
import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

DRIVER_C = r"""
#include <assert.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "MSJavaRuntime.h"
#include "MSJavaBridge.h"
#include "MSJNIBridge.h"

static int g_net_calls = 0;
static char g_last_topic[128];
static char g_last_channel_payload[128];

static void test_net_handler(const char *req_json_utf8,
                             const uint8_t *body_bytes,
                             size_t body_len,
                             char **out_response_json_utf8,
                             uint8_t **out_body_bytes,
                             size_t *out_body_len) {
    g_net_calls++;
    assert(req_json_utf8 != NULL);
    assert(strstr(req_json_utf8, "https://example.invalid") != NULL);
    assert(body_len == 4 && body_bytes[0] == 1 && body_bytes[3] == 4);
    const char *meta = "{\"code\":200,\"message\":\"OK\"}";
    *out_response_json_utf8 = malloc(strlen(meta) + 1);
    strcpy(*out_response_json_utf8, meta);
    const char *payload = "pong-\xD8\xA7\xD9\x84\xD8\xB9\xD8\xB1\xD8\xA8\xD9\x8A\xD8\xA9";
    *out_body_len = strlen(payload);
    *out_body_bytes = malloc(*out_body_len);
    memcpy(*out_body_bytes, payload, *out_body_len);
}

static void test_net_free(uint8_t *buf, size_t len) {
    (void)len;
    free(buf);
}

static void test_channel_handler(const char *topic_utf8, const char *payload_utf8) {
    snprintf(g_last_topic, sizeof(g_last_topic), "%s", topic_utf8 ? topic_utf8 : "");
    snprintf(g_last_channel_payload, sizeof(g_last_channel_payload), "%s", payload_utf8 ? payload_utf8 : "");
}

typedef struct { const char *action; const char *payload; int rc; char *out; size_t len; } worker_arg;
static void *worker_fn(void *raw) {
    worker_arg *arg = (worker_arg *)raw;
    arg->rc = ms_bridge_dispatch_owned(arg->action, arg->payload, &arg->out, &arg->len);
    return NULL;
}

int main(int argc, char **argv) {
    assert(argc == 4);
    const char *classes = argv[1];
    const char *java_home = argv[2];
    const char *app_tmp = argv[3];

    ms_bridge_register_net(test_net_handler, test_net_free);
    ms_bridge_register_channel(test_channel_handler);

    assert(ms_bridge_is_vm_available() == 0);
    assert(ms_java_bridge_install("mangashelf/bridgefixture/BridgeFixture", "dispatch") == MS_BRIDGE_NOT_STARTED);

    assert(ms_java_start_config(JNI_CreateJavaVM, classes, java_home, app_tmp, "") == MS_JAVA_OK);
    assert(ms_java_start_config(JNI_CreateJavaVM, classes, java_home, app_tmp, "") == MS_JAVA_ALREADY_STARTED);

    assert(ms_java_bridge_install("mangashelf/bridgefixture/BrokenClass", "dispatch") == MS_BRIDGE_CLASS_NOT_FOUND);
    /* First lookup runs <clinit> -> ExceptionInInitializerError; second lookup sees failed init -> NoClassDefFoundError */
    assert(ms_java_bridge_install("mangashelf/bridgefixture/BridgeFixture$BrokenInitializer", "dispatch") == MS_BRIDGE_JAVA_EXCEPTION);
    assert(ms_java_bridge_install("mangashelf/bridgefixture/BridgeFixture$BrokenInitializer", "dispatch") == MS_BRIDGE_CLASS_NOT_FOUND);
    assert(ms_java_bridge_install("mangashelf/bridgefixture/BridgeFixture", "missing") == MS_BRIDGE_METHOD_NOT_FOUND);
    assert(ms_java_bridge_install("mangashelf/bridgefixture/BridgeFixture", "dispatch") == MS_BRIDGE_OK);
    assert(ms_bridge_is_vm_available() == 1);

    char *out = NULL; size_t len = 0;
    assert(ms_bridge_dispatch_owned("tmpdir", "{}", &out, &len) == MS_BRIDGE_OK);
    assert(strcmp(out, app_tmp) == 0);
    ms_bridge_free_string(out);

    assert(ms_bridge_dispatch_owned("temporary_file", "{}", &out, &len) == MS_BRIDGE_OK);
    assert(strcmp(out, app_tmp) == 0);
    ms_bridge_free_string(out);

    assert(ms_bridge_dispatch_owned("library_path", "{}", &out, &len) == MS_BRIDGE_OK);
    assert(len == 0);
    ms_bridge_free_string(out);

    /* Live JVM -> Rust JNI NativeNet & NativeChannel roundtrip with binary body + Arabic UTF-8 */
    int net_rc = ms_bridge_dispatch_owned("nativenet", "{\"url\":\"https://example.invalid\"}", &out, &len);
    assert(net_rc == MS_BRIDGE_OK);
    assert(g_net_calls == 1);
    assert(strstr(out, "\"code\":200") != NULL && strstr(out, "pong-") != NULL);
    assert(strcmp(g_last_topic, "nativenet.done") == 0);
    assert(strlen(g_last_channel_payload) > 0);
    ms_bridge_free_string(out);

    /* Large > 16 KiB UTF-8 response executed once */
    assert(ms_bridge_dispatch_owned("large", "{}", &out, &len) == MS_BRIDGE_OK);
    assert(len > 100000);
    ms_bridge_free_string(out);

    assert(ms_bridge_dispatch_owned("oversize", "{}", &out, &len) == MS_BRIDGE_BUFFER_TOO_SMALL);
    assert(out == NULL && len == 0);

    assert(ms_bridge_dispatch_owned("throw", "{}", &out, &len) == MS_BRIDGE_JAVA_EXCEPTION);
    assert(ms_bridge_dispatch_owned("null", "{}", &out, &len) == MS_BRIDGE_JAVA_EXCEPTION);
    assert(ms_bridge_dispatch_owned("nul", "{}", &out, &len) == MS_BRIDGE_JNI_ERROR);

    pthread_t threads[4];
    worker_arg args[4];
    for (int i = 0; i < 4; i++) {
        args[i].action = "echo";
        args[i].payload = "hello";
        args[i].rc = -1; args[i].out = NULL; args[i].len = 0;
        assert(pthread_create(&threads[i], NULL, worker_fn, &args[i]) == 0);
    }
    for (int i = 0; i < 4; i++) {
        pthread_join(threads[i], NULL);
        assert(args[i].rc == MS_BRIDGE_OK && strcmp(args[i].out, "hello") == 0);
        ms_bridge_free_string(args[i].out);
    }

    ms_java_bridge_uninstall();
    assert(ms_bridge_is_vm_available() == 0);
    printf("PASS live JVM + Rust JNI + NativeNet/NativeChannel bridge suite\n");
    return 0;
}
"""


def pick_cc() -> str:
    env_cc = os.environ.get("CC")
    if env_cc and shutil.which(env_cc):
        return env_cc
    for candidate in ("cc", "gcc", "clang"):
        path = shutil.which(candidate)
        if path:
            probe = subprocess.run([path, "--version"], capture_output=True, text=True)
            if probe.returncode == 0:
                return path
    raise RuntimeError("No working C compiler found")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--java-home", type=Path)
    parser.add_argument("--cc")
    args = parser.parse_args()
    java_home = args.java_home
    if java_home is None:
        env_jh = os.environ.get("JAVA_HOME")
        if env_jh and Path(env_jh).is_dir():
            java_home = Path(env_jh)
        else:
            executable = shutil.which("java")
            if not executable:
                parser.error("Java is required; no test was run")
            java_home = Path(executable).resolve().parents[1]
    java_home = java_home.resolve()
    java = java_home / "bin/java"
    system = "darwin" if platform.system() == "Darwin" else "linux"
    for path in (java, java_home / "include/jni.h", java_home / "include" / system / "jni_md.h"):
        if not path.is_file():
            parser.error("Missing explicit JDK input: " + str(path))

    # Ensure Rust host library is up to date
    subprocess.run(["python3", str(ROOT / "scripts/build-rust-native.py"), "--target", "host"], cwd=ROOT, check=True)
    rust_lib = ROOT / "build/rust-lib/host/libmangashelf_native.a"

    inputs = [
        ROOT / "rust/mangashelf-native/Cargo.toml",
        ROOT / "rust/mangashelf-native/src/lib.rs",
        ROOT / "rust/mangashelf-native/src/java_runtime.rs",
        ROOT / "rust/mangashelf-native/src/java_bridge.rs",
        ROOT / "rust/mangashelf-native/src/bridge.rs",
        ROOT / "rust/mangashelf-native/src/jni_sys.rs",
        ROOT / "runtime-native/MSJavaRuntime.h",
        ROOT / "runtime-native/MSJavaBridge.h",
        ROOT / "Sources/CSafeArchive/include/MSJNIBridge.h",
        ROOT / "runtime-host/src/main/java/org/tachiyomi/NativeNet.java",
        ROOT / "runtime-host/src/main/java/org/tachiyomi/NativeChannel.java",
        ROOT / "runtime-native/tests/BridgeFixture.java",
    ]
    report = {
        "recorded_at": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "scope": "Live Host HotSpot JVM linked directly with Rust mangashelf_native staticlib; exercises JNI_CreateJavaVM, ms_bridge_dispatch_owned, NativeNet.call_utf8, NativeChannel.call_utf8, UTF-8 Arabic paths, and concurrency.",
        "inputs_sha256": {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in inputs},
    }
    try:
        cc = args.cc or pick_cc()
        with tempfile.TemporaryDirectory(prefix="mangashelf-java-bridge-") as temporary:
            directory = Path(temporary)
            classes = directory / "classes"
            classes.mkdir()
            subprocess.run(
                [str(java), "-m", "jdk.compiler/com.sun.tools.javac.Main", "--release", "17",
                 "-encoding", "UTF-8", "-d", str(classes),
                 str(ROOT / "runtime-host/src/main/java/org/tachiyomi/NativeNet.java"),
                 str(ROOT / "runtime-host/src/main/java/org/tachiyomi/NativeChannel.java"),
                 str(ROOT / "runtime-native/tests/BridgeFixture.java")],
                check=True, timeout=60,
            )
            driver_c = directory / "java_bridge_driver.c"
            driver_c.write_text(DRIVER_C)
            library = java_home / "lib/server"
            executable = directory / "java-bridge-test"
            link_flags = (
                ["-Wl,-force_load", str(rust_lib), "-Wl,-export_dynamic", "-lz"]
                if platform.system() == "Darwin"
                else ["-Wl,--whole-archive", str(rust_lib), "-Wl,--no-whole-archive", "-Wl,--export-dynamic", "-lz", "-ldl", "-lm"]
            )
            command = [
                cc, "-std=c11", "-Wall", "-Wextra", "-Werror", "-pthread",
                "-I" + str(java_home / "include"),
                "-I" + str(java_home / "include" / system),
                "-I" + str(ROOT / "runtime-native"),
                "-I" + str(ROOT / "Sources/CSafeArchive/include"),
                str(driver_c),
                *link_flags,
                "-L" + str(library),
                "-Wl,-rpath," + str(library),
                "-ljvm",
                "-o", str(executable),
            ]
            subprocess.run(command, check=True, capture_output=True, text=True, timeout=60)
            application_temp = directory / "العربية 📚"
            application_temp.mkdir()
            result = subprocess.run(
                [str(executable), str(classes), str(java_home), str(application_temp)],
                capture_output=True, text=True, timeout=60,
            )
            report.update(exit_code=result.returncode, stdout=result.stdout, stderr=result.stderr, passed=result.returncode == 0)
        version = subprocess.run([str(java), "-version"], capture_output=True, text=True, timeout=15)
        report["host_java"] = version.stderr.strip()
    except (subprocess.SubprocessError, OSError) as error:
        report.update(passed=False, error=str(error))
        if isinstance(error, subprocess.CalledProcessError):
            report.update(stdout=error.stdout, stderr=error.stderr)
    destination = ROOT / "validation/java-bridge-host.json"
    destination.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report.get("passed") else 1


if __name__ == "__main__":
    raise SystemExit(main())
