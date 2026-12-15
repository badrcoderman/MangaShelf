#!/usr/bin/env python3
"""Apples-to-apples native performance benchmark for MangaShelf (C baseline vs Rust)."""
import argparse
import gzip
import hashlib
import io
import json
import os
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

BENCH_DRIVER_C = r'''
#define _POSIX_C_SOURCE 200809L
#include "CSafeArchive.h"
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static int bench_dispatcher(const char *action, const char *payload, char *output, size_t capacity, size_t *needed) {
    (void)action; (void)payload;
    static const char ok[] = "{\"ok\":true}";
    size_t len = sizeof(ok) - 1;
    if (needed) *needed = len;
    if (capacity < sizeof(ok)) return MS_BRIDGE_BUFFER_TOO_SMALL;
    memcpy(output, ok, sizeof(ok));
    return MS_BRIDGE_OK;
}

static void bench_net(const char *req_json, const uint8_t *body, size_t body_len,
                      char **out_resp_json, uint8_t **out_body, size_t *out_body_len) {
    (void)req_json; (void)body; (void)body_len;
    if (out_resp_json) *out_resp_json = NULL;
    if (out_body) *out_body = NULL;
    if (out_body_len) *out_body_len = 0;
}

static volatile uint64_t g_sink = 0;

struct ThreadArg {
    int iters;
    uint64_t acc;
};

static void *bridge_worker(void *raw) {
    struct ThreadArg *arg = (struct ThreadArg *)raw;
    char out[64];
    size_t needed = 0;
    char *resp = NULL;
    uint8_t *rbody = NULL;
    size_t rlen = 0;
    uint64_t acc = 0;
    for (int i = 0; i < arg->iters; i++) {
        acc += (uint64_t)ms_bridge_is_vm_available();
        acc += (uint64_t)ms_bridge_dispatch("status", "{}", out, sizeof(out), &needed);
        ms_bridge_invoke_net("{\"url\":\"https://example.invalid\"}", NULL, 0, &resp, &rbody, &rlen);
    }
    arg->acc = acc;
    return NULL;
}

static uint8_t *read_all(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 0) { fclose(f); return NULL; }
    uint8_t *buf = (uint8_t *)malloc((size_t)sz + 1);
    if (!buf) { fclose(f); return NULL; }
    size_t n = fread(buf, 1, (size_t)sz, f);
    fclose(f);
    *out_len = n;
    return buf;
}

static void summarize(const char *name, double *samples, int n, double payload_mb, double ops) {
    for (int i = 0; i < n; i++) {
        for (int j = i + 1; j < n; j++) {
            if (samples[j] < samples[i]) {
                double t = samples[i]; samples[i] = samples[j]; samples[j] = t;
            }
        }
    }
    double sum = 0.0;
    for (int i = 0; i < n; i++) sum += samples[i];
    double mean = sum / (double)n;
    double med = (n % 2 == 1) ? samples[n / 2] : 0.5 * (samples[n / 2 - 1] + samples[n / 2]);
    double p95 = samples[(int)(0.95 * (double)(n - 1))];
    double mb_s = (payload_mb > 0.0 && med > 0.0) ? (payload_mb / (med / 1000.0)) : 0.0;
    double ops_s = (ops > 0.0 && med > 0.0) ? (ops / (med / 1000.0)) : 0.0;
    printf("{\"name\":\"%s\",\"median_ms\":%.4f,\"mean_ms\":%.4f,\"p95_ms\":%.4f,\"throughput_mb_s\":%.2f,\"ops_per_sec\":%.2f}\n",
           name, med, mean, p95, mb_s, ops_s);
}

static unsigned fuzz_rng = 7189;
static unsigned fuzz_next(void) { fuzz_rng ^= fuzz_rng << 13; fuzz_rng ^= fuzz_rng >> 17; fuzz_rng ^= fuzz_rng << 5; return fuzz_rng; }
static void fuzz_exercise(const uint8_t *data, size_t size) {
    ms_zip zip; ms_zip_entry entry; uint8_t output[65536];
    ms_zip_limits limits = {128, 65536, 262144, 500};
    if (ms_zip_open(data, size, limits, &zip) == MS_OK) {
        for (unsigned i = 0; i < 128 && ms_zip_next(&zip, &entry) == MS_OK; i++) {
            if (ms_zip_extract(&zip, &entry, output, sizeof(output)) == MS_OK) g_sink += output[0];
        }
    }
    size_t offset = 0; ms_pb_field field;
    for (unsigned i = 0; i < 256 && ms_pb_next(data, size, &offset, &field) == MS_OK; i++) {
        g_sink += field.number;
    }
    size_t written = 0;
    if (ms_gzip_decode(data, size, output, sizeof(output), &written) == MS_OK) g_sink += written;
}

int main(int argc, char **argv) {
    if (argc != 6) {
        fprintf(stderr, "usage: bench stored.cbz deflate.cbz payload.gz payload.pb seed.cbz\n");
        return 2;
    }
    size_t stored_len = 0, deflate_len = 0, gz_len = 0, pb_len = 0, seed_len = 0;
    uint8_t *stored = read_all(argv[1], &stored_len);
    uint8_t *deflate = read_all(argv[2], &deflate_len);
    uint8_t *gz = read_all(argv[3], &gz_len);
    uint8_t *pb = read_all(argv[4], &pb_len);
    uint8_t *seed = read_all(argv[5], &seed_len);
    if (!stored || !deflate || !gz || !pb || !seed) return 3;

    const size_t extract_cap = 512 * 1024;
    uint8_t *extract_buf = (uint8_t *)malloc(extract_cap);
    const size_t gz_out_cap = 16 * 1024 * 1024;
    uint8_t *gz_out = (uint8_t *)malloc(gz_out_cap);
    if (!extract_buf || !gz_out) return 4;

    ms_zip_limits limits = {4096, 32 * 1024 * 1024, 1024ULL * 1024 * 1024, 500};
    double samples[10];

    /* 1. cbz_stored_40p_8mb */
    for (int run = -3; run < 10; run++) {
        double t0 = now_ms();
        uint64_t acc = 0;
        for (int rep = 0; rep < 3; rep++) {
            ms_zip z; ms_zip_entry e;
            if (ms_zip_open(stored, stored_len, limits, &z) != MS_OK) return 10;
            while (ms_zip_next(&z, &e) == MS_OK) {
                if (ms_zip_extract(&z, &e, extract_buf, extract_cap) != MS_OK) return 11;
                acc += extract_buf[0] + e.uncompressed_size;
            }
        }
        double dt = now_ms() - t0;
        g_sink += acc;
        if (run >= 0) samples[run] = dt;
    }
    summarize("cbz_stored_40p_8mb_x3", samples, 10, 24.0, 120.0);

    /* 2. cbz_deflate_40p_8mb */
    for (int run = -3; run < 10; run++) {
        double t0 = now_ms();
        uint64_t acc = 0;
        for (int rep = 0; rep < 2; rep++) {
            ms_zip z; ms_zip_entry e;
            if (ms_zip_open(deflate, deflate_len, limits, &z) != MS_OK) return 12;
            while (ms_zip_next(&z, &e) == MS_OK) {
                if (ms_zip_extract(&z, &e, extract_buf, extract_cap) != MS_OK) return 13;
                acc += extract_buf[0] + e.uncompressed_size;
            }
        }
        double dt = now_ms() - t0;
        g_sink += acc;
        if (run >= 0) samples[run] = dt;
    }
    summarize("cbz_deflate_40p_8mb_x2", samples, 10, 16.0, 80.0);

    /* 3. gzip_decode_4mb */
    for (int run = -3; run < 10; run++) {
        double t0 = now_ms();
        size_t written = 0;
        for (int rep = 0; rep < 5; rep++) {
            if (ms_gzip_decode(gz, gz_len, gz_out, gz_out_cap, &written) != MS_OK) return 14;
            g_sink += written;
        }
        double dt = now_ms() - t0;
        if (run >= 0) samples[run] = dt;
    }
    summarize("gzip_decode_4mb_x5", samples, 10, (double)pb_len * 5.0 / (1024.0 * 1024.0), 5.0);

    /* 4. protobuf_scan */
    uint64_t pb_fields = 0;
    for (int run = -3; run < 10; run++) {
        double t0 = now_ms();
        uint64_t count = 0;
        for (int rep = 0; rep < 10; rep++) {
            size_t off = 0;
            ms_pb_field f;
            while (ms_pb_next(pb, pb_len, &off, &f) == MS_OK) {
                count++;
                g_sink += f.number + f.length + f.integer;
            }
        }
        double dt = now_ms() - t0;
        pb_fields = count;
        if (run >= 0) samples[run] = dt;
    }
    summarize("protobuf_scan_x10", samples, 10, (double)pb_len * 10.0 / (1024.0 * 1024.0), (double)pb_fields);

    /* 5. bridge_dispatch_1t and 4t */
    ms_bridge_register_dispatcher(bench_dispatcher);
    ms_bridge_register_net(bench_net, NULL);
    for (int run = -3; run < 10; run++) {
        struct ThreadArg arg = { 250000, 0 };
        double t0 = now_ms();
        bridge_worker(&arg);
        double dt = now_ms() - t0;
        g_sink += arg.acc;
        if (run >= 0) samples[run] = dt;
    }
    summarize("bridge_dispatch_1t_750k_ops", samples, 10, 0.0, 750000.0);

    for (int run = -3; run < 10; run++) {
        struct ThreadArg args[4] = { {125000,0}, {125000,0}, {125000,0}, {125000,0} };
        pthread_t threads[4];
        double t0 = now_ms();
        for (int t = 0; t < 4; t++) pthread_create(&threads[t], NULL, bridge_worker, &args[t]);
        for (int t = 0; t < 4; t++) { pthread_join(threads[t], NULL); g_sink += args[t].acc; }
        double dt = now_ms() - t0;
        if (run >= 0) samples[run] = dt;
    }
    summarize("bridge_dispatch_4t_1500k_ops", samples, 10, 0.0, 1500000.0);

    /* 6. fuzz_60k */
    uint8_t bytes[4096];
    uint8_t sbuf[4096];
    size_t ssz = seed_len < sizeof(sbuf) ? seed_len : sizeof(sbuf);
    memcpy(sbuf, seed, ssz);
    for (int run = 0; run < 3; run++) {
        fuzz_rng = 7189;
        double t0 = now_ms();
        for (unsigned i = 0; i < 30000; i++) {
            size_t sz = fuzz_next() % sizeof(bytes);
            for (size_t j = 0; j < sz; j++) bytes[j] = (uint8_t)fuzz_next();
            fuzz_exercise(bytes, sz);
            if (ssz) {
                memcpy(bytes, sbuf, ssz);
                for (unsigned j = 0; j < 4; j++) bytes[fuzz_next() % ssz] = (uint8_t)fuzz_next();
                fuzz_exercise(bytes, ssz);
            }
        }
        double dt = now_ms() - t0;
        samples[run] = dt;
    }
    summarize("fuzz_60k_inputs", samples, 3, 0.0, 60000.0);

    free(stored); free(deflate); free(gz); free(pb); free(seed); free(extract_buf); free(gz_out);
    return 0;
}
'''


def pb_varint(val: int) -> bytes:
    out = bytearray()
    while val >= 0x80:
        out.append((val & 0x7F) | 0x80)
        val >>= 7
    out.append(val)
    return bytes(out)


def pb_bytes(field: int, payload: bytes) -> bytes:
    return pb_varint((field << 3) | 2) + pb_varint(len(payload)) + payload


def pb_u64(field: int, val: int) -> bytes:
    return pb_varint((field << 3) | 0) + pb_varint(val)


def make_fixtures(tmpdir: Path):
    # Deterministic semi-compressible image-like pages (40 x 204.8 KiB = 8 MiB)
    page_template = bytearray(200 * 1024)
    for i in range(0, len(page_template), 32):
        h = hashlib.blake2b(i.to_bytes(4, "little"), digest_size=32).digest() if hasattr(hashlib, "blake2b") else hashlib.sha256(i.to_bytes(4, "little")).digest()
        # Half repetitive pattern, half pseudo-random entropy -> realistic comic/manga PNG/JPEG behavior
        page_template[i:i+16] = b"\x89PNG\r\n\x1a\nMANGAPAGE"
        page_template[i+16:i+32] = h[:16]
    page_bytes = bytes(page_template)

    stored_path = tmpdir / "stored.cbz"
    deflate_path = tmpdir / "deflate.cbz"
    for path, comp in ((stored_path, zipfile.ZIP_STORED), (deflate_path, zipfile.ZIP_DEFLATED)):
        with zipfile.ZipFile(path, "w", compression=comp) as zf:
            for idx in range(40):
                # Change 4 bytes per page so buffers aren't byte-identical
                b = bytearray(page_bytes)
                b[0:4] = idx.to_bytes(4, "little")
                zf.writestr(f"chapter_001/page_{idx+1:03d}.png", bytes(b))

    # ~4 MiB realistic protobuf payload (~250k+ fields)
    pb_chunk = bytearray()
    ch = pb_bytes(1, b"/manga/demo/ch/001") + pb_bytes(2, b"Chapter Title Demo") + pb_u64(4, 1) + pb_u64(6, 12) + pb_u64(10, 1)
    for i in range(6000):
        # each entry has ~6 top/inner fields -> 36k inner or scan top-level + nested
        pb_chunk += pb_u64(1, 100000 + i)
        pb_chunk += pb_bytes(2, f"/manga/series-{i:04d}".encode())
        pb_chunk += pb_bytes(3, f"Manga Title Number {i:04d}".encode())
        pb_chunk += pb_bytes(5, b"Author Name Example")
        pb_chunk += pb_bytes(16, ch)
        pb_chunk += pb_u64(100, 1)
    # 6000 * 6 = 36,000 top-level fields (~480 KiB); repeat 8x -> ~3.8 MiB (~288,000 top fields)
    pb_bytes_full = bytes(pb_chunk) * 8
    pb_path = tmpdir / "payload.pb"
    pb_path.write_bytes(pb_bytes_full)
    gz_path = tmpdir / "payload.gz"
    gz_path.write_bytes(gzip.compress(pb_bytes_full, compresslevel=6))

    seed_path = ROOT / "Tests/ReaderCoreTests/Fixtures/TestComic.cbz"
    return stored_path, deflate_path, gz_path, pb_path, seed_path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--backend", choices=["c", "rust"], required=True)
    parser.add_argument("--output", type=Path, default=None)
    args = parser.parse_args()

    out_path = args.output or (ROOT / "validation" / f"benchmark-{args.backend}.json")
    out_path.parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix=f"mangashelf-bench-{args.backend}-") as tmp:
        tdir = Path(tmp)
        driver_src = tdir / "driver.c"
        driver_src.write_text(BENCH_DRIVER_C)
        driver_exe = tdir / "bench_driver"

        cc = os.environ.get("CC", "cc")
        common_flags = [
            "-std=c11", "-O2",
            "-I", str(ROOT / "Sources/CSafeArchive/include"),
        ]
        if platform.system() == "Darwin":
            sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
            arch = platform.machine()
            common_flags += ["-arch", "arm64" if arch == "arm64" else arch, "-isysroot", sdk]
            clang_bin = shutil.which("clang") or cc
        else:
            clang_bin = cc

        if args.backend == "c":
            cmd = [
                clang_bin, *common_flags,
                str(driver_src),
                str(ROOT / "Sources/CSafeArchive/archive.c"),
                str(ROOT / "Sources/CSafeArchive/MSJNIBridge.c"),
                "-lz", "-lpthread", "-o", str(driver_exe),
            ]
        else:
            subprocess.run([sys.executable, str(ROOT / "scripts/build-rust-native.py"), "--target", "host"], check=True)
            rust_lib = ROOT / "build/rust-lib/host/libmangashelf_native.a"
            if not rust_lib.is_file():
                raise RuntimeError(f"Missing Rust static library: {rust_lib}")
            cmd = [
                clang_bin, *common_flags,
                str(driver_src),
                str(rust_lib),
                "-lz", "-lpthread", "-ldl", "-lm", "-o", str(driver_exe),
            ]
            if platform.system() == "Darwin":
                cmd.remove("-ldl")

        subprocess.run(cmd, check=True)
        fixtures = make_fixtures(tdir)
        run_res = subprocess.run([str(driver_exe), *map(str, fixtures)], check=True, capture_output=True, text=True)

    benchmarks = [json.loads(line) for line in run_res.stdout.strip().splitlines() if line.strip()]
    report = {
        "backend": args.backend,
        "platform": platform.platform(),
        "machine": platform.machine(),
        "benchmarks": benchmarks,
    }
    out_path.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()
