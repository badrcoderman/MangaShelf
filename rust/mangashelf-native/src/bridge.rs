#![allow(non_camel_case_types)]
use core::ffi::{c_char, c_int, c_void, CStr};
use core::ptr;
use core::slice;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::Mutex;

pub const MS_BRIDGE_OK: c_int = 0;
pub const MS_BRIDGE_BUFFER_TOO_SMALL: c_int = 1;
pub const MS_BRIDGE_CLASS_NOT_FOUND: c_int = 2;
pub const MS_BRIDGE_METHOD_NOT_FOUND: c_int = 3;
pub const MS_BRIDGE_NOT_STARTED: c_int = 4;
pub const MS_BRIDGE_JAVA_EXCEPTION: c_int = 5;
pub const MS_BRIDGE_JNI_ERROR: c_int = 6;
pub const MS_BRIDGE_INVALID_ARG: c_int = 7;
pub const MS_BRIDGE_INVALID_RESPONSE: c_int = 8;
pub const MS_BRIDGE_MAX_RESPONSE_BYTES: usize = 16 * 1024 * 1024;

pub type ms_bridge_net_fn = Option<
    unsafe extern "C" fn(
        request_json_utf8: *const c_char,
        body_bytes: *const u8,
        body_len: usize,
        out_response_json_utf8: *mut *mut c_char,
        out_body_bytes: *mut *mut u8,
        out_body_len: *mut usize,
    ),
>;
pub type ms_bridge_free_fn = Option<unsafe extern "C" fn(buf: *mut u8, len: usize)>;
pub type ms_bridge_channel_fn =
    Option<unsafe extern "C" fn(topic_utf8: *const c_char, payload_utf8: *const c_char)>;
pub type ms_bridge_dispatch_fn = Option<
    unsafe extern "C" fn(
        action: *const c_char,
        payload_json: *const c_char,
        output: *mut c_char,
        capacity: usize,
        needed: *mut usize,
    ) -> c_int,
>;
pub type ms_bridge_owned_dispatch_fn = Option<
    unsafe extern "C" fn(
        action: *const c_char,
        payload_json: *const c_char,
        output: *mut *mut c_char,
        length: *mut usize,
    ) -> c_int,
>;

extern "C" {
    fn calloc(nmemb: usize, size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
}

static WRITE_LOCK: Mutex<()> = Mutex::new(());
static NET_HANDLER: AtomicUsize = AtomicUsize::new(0);
static FREE_FN: AtomicUsize = AtomicUsize::new(0);
static CHANNEL_HANDLER: AtomicUsize = AtomicUsize::new(0);
static DISPATCHER: AtomicUsize = AtomicUsize::new(0);
static OWNED_DISPATCHER: AtomicUsize = AtomicUsize::new(0);
static VM_AVAILABLE: AtomicBool = AtomicBool::new(false);

macro_rules! opt_to_usize {
    ($fn_type:ty, $val:expr) => {{
        let v: $fn_type = $val;
        unsafe { core::mem::transmute::<$fn_type, usize>(v) }
    }};
}

macro_rules! usize_to_opt {
    ($fn_type:ty, $raw:expr) => {{
        let r: usize = $raw;
        unsafe { core::mem::transmute::<usize, $fn_type>(r) }
    }};
}

#[no_mangle]
pub extern "C" fn ms_bridge_register_net(handler: ms_bridge_net_fn, free_fn: ms_bridge_free_fn) {
    let _g = WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    NET_HANDLER.store(opt_to_usize!(ms_bridge_net_fn, handler), Ordering::Release);
    FREE_FN.store(opt_to_usize!(ms_bridge_free_fn, free_fn), Ordering::Release);
}

#[no_mangle]
pub extern "C" fn ms_bridge_register_channel(handler: ms_bridge_channel_fn) {
    let _g = WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    CHANNEL_HANDLER.store(opt_to_usize!(ms_bridge_channel_fn, handler), Ordering::Release);
}

#[no_mangle]
pub extern "C" fn ms_bridge_register_dispatcher(dispatcher: ms_bridge_dispatch_fn) {
    ms_bridge_register_dispatchers(dispatcher, None);
}

#[no_mangle]
pub extern "C" fn ms_bridge_register_dispatchers(
    dispatcher: ms_bridge_dispatch_fn,
    owned: ms_bridge_owned_dispatch_fn,
) {
    let _g = WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let avail = dispatcher.is_some() || owned.is_some();
    if !avail {
        VM_AVAILABLE.store(false, Ordering::Release);
    }
    OWNED_DISPATCHER.store(opt_to_usize!(ms_bridge_owned_dispatch_fn, owned), Ordering::Release);
    DISPATCHER.store(opt_to_usize!(ms_bridge_dispatch_fn, dispatcher), Ordering::Release);
    VM_AVAILABLE.store(avail, Ordering::Release);
}

#[no_mangle]
pub extern "C" fn ms_bridge_is_vm_available() -> c_int {
    if VM_AVAILABLE.load(Ordering::Acquire) {
        1
    } else {
        0
    }
}

#[no_mangle]
pub extern "C" fn ms_bridge_set_vm_available(available: c_int) {
    let _g = WRITE_LOCK.lock().unwrap_or_else(|e| e.into_inner());
    let has_dispatcher =
        DISPATCHER.load(Ordering::Relaxed) != 0 || OWNED_DISPATCHER.load(Ordering::Relaxed) != 0;
    VM_AVAILABLE.store(available != 0 && has_dispatcher, Ordering::Release);
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_dispatch(
    action: *const c_char,
    payload_json: *const c_char,
    output: *mut c_char,
    capacity: usize,
    needed: *mut usize,
) -> c_int {
    if !needed.is_null() {
        *needed = 0;
    }
    if !output.is_null() && capacity > 0 {
        *output = 0;
    }
    if action.is_null() || payload_json.is_null() || (output.is_null() && capacity > 0) {
        return MS_BRIDGE_INVALID_ARG;
    }
    if !VM_AVAILABLE.load(Ordering::Acquire) {
        return MS_BRIDGE_NOT_STARTED;
    }
    let fn_ptr: ms_bridge_dispatch_fn = usize_to_opt!(ms_bridge_dispatch_fn, DISPATCHER.load(Ordering::Acquire));
    if let Some(f) = fn_ptr {
        f(action, payload_json, output, capacity, needed)
    } else {
        MS_BRIDGE_NOT_STARTED
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_dispatch_owned(
    action: *const c_char,
    payload_json: *const c_char,
    output: *mut *mut c_char,
    length: *mut usize,
) -> c_int {
    if !output.is_null() {
        *output = ptr::null_mut();
    }
    if !length.is_null() {
        *length = 0;
    }
    if action.is_null() || payload_json.is_null() || output.is_null() || length.is_null() {
        return MS_BRIDGE_INVALID_ARG;
    }
    if !VM_AVAILABLE.load(Ordering::Acquire) {
        return MS_BRIDGE_NOT_STARTED;
    }
    let owned: ms_bridge_owned_dispatch_fn =
        usize_to_opt!(ms_bridge_owned_dispatch_fn, OWNED_DISPATCHER.load(Ordering::Acquire));
    let fixed: ms_bridge_dispatch_fn =
        usize_to_opt!(ms_bridge_dispatch_fn, DISPATCHER.load(Ordering::Acquire));
    if owned.is_none() && fixed.is_none() {
        return MS_BRIDGE_NOT_STARTED;
    }

    let mut bytes: *mut c_char = ptr::null_mut();
    let mut count: usize = 0;
    let mut result: c_int;

    if let Some(owned_fn) = owned {
        result = owned_fn(action, payload_json, &mut bytes, &mut count);
        if result == MS_BRIDGE_OK {
            if count > MS_BRIDGE_MAX_RESPONSE_BYTES {
                result = MS_BRIDGE_BUFFER_TOO_SMALL;
            } else if bytes.is_null()
                || *bytes.add(count) != 0
                || slice::from_raw_parts(bytes as *const u8, count).contains(&0)
            {
                result = MS_BRIDGE_INVALID_RESPONSE;
            }
        }
    } else if let Some(fixed_fn) = fixed {
        const CAPACITY: usize = 16384;
        bytes = calloc(CAPACITY, 1) as *mut c_char;
        if bytes.is_null() {
            return MS_BRIDGE_JNI_ERROR;
        }
        let mut needed: usize = 0;
        result = fixed_fn(action, payload_json, bytes, CAPACITY, &mut needed);
        if result == MS_BRIDGE_OK {
            let buf_slice = slice::from_raw_parts(bytes as *const u8, CAPACITY);
            if needed > CAPACITY {
                result = MS_BRIDGE_INVALID_RESPONSE;
            } else if let Some(pos) = buf_slice.iter().position(|&b| b == 0) {
                count = pos;
            } else {
                result = MS_BRIDGE_INVALID_RESPONSE;
            }
        }
    } else {
        return MS_BRIDGE_NOT_STARTED;
    }

    if result != MS_BRIDGE_OK {
        free(bytes as *mut c_void);
        return result;
    }
    *output = bytes;
    *length = count;
    MS_BRIDGE_OK
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_free_string(output: *mut c_char) {
    free(output as *mut c_void);
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_invoke_net(
    req_json: *const c_char,
    req_body: *const u8,
    req_body_len: usize,
    out_resp_json: *mut *mut c_char,
    out_resp_body: *mut *mut u8,
    out_resp_body_len: *mut usize,
) {
    if !out_resp_json.is_null() {
        *out_resp_json = ptr::null_mut();
    }
    if !out_resp_body.is_null() {
        *out_resp_body = ptr::null_mut();
    }
    if !out_resp_body_len.is_null() {
        *out_resp_body_len = 0;
    }
    if req_json.is_null() || (req_body.is_null() && req_body_len > 0) {
        return;
    }
    let fn_ptr: ms_bridge_net_fn = usize_to_opt!(ms_bridge_net_fn, NET_HANDLER.load(Ordering::Acquire));
    if let Some(f) = fn_ptr {
        f(
            req_json,
            req_body,
            req_body_len,
            out_resp_json,
            out_resp_body,
            out_resp_body_len,
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_invoke_channel(topic: *const c_char, payload: *const c_char) {
    let fn_ptr: ms_bridge_channel_fn = usize_to_opt!(ms_bridge_channel_fn, CHANNEL_HANDLER.load(Ordering::Acquire));
    if let Some(f) = fn_ptr {
        if !topic.is_null() && !payload.is_null() {
            f(topic, payload);
        }
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_bridge_free_net_buffer(buf: *mut u8, len: usize) {
    if buf.is_null() {
        return;
    }
    let fn_ptr: ms_bridge_free_fn = usize_to_opt!(ms_bridge_free_fn, FREE_FN.load(Ordering::Acquire));
    if let Some(f) = fn_ptr {
        f(buf, len);
    } else {
        free(buf as *mut c_void);
    }
}

pub(crate) fn _unused_cstr_check(_s: &CStr) {}
