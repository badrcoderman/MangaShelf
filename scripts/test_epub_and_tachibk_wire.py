#!/usr/bin/env python3
"""Linux C/Python wire tests for EPUB ZIP containers and Mihon .tachibk gzip+protobuf payloads."""

import ctypes as C
import gzip
import io
import pathlib
import struct
import subprocess
import tempfile
import unittest
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
SRC = ROOT / "Sources/CSafeArchive/archive.c"
INC = ROOT / "Sources/CSafeArchive/include"

MS_OK = 0
MS_DONE = 6


class MSZipLimits(C.Structure):
    _fields_ = [
        ("entry_limit", C.c_uint32),
        ("entry_bytes_limit", C.c_uint32),
        ("total_bytes_limit", C.c_uint64),
        ("ratio_limit", C.c_uint32),
    ]


class MSZip(C.Structure):
    _fields_ = [
        ("bytes", C.c_void_p),
        ("size", C.c_size_t),
        ("central_offset", C.c_size_t),
        ("central_end", C.c_size_t),
        ("cursor", C.c_size_t),
        ("count", C.c_uint32),
        ("seen", C.c_uint32),
        ("expanded_total", C.c_uint64),
        ("limits", MSZipLimits),
    ]


class MSZipEntry(C.Structure):
    _fields_ = [
        ("name", C.c_void_p),
        ("name_length", C.c_uint16),
        ("method", C.c_uint16),
        ("flags", C.c_uint16),
        ("compressed_size", C.c_uint32),
        ("uncompressed_size", C.c_uint32),
        ("crc", C.c_uint32),
        ("data_offset", C.c_size_t),
    ]


class MSPBField(C.Structure):
    _fields_ = [
        ("number", C.c_uint32),
        ("wire_type", C.c_uint32),
        ("integer", C.c_uint64),
        ("bytes", C.c_void_p),
        ("length", C.c_size_t),
    ]


def compile_library(tmpdir: pathlib.Path):
    out = tmpdir / "libcsafearchive_wire.so"
    subprocess.run(
        ["cc", "-std=c11", "-shared", "-fPIC", "-O2", "-I", str(INC), str(SRC), "-lz", "-o", str(out)],
        check=True,
    )
    lib = C.CDLL(str(out))
    lib.ms_zip_open.argtypes = [C.c_void_p, C.c_size_t, MSZipLimits, C.POINTER(MSZip)]
    lib.ms_zip_open.restype = C.c_int
    lib.ms_zip_next.argtypes = [C.POINTER(MSZip), C.POINTER(MSZipEntry)]
    lib.ms_zip_next.restype = C.c_int
    lib.ms_zip_extract.argtypes = [C.POINTER(MSZip), C.POINTER(MSZipEntry), C.c_void_p, C.c_size_t]
    lib.ms_zip_extract.restype = C.c_int
    lib.ms_gzip_decode.argtypes = [C.c_void_p, C.c_size_t, C.c_void_p, C.c_size_t, C.POINTER(C.c_size_t)]
    lib.ms_gzip_decode.restype = C.c_int
    lib.ms_pb_next.argtypes = [C.c_void_p, C.c_size_t, C.POINTER(C.c_size_t), C.POINTER(MSPBField)]
    lib.ms_pb_next.restype = C.c_int
    return lib


def pb_varint(val: int) -> bytes:
    out = bytearray()
    while True:
        if (val & ~0x7F) == 0:
            out.append(val)
            return bytes(out)
        out.append((val & 0x7F) | 0x80)
        val >>= 7


def pb_str(field: int, text: str) -> bytes:
    b = text.encode("utf-8")
    return pb_varint((field << 3) | 2) + pb_varint(len(b)) + b


def pb_msg(field: int, payload: bytes) -> bytes:
    return pb_varint((field << 3) | 2) + pb_varint(len(payload)) + payload


def pb_int(field: int, val: int) -> bytes:
    return pb_varint((field << 3) | 0) + pb_varint(val)


def pb_float32(field: int, val: float) -> bytes:
    return pb_varint((field << 3) | 5) + struct.pack("<f", val)


class EPUBAndTachibkWireTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls._tmpdir = tempfile.TemporaryDirectory()
        cls.lib = compile_library(pathlib.Path(cls._tmpdir.name))

    @classmethod
    def tearDownClass(cls):
        cls._tmpdir.cleanup()

    def test_synthetic_epub_container_opens_and_extracts_through_csafearchive(self):
        buf = io.BytesIO()
        container_xml = (
            b'<?xml version="1.0"?>'
            b'<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">'
            b'<rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>'
            b'</container>'
        )
        opf_xml = (
            b'<?xml version="1.0"?><package version="3.0"><manifest>'
            b'<item id="img1" href="images/01.png" media-type="image/png"/></manifest>'
            b'<spine><itemref idref="img1"/></spine></package>'
        )
        png_bytes = b"\x89PNG\r\n\x1a\nDEMO"
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("mimetype", b"application/epub+zip")
            zf.writestr("META-INF/container.xml", container_xml)
            zf.writestr("OEBPS/content.opf", opf_xml)
            zf.writestr("OEBPS/images/01.png", png_bytes)

        raw = C.create_string_buffer(buf.getvalue())
        limits = MSZipLimits(4096, 32 * 1024 * 1024, 256 * 1024 * 1024, 500)
        z = MSZip()
        self.assertEqual(self.lib.ms_zip_open(raw, len(buf.getvalue()), limits, C.byref(z)), MS_OK)

        extracted = {}
        while True:
            entry = MSZipEntry()
            rc = self.lib.ms_zip_next(C.byref(z), C.byref(entry))
            if rc == MS_DONE:
                break
            self.assertEqual(rc, MS_OK)
            name = C.string_at(entry.name, entry.name_length).decode("utf-8")
            out_buf = C.create_string_buffer(max(1, entry.uncompressed_size))
            self.assertEqual(
                self.lib.ms_zip_extract(C.byref(z), C.byref(entry), out_buf, len(out_buf)),
                MS_OK,
            )
            extracted[name] = out_buf.raw[: entry.uncompressed_size]

        self.assertEqual(extracted["mimetype"], b"application/epub+zip")
        self.assertEqual(extracted["OEBPS/images/01.png"], png_bytes)

    def test_synthetic_tachibk_gzip_protobuf_wire_parses(self):
        ch = pb_str(1, "/ch/1") + pb_str(2, "Ch 1") + pb_int(4, 1) + pb_float32(9, 1.5)
        manga = pb_int(1, 9001) + pb_str(2, "/m/1") + pb_str(3, "Wire Test") + pb_msg(16, ch) + pb_int(100, 1)
        cat = pb_str(1, "Default") + pb_int(2, 0)
        src = pb_str(1, "Wire Source") + pb_int(2, 9001)
        pb_payload = pb_msg(1, manga) + pb_msg(2, cat) + pb_msg(101, src)
        gz = gzip.compress(pb_payload)

        gz_arr = C.create_string_buffer(gz)
        out_arr = C.create_string_buffer(65536)
        written = C.c_size_t(0)
        self.assertEqual(self.lib.ms_gzip_decode(gz_arr, len(gz), out_arr, 65536, C.byref(written)), MS_OK)
        self.assertEqual(out_arr.raw[: written.value], pb_payload)

        cursor = C.c_size_t(0)
        field = MSPBField()
        top_numbers = []
        while cursor.value < written.value:
            self.assertEqual(self.lib.ms_pb_next(out_arr, written.value, C.byref(cursor), C.byref(field)), MS_OK)
            top_numbers.append(field.number)
        self.assertEqual(top_numbers, [1, 2, 101])


if __name__ == "__main__":
    unittest.main()
