use crate::bridge::{
    ms_bridge_free_net_buffer, ms_bridge_invoke_channel, ms_bridge_invoke_net,
    ms_bridge_register_dispatcher, ms_bridge_register_dispatchers, ms_bridge_set_vm_available,
    MS_BRIDGE_BUFFER_TOO_SMALL, MS_BRIDGE_CLASS_NOT_FOUND, MS_BRIDGE_INVALID_ARG,
    MS_BRIDGE_JAVA_EXCEPTION, MS_BRIDGE_JNI_ERROR, MS_BRIDGE_METHOD_NOT_FOUND,
    MS_BRIDGE_NOT_STARTED, MS_BRIDGE_OK,
};
use crate::java_runtime::{
    ms_java_call_string2_owned, ms_java_check_string2, ms_java_free_string,
    ms_java_register_native_channel, ms_java_register_native_net, MS_JAVA_ARGUMENT,
    MS_JAVA_BUFFER, MS_JAVA_CLASS_NOT_FOUND, MS_JAVA_EXCEPTION, MS_JAVA_LIMIT,
    MS_JAVA_METHOD_NOT_FOUND, MS_JAVA_NET_MAX_METADATA, MS_JAVA_NET_MAX_REQUEST_BODY,
    MS_JAVA_NET_MAX_RESPONSE_BODY, MS_JAVA_NOT_STARTED, MS_JAVA_OK, MS_JAVA_MAX_STRING_BYTES,
};
use core::ffi::{c_char, c_int, c_void, CStr};
use core::ptr;
use core::slice;
use std::sync::RwLock;

const CLASS_CAPACITY: usize = 1024;
const METHOD_CAPACITY: usize = 128;
const MAX_CHANNEL_TOPIC: usize = 4096;
const MAX_CHANNEL_CONTENT: usize = 1024 * 1024;

extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
}

#[derive(Clone)]
struct AdapterState {
    installed_class: Vec<u8>,  // includes trailing NUL
    installed_method: Vec<u8>, // includes trailing NUL
    installed: bool,
    active: bool,
}

static ADAPTER_STATE: RwLock<AdapterState> = RwLock::new(AdapterState {
    installed_class: Vec::new(),
    installed_method: Vec::new(),
    installed: false,
    active: false,
});

unsafe extern "C" fn bridge_buffer_free(buffer: *mut c_void) {
    ms_bridge_free_net_buffer(buffer as *mut u8, 0);
}

unsafe extern "C" fn bridge_native_net(
    req_json: *const c_void,
    req_json_len: usize,
    req_body: *const c_void,
    req_body_len: usize,
    resp_meta: *mut *mut c_void,
    resp_meta_len: *mut usize,
    resp_body: *mut *mut c_void,
    resp_body_len: *mut usize,
) -> c_int {
    if !resp_meta.is_null() {
        *resp_meta = ptr::null_mut();
    }
    if !resp_meta_len.is_null() {
        *resp_meta_len = 0;
    }
    if !resp_body.is_null() {
        *resp_body = ptr::null_mut();
    }
    if !resp_body_len.is_null() {
        *resp_body_len = 0;
    }
    if req_json.is_null()
        || req_json_len == 0
        || req_json_len > MS_JAVA_NET_MAX_METADATA
        || (req_body_len > 0 && req_body.is_null())
        || req_body_len > MS_JAVA_NET_MAX_REQUEST_BODY
        || resp_meta.is_null()
        || resp_meta_len.is_null()
        || resp_body.is_null()
        || resp_body_len.is_null()
    {
        return -1;
    }
    let json_slice = slice::from_raw_parts(req_json as *const u8, req_json_len);
    if json_slice.contains(&0) {
        return -1;
    }
    let mut json_cstr = Vec::with_capacity(req_json_len + 1);
    json_cstr.extend_from_slice(json_slice);
    json_cstr.push(0);

    let mut out_meta: *mut c_char = ptr::null_mut();
    let mut out_body: *mut u8 = ptr::null_mut();
    let mut out_body_len: usize = 0;
    ms_bridge_invoke_net(
        json_cstr.as_ptr() as *const c_char,
        req_body as *const u8,
        req_body_len,
        &mut out_meta,
        &mut out_body,
        &mut out_body_len,
    );

    if out_meta.is_null() {
        if !out_body.is_null() {
            ms_bridge_free_net_buffer(out_body, out_body_len);
        }
        return -1;
    }
    let meta_len = CStr::from_ptr(out_meta).to_bytes().len();
    if meta_len == 0
        || meta_len > MS_JAVA_NET_MAX_METADATA
        || out_body_len > MS_JAVA_NET_MAX_RESPONSE_BODY
        || (out_body_len > 0 && out_body.is_null())
    {
        ms_bridge_free_net_buffer(out_meta as *mut u8, meta_len);
        if !out_body.is_null() {
            ms_bridge_free_net_buffer(out_body, out_body_len);
        }
        return -1;
    }
    *resp_meta = out_meta as *mut c_void;
    *resp_meta_len = meta_len;
    *resp_body = out_body as *mut c_void;
    *resp_body_len = out_body_len;
    0
}

unsafe extern "C" fn bridge_native_channel(
    topic: *const c_char,
    topic_len: usize,
    content: *const c_char,
    content_len: usize,
) {
    if topic.is_null()
        || content.is_null()
        || topic_len == 0
        || topic_len > MAX_CHANNEL_TOPIC
        || content_len > MAX_CHANNEL_CONTENT
    {
        return;
    }
    let topic_slice = slice::from_raw_parts(topic as *const u8, topic_len);
    let content_slice = slice::from_raw_parts(content as *const u8, content_len);
    if topic_slice.contains(&0) || content_slice.contains(&0) {
        return;
    }
    let mut topic_cstr = Vec::with_capacity(topic_len + 1);
    topic_cstr.extend_from_slice(topic_slice);
    topic_cstr.push(0);

    let mut content_cstr = Vec::with_capacity(content_len + 1);
    content_cstr.extend_from_slice(content_slice);
    content_cstr.push(0);

    ms_bridge_invoke_channel(
        topic_cstr.as_ptr() as *const c_char,
        content_cstr.as_ptr() as *const c_char,
    );
}

fn bridge_status(status: c_int) -> c_int {
    match status {
        MS_JAVA_OK => MS_BRIDGE_OK,
        MS_JAVA_ARGUMENT => MS_BRIDGE_INVALID_ARG,
        MS_JAVA_NOT_STARTED => MS_BRIDGE_NOT_STARTED,
        MS_JAVA_CLASS_NOT_FOUND => MS_BRIDGE_CLASS_NOT_FOUND,
        MS_JAVA_METHOD_NOT_FOUND => MS_BRIDGE_METHOD_NOT_FOUND,
        MS_JAVA_EXCEPTION => MS_BRIDGE_JAVA_EXCEPTION,
        MS_JAVA_BUFFER | MS_JAVA_LIMIT => MS_BRIDGE_BUFFER_TOO_SMALL,
        _ => MS_BRIDGE_JNI_ERROR,
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_bridge_dispatch_owned(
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
    let (class_cstr, method_cstr) = {
        let g = ADAPTER_STATE.read().unwrap_or_else(|e| e.into_inner());
        if !(g.installed && g.active) {
            return MS_BRIDGE_NOT_STARTED;
        }
        (g.installed_class.clone(), g.installed_method.clone())
    };
    let result = bridge_status(ms_java_call_string2_owned(
        class_cstr.as_ptr() as *const c_char,
        method_cstr.as_ptr() as *const c_char,
        action,
        payload_json,
        MS_JAVA_MAX_STRING_BYTES,
        output,
        length,
    ));
    if result == MS_BRIDGE_OK && !(*output).is_null() {
        let bytes = slice::from_raw_parts(*output as *const u8, *length);
        if bytes.contains(&0) {
            ms_java_free_string(*output);
            *output = ptr::null_mut();
            *length = 0;
            return MS_BRIDGE_JNI_ERROR;
        }
    }
    result
}

unsafe extern "C" fn dispatch_fixed(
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
    if (output.is_null() && capacity > 0) || action.is_null() || payload_json.is_null() {
        return MS_BRIDGE_INVALID_ARG;
    }
    let mut owned: *mut c_char = ptr::null_mut();
    let mut length: usize = 0;
    let mut result = ms_java_bridge_dispatch_owned(action, payload_json, &mut owned, &mut length);
    if result != MS_BRIDGE_OK {
        return result;
    }
    if !needed.is_null() {
        *needed = length;
    }
    if length >= capacity {
        result = MS_BRIDGE_BUFFER_TOO_SMALL;
    } else {
        ptr::copy_nonoverlapping(owned, output, length + 1);
    }
    ms_java_free_string(owned);
    result
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_bridge_install(
    class_name: *const c_char,
    method_name: *const c_char,
) -> c_int {
    if class_name.is_null() || *class_name == 0 || method_name.is_null() || *method_name == 0 {
        return MS_BRIDGE_INVALID_ARG;
    }
    let class_bytes = CStr::from_ptr(class_name).to_bytes_with_nul();
    let method_bytes = CStr::from_ptr(method_name).to_bytes_with_nul();
    if class_bytes.len() > CLASS_CAPACITY || method_bytes.len() > METHOD_CAPACITY {
        return MS_BRIDGE_INVALID_ARG;
    }
    let result = bridge_status(ms_java_check_string2(class_name, method_name));
    if result != MS_BRIDGE_OK {
        return result;
    }
    {
        let mut g = ADAPTER_STATE.write().unwrap_or_else(|e| e.into_inner());
        g.installed_class = class_bytes.to_vec();
        g.installed_method = method_bytes.to_vec();
        g.installed = true;
        g.active = true;
    }
    ms_java_register_native_net(Some(bridge_native_net), Some(bridge_buffer_free));
    ms_java_register_native_channel(Some(bridge_native_channel));
    ms_bridge_register_dispatchers(Some(dispatch_fixed), Some(ms_java_bridge_dispatch_owned));
    MS_BRIDGE_OK
}

#[no_mangle]
pub extern "C" fn ms_java_bridge_set_active(enabled: c_int) {
    let active_now = {
        let mut g = ADAPTER_STATE.write().unwrap_or_else(|e| e.into_inner());
        g.active = g.installed && enabled != 0;
        g.active
    };
    ms_bridge_set_vm_available(if active_now { 1 } else { 0 });
}

#[no_mangle]
pub extern "C" fn ms_java_bridge_uninstall() {
    {
        let mut g = ADAPTER_STATE.write().unwrap_or_else(|e| e.into_inner());
        g.installed = false;
        g.active = false;
        g.installed_class.clear();
        g.installed_method.clear();
    }
    ms_java_register_native_net(None, None);
    ms_java_register_native_channel(None);
    ms_bridge_register_dispatcher(None);
}

#[cfg(test)]
pub(crate) unsafe fn _install_mock_adapter_for_test(
    class_name: *const c_char,
    method_name: *const c_char,
) {
    let class_bytes = CStr::from_ptr(class_name).to_bytes_with_nul();
    let method_bytes = CStr::from_ptr(method_name).to_bytes_with_nul();
    {
        let mut g = ADAPTER_STATE.write().unwrap_or_else(|e| e.into_inner());
        g.installed_class = class_bytes.to_vec();
        g.installed_method = method_bytes.to_vec();
        g.installed = true;
        g.active = true;
    }
    ms_java_register_native_net(Some(bridge_native_net), Some(bridge_buffer_free));
    ms_java_register_native_channel(Some(bridge_native_channel));
    ms_bridge_register_dispatchers(Some(dispatch_fixed), Some(ms_java_bridge_dispatch_owned));
}

#[cfg(test)]
pub(crate) unsafe fn _test_bridge_native_net(
    req_json: *const c_void,
    req_json_len: usize,
    req_body: *const c_void,
    req_body_len: usize,
    resp_meta: *mut *mut c_void,
    resp_meta_len: *mut usize,
    resp_body: *mut *mut c_void,
    resp_body_len: *mut usize,
) -> c_int {
    bridge_native_net(
        req_json,
        req_json_len,
        req_body,
        req_body_len,
        resp_meta,
        resp_meta_len,
        resp_body,
        resp_body_len,
    )
}

#[cfg(test)]
pub(crate) unsafe fn _test_bridge_buffer_free(buf: *mut c_void) {
    bridge_buffer_free(buf);
}

#[cfg(test)]
pub(crate) unsafe fn _test_bridge_native_channel(
    topic: *const c_char,
    topic_len: usize,
    content: *const c_char,
    content_len: usize,
) {
    bridge_native_channel(topic, topic_len, content, content_len);
}

#[allow(dead_code)]
fn _keep_alloc_symbols() {
    let _ = malloc as unsafe extern "C" fn(usize) -> *mut c_void;
    let _ = free as unsafe extern "C" fn(*mut c_void);
}
