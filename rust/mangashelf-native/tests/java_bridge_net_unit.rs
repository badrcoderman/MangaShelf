use core::ffi::{c_char, c_void, CStr};
use core::ptr;
use core::sync::atomic::{AtomicI32, Ordering};
use mangashelf_native::bridge::*;
use mangashelf_native::java_bridge::*;
use mangashelf_native::java_runtime::*;
use mangashelf_native::jni_sys::*;
use std::sync::Mutex;

extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
}

static FREE_CALLS: AtomicI32 = AtomicI32::new(0);
static REGISTER_NATIVES_CALLS: AtomicI32 = AtomicI32::new(0);
static LAST_TOPIC: Mutex<String> = Mutex::new(String::new());
static LAST_PAYLOAD: Mutex<String> = Mutex::new(String::new());

unsafe extern "C" fn host_net(
    req_json: *const c_char,
    body: *const u8,
    body_len: usize,
    out_resp_json: *mut *mut c_char,
    out_body: *mut *mut u8,
    out_body_len: *mut usize,
) {
    assert!(!req_json.is_null());
    assert_eq!(
        CStr::from_ptr(req_json).to_str().unwrap(),
        "{\"url\":\"https://example.org\"}"
    );
    assert_eq!(body_len, 3);
    assert_eq!(core::slice::from_raw_parts(body, 3), b"abc");

    let meta = b"{\"code\":200,\"message\":\"OK\"}\0";
    let meta_ptr = malloc(meta.len()) as *mut u8;
    ptr::copy_nonoverlapping(meta.as_ptr(), meta_ptr, meta.len());
    *out_resp_json = meta_ptr as *mut c_char;

    let body_ptr = malloc(4) as *mut u8;
    ptr::copy_nonoverlapping(b"pong".as_ptr(), body_ptr, 4);
    *out_body = body_ptr;
    *out_body_len = 4;
}

unsafe extern "C" fn host_free(buf: *mut u8, _len: usize) {
    FREE_CALLS.fetch_add(1, Ordering::SeqCst);
    free(buf as *mut c_void);
}

unsafe extern "C" fn host_channel(topic: *const c_char, payload: *const c_char) {
    *LAST_TOPIC.lock().unwrap() = CStr::from_ptr(topic).to_string_lossy().into_owned();
    *LAST_PAYLOAD.lock().unwrap() = CStr::from_ptr(payload).to_string_lossy().into_owned();
}

unsafe extern "C" fn fake_find_class(_env: *mut JNIEnv, _name: *const c_char) -> jclass {
    0x10 as jclass
}
unsafe extern "C" fn fake_get_static_method(
    _env: *mut JNIEnv,
    _cls: jclass,
    _name: *const c_char,
    _sig: *const c_char,
) -> jmethodID {
    0x20 as jmethodID
}
unsafe extern "C" fn fake_exception_check(_env: *mut JNIEnv) -> jboolean {
    JNI_FALSE
}
unsafe extern "C" fn fake_push_local_frame(_env: *mut JNIEnv, _cap: jint) -> jint {
    JNI_OK
}
unsafe extern "C" fn fake_pop_local_frame(_env: *mut JNIEnv, res: jobject) -> jobject {
    res
}
unsafe extern "C" fn fake_delete_local_ref(_env: *mut JNIEnv, _obj: jobject) {}
unsafe extern "C" fn fake_register_natives(
    _env: *mut JNIEnv,
    _cls: jclass,
    methods: *const JNINativeMethod,
    n_methods: jint,
) -> jint {
    if n_methods > 0 && !methods.is_null() {
        let name = CStr::from_ptr((*methods).name).to_str().unwrap_or("");
        assert_eq!(name, "call_utf8");
        assert!(!(*methods).fnPtr.is_null());
        REGISTER_NATIVES_CALLS.fetch_add(1, Ordering::SeqCst);
    }
    JNI_OK
}
unsafe extern "C" fn fake_get_env(
    _vm: *mut JavaVM,
    penv: *mut *mut c_void,
    _ver: jint,
) -> jint {
    static mut TABLE: JNINativeInterface_ = unsafe { core::mem::zeroed() };
    static mut ENV_PTR: *const JNINativeInterface_ = ptr::null();
    TABLE.FindClass = Some(fake_find_class);
    TABLE.DeleteLocalRef = Some(fake_delete_local_ref);
    TABLE.GetStaticMethodID = Some(fake_get_static_method);
    TABLE.ExceptionCheck = Some(fake_exception_check);
    TABLE.PushLocalFrame = Some(fake_push_local_frame);
    TABLE.PopLocalFrame = Some(fake_pop_local_frame);
    TABLE.RegisterNatives = Some(fake_register_natives);
    ENV_PTR = ptr::addr_of!(TABLE);
    *penv = ptr::addr_of_mut!(ENV_PTR) as *mut c_void;
    JNI_OK
}
unsafe extern "C" fn fake_detach(_vm: *mut JavaVM) -> jint {
    JNI_OK
}
unsafe extern "C" fn fake_create_vm(
    vm_out: *mut *mut JavaVM,
    env_out: *mut *mut c_void,
    _args: *mut c_void,
) -> jint {
    static mut INVOKE: JNIInvokeInterface_ = JNIInvokeInterface_ {
        reserved0: ptr::null_mut(),
        reserved1: ptr::null_mut(),
        reserved2: ptr::null_mut(),
        DestroyJavaVM: None,
        AttachCurrentThread: None,
        DetachCurrentThread: Some(fake_detach),
        GetEnv: Some(fake_get_env),
        AttachCurrentThreadAsDaemon: None,
    };
    static mut VM_PTR: *const JNIInvokeInterface_ = ptr::null();
    VM_PTR = ptr::addr_of!(INVOKE);
    *vm_out = ptr::addr_of_mut!(VM_PTR) as *mut JavaVM;
    fake_get_env(*vm_out, env_out, JNI_VERSION_1_8);
    JNI_OK
}

#[test]
fn test_java_bridge_nativenet_and_channel_wiring() {
    static mut CAPTURED_NET: ms_native_net_fn = None;
    static mut CAPTURED_FREE: ms_buffer_free_fn = None;
    static mut CAPTURED_CHANNEL: ms_native_channel_fn = None;

    unsafe {
        ms_bridge_register_net(Some(host_net), Some(host_free));
        ms_bridge_register_channel(Some(host_channel));
        let start_rc = ms_java_start_config(
            Some(fake_create_vm),
            b"main.jar\0".as_ptr() as *const c_char,
            b"/tmp\0".as_ptr() as *const c_char,
            ptr::null(),
            ptr::null(),
        );
        assert!(start_rc == MS_JAVA_OK || start_rc == MS_JAVA_ALREADY_STARTED);
        assert_eq!(REGISTER_NATIVES_CALLS.load(Ordering::SeqCst), 2);
        assert_eq!(
            ms_java_bridge_install(
                b"mangashelf/host/SourceRuntime\0".as_ptr() as *const c_char,
                b"dispatch\0".as_ptr() as *const c_char,
            ),
            MS_BRIDGE_OK
        );
        assert_eq!(ms_bridge_is_vm_available(), 1);

        // Exercise actual bridge net/channel through ms_bridge_* -> bridge_* wiring
        let req = b"{\"url\":\"https://example.org\"}\0";
        let req_body = b"abc";
        let mut resp_json: *mut c_char = ptr::null_mut();
        let mut resp_body: *mut u8 = ptr::null_mut();
        let mut resp_body_len: usize = 0;
        ms_bridge_invoke_net(
            req.as_ptr() as *const c_char,
            req_body.as_ptr(),
            req_body.len(),
            &mut resp_json,
            &mut resp_body,
            &mut resp_body_len,
        );
        assert_eq!(
            CStr::from_ptr(resp_json).to_str().unwrap(),
            "{\"code\":200,\"message\":\"OK\"}"
        );
        assert_eq!(resp_body_len, 4);
        assert_eq!(core::slice::from_raw_parts(resp_body, 4), b"pong");
        ms_bridge_free_net_buffer(resp_json as *mut u8, 0);
        ms_bridge_free_net_buffer(resp_body, resp_body_len);
        assert_eq!(FREE_CALLS.load(Ordering::SeqCst), 2);

        ms_bridge_invoke_channel(
            b"sync/event\0".as_ptr() as *const c_char,
            b"{\"ok\":1}\0".as_ptr() as *const c_char,
        );
        assert_eq!(LAST_TOPIC.lock().unwrap().as_str(), "sync/event");
        assert_eq!(LAST_PAYLOAD.lock().unwrap().as_str(), "{\"ok\":1}");

        ms_java_bridge_uninstall();
        assert_eq!(ms_bridge_is_vm_available(), 0);
        let _ = (ptr::addr_of!(CAPTURED_NET), ptr::addr_of!(CAPTURED_FREE), ptr::addr_of!(CAPTURED_CHANNEL));
    }
}
