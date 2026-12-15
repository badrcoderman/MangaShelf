#![allow(non_camel_case_types)]
use core::ffi::{c_char, c_int, c_uint, c_ulong, c_void};
use core::ptr;
use core::slice;

pub type ms_status = u32;

pub const MS_OK: ms_status = 0;
pub const MS_INVALID: ms_status = 1;
pub const MS_LIMIT: ms_status = 2;
pub const MS_UNSUPPORTED: ms_status = 3;
pub const MS_INTEGRITY: ms_status = 4;
pub const MS_MEMORY: ms_status = 5;
pub const MS_DONE: ms_status = 6;

#[repr(C)]
#[derive(Copy, Clone, Default)]
pub struct ms_zip_limits {
    pub entry_limit: u32,
    pub entry_bytes_limit: u32,
    pub total_bytes_limit: u64,
    pub ratio_limit: u32,
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct ms_zip_entry {
    pub name: *const u8,
    pub name_length: u16,
    pub method: u16,
    pub flags: u16,
    pub compressed_size: u32,
    pub uncompressed_size: u32,
    pub crc: u32,
    pub data_offset: usize,
}

impl Default for ms_zip_entry {
    fn default() -> Self {
        Self {
            name: ptr::null(),
            name_length: 0,
            method: 0,
            flags: 0,
            compressed_size: 0,
            uncompressed_size: 0,
            crc: 0,
            data_offset: 0,
        }
    }
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct ms_zip {
    pub bytes: *const u8,
    pub size: usize,
    pub central_offset: usize,
    pub central_end: usize,
    pub cursor: usize,
    pub count: u32,
    pub seen: u32,
    pub expanded_total: u64,
    pub limits: ms_zip_limits,
}

impl Default for ms_zip {
    fn default() -> Self {
        Self {
            bytes: ptr::null(),
            size: 0,
            central_offset: 0,
            central_end: 0,
            cursor: 0,
            count: 0,
            seen: 0,
            expanded_total: 0,
            limits: ms_zip_limits::default(),
        }
    }
}

#[repr(C)]
#[derive(Copy, Clone)]
pub struct ms_pb_field {
    pub number: u32,
    pub wire_type: u32,
    pub integer: u64,
    pub bytes: *const u8,
    pub length: usize,
}

impl Default for ms_pb_field {
    fn default() -> Self {
        Self {
            number: 0,
            wire_type: 0,
            integer: 0,
            bytes: ptr::null(),
            length: 0,
        }
    }
}

/* ---- System zlib FFI (LP64 exact layout) ---- */

const Z_OK: c_int = 0;
const Z_STREAM_END: c_int = 1;
const Z_MEM_ERROR: c_int = -4;
const Z_FINISH: c_int = 4;
const MAX_WBITS: c_int = 15;

#[repr(C)]
struct z_stream {
    next_in: *const u8,
    avail_in: c_uint,
    total_in: c_ulong,
    next_out: *mut u8,
    avail_out: c_uint,
    total_out: c_ulong,
    msg: *const c_char,
    state: *mut c_void,
    zalloc: *mut c_void,
    zfree: *mut c_void,
    opaque: *mut c_void,
    data_type: c_int,
    adler: c_ulong,
    reserved: c_ulong,
}

const _: () = assert!(core::mem::size_of::<z_stream>() == 112);

extern "C" {
    fn inflateInit2_(strm: *mut z_stream, windowBits: c_int, version: *const c_char, stream_size: c_int) -> c_int;
    fn inflate(strm: *mut z_stream, flush: c_int) -> c_int;
    fn inflateEnd(strm: *mut z_stream) -> c_int;
}

/* ---- Fast Hardware / Slicing-by-8 IEEE CRC-32 ---- */

const fn make_crc_tables() -> [[u32; 256]; 8] {
    let mut tables = [[0u32; 256]; 8];
    let poly: u32 = 0xEDB8_8320;
    let mut i = 0;
    while i < 256 {
        let mut c = i as u32;
        let mut k = 0;
        while k < 8 {
            c = if (c & 1) != 0 { poly ^ (c >> 1) } else { c >> 1 };
            k += 1;
        }
        tables[0][i] = c;
        i += 1;
    }
    let mut t = 1;
    while t < 8 {
        let mut idx = 0;
        while idx < 256 {
            let prev = tables[t - 1][idx];
            tables[t][idx] = tables[0][(prev & 0xFF) as usize] ^ (prev >> 8);
            idx += 1;
        }
        t += 1;
    }
    tables
}

static CRC32_TABLES: [[u32; 256]; 8] = make_crc_tables();

#[inline(always)]
fn crc32_ieee(data: &[u8]) -> u32 {
    #[cfg(all(target_arch = "aarch64", target_feature = "crc"))]
    {
        return crc32_aarch64(data);
    }
    #[cfg(not(all(target_arch = "aarch64", target_feature = "crc")))]
    {
        crc32_slicing8(data)
    }
}

#[cfg(all(target_arch = "aarch64", target_feature = "crc"))]
#[inline(always)]
fn crc32_aarch64(mut data: &[u8]) -> u32 {
    use core::arch::aarch64::{__crc32b, __crc32d, __crc32h, __crc32w};
    let mut crc: u32 = !0;
    while data.len() >= 8 {
        let v = u64::from_le_bytes(data[..8].try_into().unwrap());
        unsafe {
            crc = __crc32d(crc, v);
        }
        data = &data[8..];
    }
    if data.len() >= 4 {
        let v = u32::from_le_bytes(data[..4].try_into().unwrap());
        unsafe {
            crc = __crc32w(crc, v);
        }
        data = &data[4..];
    }
    if data.len() >= 2 {
        let v = u16::from_le_bytes(data[..2].try_into().unwrap());
        unsafe {
            crc = __crc32h(crc, v);
        }
        data = &data[2..];
    }
    if let Some(&b) = data.first() {
        unsafe {
            crc = __crc32b(crc, b);
        }
    }
    !crc
}

#[cfg_attr(all(target_arch = "aarch64", target_feature = "crc"), allow(dead_code))]
#[inline(always)]
fn crc32_slicing8(mut data: &[u8]) -> u32 {
    let mut crc: u32 = !0;
    let t = &CRC32_TABLES;
    while data.len() >= 8 {
        let lo = u32::from_le_bytes([data[0], data[1], data[2], data[3]]) ^ crc;
        let hi = u32::from_le_bytes([data[4], data[5], data[6], data[7]]);
        crc = t[7][(lo & 0xFF) as usize]
            ^ t[6][((lo >> 8) & 0xFF) as usize]
            ^ t[5][((lo >> 16) & 0xFF) as usize]
            ^ t[4][((lo >> 24) & 0xFF) as usize]
            ^ t[3][(hi & 0xFF) as usize]
            ^ t[2][((hi >> 8) & 0xFF) as usize]
            ^ t[1][((hi >> 16) & 0xFF) as usize]
            ^ t[0][((hi >> 24) & 0xFF) as usize];
        data = &data[8..];
    }
    for &b in data {
        crc = t[0][((crc ^ b as u32) & 0xFF) as usize] ^ (crc >> 8);
    }
    !crc
}

/* ---- Integer & Bounds Helpers ---- */

#[inline(always)]
fn u16_le(slice: &[u8], off: usize) -> u16 {
    u16::from_le_bytes([slice[off], slice[off + 1]])
}

#[inline(always)]
fn u32_le(slice: &[u8], off: usize) -> u32 {
    u32::from_le_bytes([slice[off], slice[off + 1], slice[off + 2], slice[off + 3]])
}

#[inline(always)]
fn u64_le(slice: &[u8], off: usize) -> u64 {
    u64::from_le_bytes([
        slice[off],
        slice[off + 1],
        slice[off + 2],
        slice[off + 3],
        slice[off + 4],
        slice[off + 5],
        slice[off + 6],
        slice[off + 7],
    ])
}

#[inline(always)]
fn span(offset: usize, length: usize, end: usize) -> bool {
    offset <= end && length <= end - offset
}

fn resolve_zip64(
    extra: &[u8],
    expanded: &mut u32,
    packed: &mut u32,
    local: &mut u32,
) -> ms_status {
    let need = if *expanded == u32::MAX { 8 } else { 0 }
        + if *packed == u32::MAX { 8 } else { 0 }
        + if *local == u32::MAX { 8 } else { 0 };
    let mut off = 0usize;
    while off + 4 <= extra.len() {
        let tag = u16_le(extra, off);
        let size = u16_le(extra, off + 2) as usize;
        if !span(off + 4, size, extra.len()) {
            return MS_INVALID;
        }
        if tag == 0x0001 {
            if size < need {
                return MS_INVALID;
            }
            let mut pos = off + 4;
            if *expanded == u32::MAX {
                let v = u64_le(extra, pos);
                pos += 8;
                if v >= u32::MAX as u64 {
                    return MS_LIMIT;
                }
                *expanded = v as u32;
            }
            if *packed == u32::MAX {
                let v = u64_le(extra, pos);
                pos += 8;
                if v >= u32::MAX as u64 {
                    return MS_LIMIT;
                }
                *packed = v as u32;
            }
            if *local == u32::MAX {
                let v = u64_le(extra, pos);
                if v >= u32::MAX as u64 {
                    return MS_LIMIT;
                }
                *local = v as u32;
            }
            return MS_OK;
        }
        off += 4 + size;
    }
    if off == extra.len() {
        MS_UNSUPPORTED
    } else {
        MS_INVALID
    }
}

#[inline]
fn safe_name(name: &[u8]) -> bool {
    let n = name.len();
    if n == 0 || name[0] == b'/' {
        return false;
    }
    let mut start = 0usize;
    let mut i = 0usize;
    while i <= n {
        if i < n {
            let ch = name[i];
            if ch == 0 || ch == b'\\' || ch == b':' || ch < 32 {
                return false;
            }
        }
        if i == n || name[i] == b'/' {
            let len = i - start;
            if (len == 1 && name[start] == b'.')
                || (len == 2 && name[start] == b'.' && name[start + 1] == b'.')
            {
                return false;
            }
            if len == 0 && i < n {
                return false;
            }
            start = i + 1;
        }
        i += 1;
    }
    true
}

fn inflate_exact(src: &[u8], dst: &mut [u8], window_bits: c_int) -> Result<usize, ms_status> {
    if dst.is_empty() || src.len() > u32::MAX as usize || dst.len() > u32::MAX as usize {
        return Err(MS_LIMIT);
    }
    let mut stream = z_stream {
        next_in: src.as_ptr(),
        avail_in: src.len() as c_uint,
        total_in: 0,
        next_out: dst.as_mut_ptr(),
        avail_out: dst.len() as c_uint,
        total_out: 0,
        msg: ptr::null(),
        state: ptr::null_mut(),
        zalloc: ptr::null_mut(),
        zfree: ptr::null_mut(),
        opaque: ptr::null_mut(),
        data_type: 0,
        adler: 0,
        reserved: 0,
    };
    let ver = b"1.2.12\0";
    let init_res = unsafe {
        inflateInit2_(
            &mut stream,
            window_bits,
            ver.as_ptr() as *const c_char,
            core::mem::size_of::<z_stream>() as c_int,
        )
    };
    if init_res != Z_OK {
        return Err(if init_res == Z_MEM_ERROR { MS_MEMORY } else { MS_INVALID });
    }
    let res = unsafe { inflate(&mut stream, Z_FINISH) };
    let written = stream.total_out as usize;
    let status = if res == Z_STREAM_END && (stream.total_in as usize) == src.len() {
        MS_OK
    } else if res != Z_STREAM_END && stream.avail_out == 0 {
        MS_LIMIT
    } else if res == Z_MEM_ERROR {
        MS_MEMORY
    } else {
        MS_INVALID
    };
    unsafe {
        inflateEnd(&mut stream);
    }
    if status == MS_OK {
        Ok(written)
    } else {
        Err(status)
    }
}

/* ---- Exported C ABI ---- */

#[no_mangle]
pub unsafe extern "C" fn ms_zip_open(
    b_ptr: *const u8,
    n: usize,
    limits: ms_zip_limits,
    z: *mut ms_zip,
) -> ms_status {
    if b_ptr.is_null() || z.is_null() || n < 22 {
        return MS_INVALID;
    }
    let b = slice::from_raw_parts(b_ptr, n);
    let floor = n.saturating_sub(65557);
    let search_end = n - 21; // valid EOCD offsets are floor..=(n - 22)
    let mut found = None;
    for (rel, &sig0) in b[floor..search_end].iter().enumerate().rev() {
        if sig0 == 0x50 {
            let pos = floor + rel;
            let w = &b[pos..pos + 22];
            if w[1] == 0x4b
                && w[2] == 0x05
                && w[3] == 0x06
                && (u16::from_le_bytes([w[20], w[21]]) as usize) == (n - pos - 22)
            {
                found = Some(pos);
                break;
            }
        }
    }
    let e = match found {
        Some(pos) => pos,
        None => return MS_INVALID,
    };
    if u16_le(b, e + 4) != 0 || u16_le(b, e + 6) != 0 || u16_le(b, e + 8) != u16_le(b, e + 10) {
        return MS_UNSUPPORTED;
    }
    let count = u16_le(b, e + 10) as u32;
    let size = u32_le(b, e + 12);
    let off = u32_le(b, e + 16);
    if count == 65535 || size == u32::MAX || off == u32::MAX {
        return MS_UNSUPPORTED;
    }
    if count > limits.entry_limit {
        return MS_LIMIT;
    }
    let off_us = off as usize;
    let size_us = size as usize;
    if !span(off_us, size_us, e) || off_us + size_us != e {
        return MS_INVALID;
    }
    *z = ms_zip {
        bytes: b_ptr,
        size: n,
        central_offset: off_us,
        central_end: e,
        cursor: off_us,
        count,
        seen: 0,
        expanded_total: 0,
        limits,
    };
    MS_OK
}

#[no_mangle]
pub unsafe extern "C" fn ms_zip_next(z_ptr: *mut ms_zip, out: *mut ms_zip_entry) -> ms_status {
    if z_ptr.is_null() || out.is_null() {
        return MS_INVALID;
    }
    let z = &mut *z_ptr;
    if z.bytes.is_null() {
        return MS_INVALID;
    }
    if z.seen == z.count {
        return if z.cursor == z.central_end { MS_DONE } else { MS_INVALID };
    }
    let pos = z.cursor;
    if !span(pos, 46, z.central_end) {
        return MS_INVALID;
    }
    let all = slice::from_raw_parts(z.bytes, z.size);
    let c = &all[pos..z.central_end];
    if u32_le(c, 0) != 0x0201_4b50 {
        return MS_INVALID;
    }
    let flags = u16_le(c, 8);
    let method = u16_le(c, 10);
    let nl = u16_le(c, 28) as usize;
    let el = u16_le(c, 30) as usize;
    let cl = u16_le(c, 32) as usize;
    if !span(pos + 46, nl + el + cl, z.central_end) {
        return MS_INVALID;
    }
    if (flags & (1 | 0x40 | 0x2000)) != 0 {
        return MS_UNSUPPORTED;
    }
    if method != 0 && method != 8 {
        return MS_UNSUPPORTED;
    }
    if u16_le(c, 34) != 0 {
        return MS_UNSUPPORTED;
    }
    let mut packed = u32_le(c, 20);
    let mut expanded = u32_le(c, 24);
    let mut local = u32_le(c, 42);
    let crc = u32_le(c, 16);
    if packed == u32::MAX || expanded == u32::MAX || local == u32::MAX {
        let z64 = resolve_zip64(&c[46 + nl..46 + nl + el], &mut expanded, &mut packed, &mut local);
        if z64 != MS_OK {
            return z64;
        }
    }
    let name_slice = &c[46..46 + nl];
    if !safe_name(name_slice) {
        return MS_INVALID;
    }
    let mode = u32_le(c, 38) >> 16;
    if (mode & 0o170000) == 0o120000 {
        return MS_UNSUPPORTED;
    }
    if expanded > z.limits.entry_bytes_limit
        || z.expanded_total > z.limits.total_bytes_limit
        || (expanded as u64) > z.limits.total_bytes_limit - z.expanded_total
    {
        return MS_LIMIT;
    }
    if expanded != 0 && (packed == 0 || (expanded as u64) > (packed as u64) * (z.limits.ratio_limit as u64)) {
        return MS_LIMIT;
    }
    if method == 0 && packed != expanded {
        return MS_INVALID;
    }
    let local_us = local as usize;
    if !span(local_us, 30, z.central_offset) {
        return MS_INVALID;
    }
    let l = &all[local_us..z.central_offset];
    let lnl = u16_le(l, 26) as usize;
    let lel = u16_le(l, 28) as usize;
    if u32_le(l, 0) != 0x0403_4b50 || u16_le(l, 6) != flags || u16_le(l, 8) != method || lnl != nl {
        return MS_INVALID;
    }
    if !span(local_us + 30, lnl + lel, z.central_offset) {
        return MS_INVALID;
    }
    if &l[30..30 + nl] != name_slice {
        return MS_INVALID;
    }
    if (flags & 8) == 0 {
        let mut lpacked = u32_le(l, 18);
        let mut lexpanded = u32_le(l, 22);
        let mut dummy_local = 0u32;
        if (lpacked == u32::MAX) != (lexpanded == u32::MAX) {
            return MS_INVALID;
        }
        if lpacked == u32::MAX {
            let lz64 = resolve_zip64(
                &l[30 + lnl..30 + lnl + lel],
                &mut lexpanded,
                &mut lpacked,
                &mut dummy_local,
            );
            if lz64 != MS_OK {
                return lz64;
            }
        }
        if u32_le(l, 14) != crc || lpacked != packed || lexpanded != expanded {
            return MS_INTEGRITY;
        }
    }
    let data = local_us + 30 + lnl + lel;
    if !span(data, packed as usize, z.central_offset) {
        return MS_INVALID;
    }
    *out = ms_zip_entry {
        name: name_slice.as_ptr(),
        name_length: nl as u16,
        method,
        flags,
        compressed_size: packed,
        uncompressed_size: expanded,
        crc,
        data_offset: data,
    };
    z.expanded_total += expanded as u64;
    z.cursor = pos + 46 + nl + el + cl;
    z.seen += 1;
    MS_OK
}

#[no_mangle]
pub unsafe extern "C" fn ms_zip_extract(
    z_ptr: *const ms_zip,
    e_ptr: *const ms_zip_entry,
    dst_ptr: *mut u8,
    capacity: usize,
) -> ms_status {
    if z_ptr.is_null() || e_ptr.is_null() || dst_ptr.is_null() {
        return MS_INVALID;
    }
    let z = &*z_ptr;
    let e = &*e_ptr;
    if z.bytes.is_null() || !span(e.data_offset, e.compressed_size as usize, z.central_offset) {
        return MS_INVALID;
    }
    let uncompressed = e.uncompressed_size as usize;
    if uncompressed > capacity || e.uncompressed_size > z.limits.entry_bytes_limit {
        return MS_LIMIT;
    }
    let src = slice::from_raw_parts(z.bytes.add(e.data_offset), e.compressed_size as usize);
    let dst = slice::from_raw_parts_mut(dst_ptr, capacity);
    if e.method == 0 {
        if e.compressed_size != e.uncompressed_size {
            return MS_INVALID;
        }
        dst[..uncompressed].copy_from_slice(&src[..uncompressed]);
    } else if e.method == 8 {
        match inflate_exact(src, dst, -MAX_WBITS) {
            Ok(written) => {
                if written != uncompressed {
                    return MS_INTEGRITY;
                }
            }
            Err(status) => return status,
        }
    } else {
        return MS_UNSUPPORTED;
    }
    if crc32_ieee(&dst[..uncompressed]) == e.crc {
        MS_OK
    } else {
        MS_INTEGRITY
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_gzip_decode(
    src_ptr: *const u8,
    length: usize,
    dst_ptr: *mut u8,
    capacity: usize,
    written: *mut usize,
) -> ms_status {
    if src_ptr.is_null() || dst_ptr.is_null() || written.is_null() || capacity == 0 {
        return MS_LIMIT;
    }
    *written = 0;
    let src = slice::from_raw_parts(src_ptr, length);
    let dst = slice::from_raw_parts_mut(dst_ptr, capacity);
    match inflate_exact(src, dst, MAX_WBITS + 16) {
        Ok(n) => {
            *written = n;
            MS_OK
        }
        Err(status) => status,
    }
}

#[inline(always)]
fn read_varint(b: &[u8], offset: &mut usize) -> Option<u64> {
    let pos = *offset;
    if pos < b.len() {
        let first = b[pos];
        if first < 0x80 {
            *offset = pos + 1;
            return Some(first as u64);
        }
    }
    let mut value = 0u64;
    let mut cursor = pos;
    let mut i = 0u32;
    while i < 10 {
        if cursor >= b.len() {
            return None;
        }
        let byte = b[cursor];
        cursor += 1;
        if i == 9 && byte > 1 {
            return None;
        }
        value |= ((byte & 127) as u64) << (7 * i);
        if (byte & 128) == 0 {
            *offset = cursor;
            return Some(value);
        }
        i += 1;
    }
    None
}

#[no_mangle]
pub unsafe extern "C" fn ms_pb_next(
    b_ptr: *const u8,
    n: usize,
    offset_ptr: *mut usize,
    field_ptr: *mut ms_pb_field,
) -> ms_status {
    if b_ptr.is_null() || offset_ptr.is_null() || field_ptr.is_null() {
        return MS_INVALID;
    }
    let off = *offset_ptr;
    if off > n {
        return MS_INVALID;
    }
    if off == n {
        return MS_DONE;
    }
    let b = slice::from_raw_parts(b_ptr, n);
    let mut cursor = off;
    let tag = match read_varint(b, &mut cursor) {
        Some(v) => v,
        None => return MS_INVALID,
    };
    let field_num = tag >> 3;
    if field_num == 0 || field_num > 0x1fff_ffff {
        return MS_INVALID;
    }
    let wire_type = (tag & 7) as u32;
    let mut field = ms_pb_field {
        number: field_num as u32,
        wire_type,
        integer: 0,
        bytes: ptr::null(),
        length: 0,
    };
    match wire_type {
        0 => {
            field.integer = match read_varint(b, &mut cursor) {
                Some(v) => v,
                None => return MS_INVALID,
            };
        }
        1 | 5 => {
            let length = if wire_type == 1 { 8usize } else { 4usize };
            if !span(cursor, length, n) {
                return MS_INVALID;
            }
            field.bytes = b_ptr.add(cursor);
            field.length = length;
            cursor += length;
        }
        2 => {
            let len_u64 = match read_varint(b, &mut cursor) {
                Some(v) => v,
                None => return MS_INVALID,
            };
            if len_u64 > usize::MAX as u64 {
                return MS_INVALID;
            }
            let length = len_u64 as usize;
            if !span(cursor, length, n) {
                return MS_INVALID;
            }
            field.bytes = b_ptr.add(cursor);
            field.length = length;
            cursor += length;
        }
        _ => return MS_UNSUPPORTED,
    }
    *field_ptr = field;
    *offset_ptr = cursor;
    MS_OK
}

#[no_mangle]
pub extern "C" fn ms_status_message(s: ms_status) -> *const c_char {
    let msg: &'static [u8] = match s {
        MS_OK => b"ok\0",
        MS_INVALID => b"malformed data\0",
        MS_LIMIT => b"resource limit exceeded\0",
        MS_UNSUPPORTED => b"unsupported format\0",
        MS_INTEGRITY => b"integrity check failed\0",
        MS_MEMORY => b"allocation failed\0",
        MS_DONE => b"end\0",
        _ => b"unknown failure\0",
    };
    msg.as_ptr() as *const c_char
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn crc32_matches_standard_vector() {
        assert_eq!(crc32_ieee(b"123456789"), 0xCBF4_3926);
        assert_eq!(crc32_ieee(b""), 0);
        assert_eq!(crc32_ieee(b"MangaShelf Rust CRC check!"), crc32_slicing8(b"MangaShelf Rust CRC check!"));
    }
}
