#![allow(non_camel_case_types)]
use crate::jni_sys::*;
use core::ffi::{c_char, c_int, c_void, CStr};
use core::ptr;
use std::sync::{Mutex, RwLock};

pub const MS_JAVA_OK: c_int = 0;
pub const MS_JAVA_ARGUMENT: c_int = 1;
pub const MS_JAVA_MEMORY: c_int = 2;
pub const MS_JAVA_START_FAILED: c_int = 3;
pub const MS_JAVA_NOT_STARTED: c_int = 4;
pub const MS_JAVA_EXCEPTION: c_int = 5;
pub const MS_JAVA_BUFFER: c_int = 6;
pub const MS_JAVA_THREAD: c_int = 7;
pub const MS_JAVA_ALREADY_STARTED: c_int = 8;
pub const MS_JAVA_CLASS_NOT_FOUND: c_int = 9;
pub const MS_JAVA_METHOD_NOT_FOUND: c_int = 10;
pub const MS_JAVA_LIMIT: c_int = 11;

pub const MS_JAVA_MAX_STRING_BYTES: usize = 16 * 1024 * 1024;
pub const MS_JAVA_NET_MAX_METADATA: usize = 256 * 1024;
pub const MS_JAVA_NET_MAX_REQUEST_BODY: usize = 32 * 1024 * 1024;
pub const MS_JAVA_NET_MAX_RESPONSE_BODY: usize = 64 * 1024 * 1024;

pub type ms_native_net_fn = Option<
    unsafe extern "C" fn(
        req_json: *const c_void,
        req_json_len: usize,
        req_body: *const c_void,
        req_body_len: usize,
        resp_meta: *mut *mut c_void,
        resp_meta_len: *mut usize,
        resp_body: *mut *mut c_void,
        resp_body_len: *mut usize,
    ) -> c_int,
>;
pub type ms_buffer_free_fn = Option<unsafe extern "C" fn(buffer: *mut c_void)>;
pub type ms_native_channel_fn = Option<
    unsafe extern "C" fn(topic: *const c_char, topic_len: usize, content: *const c_char, content_len: usize),
>;

extern "C" {
    fn malloc(size: usize) -> *mut c_void;
    fn free(ptr: *mut c_void);
}

#[derive(Copy, Clone)]
struct RuntimeState {
    vm: usize, // *mut JavaVM stored as usize so Send/Sync is safe across threads
    start_attempted: bool,
}

static RUNTIME_STATE: Mutex<RuntimeState> = Mutex::new(RuntimeState {
    vm: 0,
    start_attempted: false,
});

#[derive(Copy, Clone)]
struct NetCallbacks {
    net_fn: ms_native_net_fn,
    free_fn: ms_buffer_free_fn,
}

static NET_CALLBACKS: RwLock<NetCallbacks> = RwLock::new(NetCallbacks {
    net_fn: None,
    free_fn: None,
});

static CHANNEL_CALLBACK: RwLock<ms_native_channel_fn> = RwLock::new(None);

fn make_option_cstr(prefix: &[u8], value: *const c_char) -> Option<Vec<u8>> {
    let val_bytes = unsafe { CStr::from_ptr(value) }.to_bytes();
    if val_bytes.len() > 1024 * 1024 {
        return None;
    }
    let mut buf = Vec::with_capacity(prefix.len() + val_bytes.len() + 1);
    buf.extend_from_slice(prefix);
    buf.extend_from_slice(val_bytes);
    buf.push(0);
    Some(buf)
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_start(
    create_vm: ms_create_vm_fn,
    classpath: *const c_char,
    java_home: *const c_char,
) -> c_int {
    ms_java_start_config(create_vm, classpath, java_home, ptr::null(), ptr::null())
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_start_config(
    create_vm: ms_create_vm_fn,
    classpath: *const c_char,
    java_home: *const c_char,
    tmp_dir: *const c_char,
    library_path: *const c_char,
) -> c_int {
    let create_fn = match create_vm {
        Some(f) => f,
        None => return MS_JAVA_ARGUMENT,
    };
    if classpath.is_null()
        || *classpath == 0
        || java_home.is_null()
        || *java_home == 0
        || (!tmp_dir.is_null() && *tmp_dir == 0)
    {
        return MS_JAVA_ARGUMENT;
    }

    let mut cp = match make_option_cstr(b"-Djava.class.path=", classpath) {
        Some(v) => v,
        None => return MS_JAVA_MEMORY,
    };
    let mut home = match make_option_cstr(b"-Djava.home=", java_home) {
        Some(v) => v,
        None => return MS_JAVA_MEMORY,
    };
    let mut temporary = if !tmp_dir.is_null() {
        match make_option_cstr(b"-Djava.io.tmpdir=", tmp_dir) {
            Some(v) => Some(v),
            None => return MS_JAVA_MEMORY,
        }
    } else {
        None
    };
    let mut libraries = if !library_path.is_null() {
        match make_option_cstr(b"-Djava.library.path=", library_path) {
            Some(v) => Some(v),
            None => return MS_JAVA_MEMORY,
        }
    } else {
        None
    };

    let mut guard = RUNTIME_STATE.lock().unwrap_or_else(|e| e.into_inner());
    if guard.start_attempted {
        return MS_JAVA_ALREADY_STARTED;
    }
    guard.start_attempted = true;

    let mut options: [JavaVMOption; 7] = [
        JavaVMOption {
            optionString: b"-Xint\0".as_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: b"-Xms32M\0".as_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: b"-Xmx256M\0".as_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: cp.as_mut_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: home.as_mut_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: ptr::null_mut(),
            extraInfo: ptr::null_mut(),
        },
        JavaVMOption {
            optionString: ptr::null_mut(),
            extraInfo: ptr::null_mut(),
        },
    ];
    let mut count: jint = 5;
    if let Some(ref mut t) = temporary {
        options[count as usize] = JavaVMOption {
            optionString: t.as_mut_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        };
        count += 1;
    }
    if let Some(ref mut l) = libraries {
        options[count as usize] = JavaVMOption {
            optionString: l.as_mut_ptr() as *mut c_char,
            extraInfo: ptr::null_mut(),
        };
        count += 1;
    }

    let mut args = JavaVMInitArgs {
        version: JNI_VERSION_1_8,
        nOptions: count,
        options: options.as_mut_ptr(),
        ignoreUnrecognized: JNI_FALSE,
    };
    let mut env: *mut c_void = ptr::null_mut();
    let mut created: *mut JavaVM = ptr::null_mut();
    let status = create_fn(&mut created, &mut env, (&mut args as *mut JavaVMInitArgs).cast());
    let mut registered = false;
    if status == JNI_OK && !created.is_null() && !env.is_null() {
        registered = register_builtin_natives(env as *mut JNIEnv);
        if registered {
            guard.vm = created as usize;
        }
    }
    let mut result = if registered && guard.vm != 0 {
        MS_JAVA_OK
    } else {
        MS_JAVA_START_FAILED
    };
    if status == JNI_OK && !created.is_null() {
        if let Some(detach) = (*(*created)).DetachCurrentThread {
            if detach(created) != JNI_OK && result == MS_JAVA_OK {
                result = MS_JAVA_THREAD;
            }
        }
    }
    result
}

unsafe fn register_one_native(
    env: *mut JNIEnv,
    f: &JNINativeInterface_,
    register_fn: unsafe extern "C" fn(*mut JNIEnv, jclass, *const JNINativeMethod, jint) -> jint,
    class_name: &[u8],
    method_name: &[u8],
    signature: &[u8],
    fn_ptr: *mut c_void,
) -> bool {
    let Some(find_class) = f.FindClass else {
        return true;
    };
    let cls = find_class(env, class_name.as_ptr() as *const c_char);
    if cls.is_null() {
        if let Some(exc_check) = f.ExceptionCheck {
            if exc_check(env) != 0 {
                if let Some(exc_clear) = f.ExceptionClear {
                    exc_clear(env);
                }
            }
        }
        return true;
    }
    let method = JNINativeMethod {
        name: method_name.as_ptr() as *mut c_char,
        signature: signature.as_ptr() as *mut c_char,
        fnPtr: fn_ptr,
    };
    let rc = register_fn(env, cls, &method, 1);
    let mut has_exc = false;
    if let Some(exc_check) = f.ExceptionCheck {
        if exc_check(env) != 0 {
            has_exc = true;
            if let Some(exc_clear) = f.ExceptionClear {
                exc_clear(env);
            }
        }
    }
    if let Some(del_ref) = f.DeleteLocalRef {
        del_ref(env, cls);
    }
    rc == JNI_OK && !has_exc
}

unsafe fn register_builtin_natives(env: *mut JNIEnv) -> bool {
    let f = jni_fn(env);
    let Some(register_fn) = f.RegisterNatives else {
        return true;
    };
    register_one_native(
        env,
        f,
        register_fn,
        b"org/tachiyomi/NativeNet\0",
        b"call_utf8\0",
        b"([BLjava/lang/Object;)[[B\0",
        Java_org_tachiyomi_NativeNet_call_1utf8 as *mut c_void,
    ) && register_one_native(
        env,
        f,
        register_fn,
        b"org/tachiyomi/NativeChannel\0",
        b"call_utf8\0",
        b"([B[B)V\0",
        Java_org_tachiyomi_NativeChannel_call_1utf8 as *mut c_void,
    )
}

#[no_mangle]
pub extern "C" fn ms_java_is_started() -> c_int {
    let guard = RUNTIME_STATE.lock().unwrap_or_else(|e| e.into_inner());
    if guard.vm != 0 {
        1
    } else {
        0
    }
}

#[inline(always)]
unsafe fn jni_fn(env: *mut JNIEnv) -> &'static JNINativeInterface_ {
    &*(*env)
}

unsafe fn from_utf8(env: *mut JNIEnv, text: *const c_char) -> jstring {
    let bytes = CStr::from_ptr(text).to_bytes();
    if bytes.len() > 1024 * 1024 {
        return ptr::null_mut();
    }
    let f = jni_fn(env);
    let string_cls = (f.FindClass.unwrap())(env, b"java/lang/String\0".as_ptr() as *const c_char);
    if string_cls.is_null() {
        return ptr::null_mut();
    }
    let ctor = (f.GetMethodID.unwrap())(
        env,
        string_cls,
        b"<init>\0".as_ptr() as *const c_char,
        b"([BLjava/lang/String;)V\0".as_ptr() as *const c_char,
    );
    if ctor.is_null() {
        return ptr::null_mut();
    }
    let arr = (f.NewByteArray.unwrap())(env, bytes.len() as jsize);
    if arr.is_null() {
        return ptr::null_mut();
    }
    (f.SetByteArrayRegion.unwrap())(env, arr, 0, bytes.len() as jsize, bytes.as_ptr() as *const jbyte);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        return ptr::null_mut();
    }
    let charset = (f.NewStringUTF.unwrap())(env, b"UTF-8\0".as_ptr() as *const c_char);
    if charset.is_null() {
        return ptr::null_mut();
    }
    let args = [jvalue { l: arr }, jvalue { l: charset }];
    (f.NewObjectA.unwrap())(env, string_cls, ctor, args.as_ptr())
}

unsafe fn lookup_failure(env: *mut JNIEnv, expected_name: &[u8], missing_status: c_int) -> c_int {
    let f = jni_fn(env);
    let exc = (f.ExceptionOccurred.unwrap())(env);
    if exc.is_null() {
        return MS_JAVA_EXCEPTION;
    }
    (f.ExceptionClear.unwrap())(env);
    let expected = (f.FindClass.unwrap())(env, expected_name.as_ptr() as *const c_char);
    if expected.is_null() {
        return MS_JAVA_EXCEPTION;
    }
    let status = if (f.IsInstanceOf.unwrap())(env, exc, expected) != 0 {
        missing_status
    } else {
        MS_JAVA_EXCEPTION
    };
    (f.DeleteLocalRef.unwrap())(env, expected);
    (f.DeleteLocalRef.unwrap())(env, exc);
    status
}

unsafe fn string2_call(
    class_name: *const c_char,
    method_name: *const c_char,
    first: *const c_char,
    second: *const c_char,
    mode: c_int,
    output: *mut c_char,
    capacity: usize,
    needed: *mut usize,
    maximum_bytes: usize,
    owned: *mut *mut c_char,
    owned_length: *mut usize,
) -> c_int {
    let vm_raw = {
        let guard = RUNTIME_STATE.lock().unwrap_or_else(|e| e.into_inner());
        guard.vm
    };
    if vm_raw == 0 {
        return MS_JAVA_NOT_STARTED;
    }
    let vm = vm_raw as *mut JavaVM;
    let invoke = &*(*vm);
    let mut env_ptr: *mut c_void = ptr::null_mut();
    let state = (invoke.GetEnv.unwrap())(vm, &mut env_ptr, JNI_VERSION_1_8);
    let mut attached = false;
    if state == JNI_EDETACHED {
        if (invoke.AttachCurrentThread.unwrap())(vm, &mut env_ptr, ptr::null_mut()) != JNI_OK {
            return MS_JAVA_THREAD;
        }
        attached = true;
    } else if state != JNI_OK {
        return MS_JAVA_THREAD;
    }

    let env = env_ptr as *mut JNIEnv;
    let f = jni_fn(env);
    let mut result = MS_JAVA_EXCEPTION;
    let preserve_exception = (f.ExceptionCheck.unwrap())(env) != 0;
    let mut allocation: *mut c_char = ptr::null_mut();

    'done: {
        if preserve_exception {
            break 'done;
        }
        if (f.PushLocalFrame.unwrap())(env, 32) != JNI_OK {
            break 'done;
        }
        'pop: {
            let ty = (f.FindClass.unwrap())(env, class_name);
            if ty.is_null() {
                result = lookup_failure(env, b"java/lang/NoClassDefFoundError\0", MS_JAVA_CLASS_NOT_FOUND);
                break 'pop;
            }
            let method = (f.GetStaticMethodID.unwrap())(
                env,
                ty,
                method_name,
                b"(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;\0".as_ptr() as *const c_char,
            );
            if method.is_null() {
                result = lookup_failure(env, b"java/lang/NoSuchMethodError\0", MS_JAVA_METHOD_NOT_FOUND);
                break 'pop;
            }
            if mode == 0 {
                result = MS_JAVA_OK;
                break 'pop;
            }
            let a = from_utf8(env, first);
            if a.is_null() || (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'pop;
            }
            let b = from_utf8(env, second);
            if b.is_null() || (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'pop;
            }
            let call_args = [jvalue { l: a }, jvalue { l: b }];
            let answer = (f.CallStaticObjectMethodA.unwrap())(env, ty, method, call_args.as_ptr());
            if answer.is_null() || (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'pop;
            }
            let string_cls = (f.FindClass.unwrap())(env, b"java/lang/String\0".as_ptr() as *const c_char);
            if string_cls.is_null() {
                break 'pop;
            }
            let get_bytes = (f.GetMethodID.unwrap())(
                env,
                string_cls,
                b"getBytes\0".as_ptr() as *const c_char,
                b"(Ljava/lang/String;)[B\0".as_ptr() as *const c_char,
            );
            if get_bytes.is_null() {
                break 'pop;
            }
            let utf8 = (f.NewStringUTF.unwrap())(env, b"UTF-8\0".as_ptr() as *const c_char);
            if utf8.is_null() {
                break 'pop;
            }
            let gb_args = [jvalue { l: utf8 }];
            let bytes = (f.CallObjectMethodA.unwrap())(env, answer, get_bytes, gb_args.as_ptr());
            if bytes.is_null() || (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'pop;
            }
            let length = (f.GetArrayLength.unwrap())(env, bytes) as usize;
            let destination = if mode == 1 {
                *needed = length + 1;
                if *needed > capacity {
                    result = MS_JAVA_BUFFER;
                    break 'pop;
                }
                output
            } else {
                if length > maximum_bytes {
                    result = MS_JAVA_LIMIT;
                    break 'pop;
                }
                allocation = malloc(length + 1) as *mut c_char;
                if allocation.is_null() {
                    result = MS_JAVA_MEMORY;
                    break 'pop;
                }
                allocation
            };
            (f.GetByteArrayRegion.unwrap())(env, bytes, 0, length as jsize, destination as *mut jbyte);
            if (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'pop;
            }
            *destination.add(length) = 0;
            if mode == 2 {
                *owned_length = length;
            }
            result = MS_JAVA_OK;
        }
        (f.PopLocalFrame.unwrap())(env, ptr::null_mut());
    }

    if !preserve_exception && (f.ExceptionCheck.unwrap())(env) != 0 {
        (f.ExceptionClear.unwrap())(env);
    }
    if attached && (invoke.DetachCurrentThread.unwrap())(vm) != JNI_OK {
        result = MS_JAVA_THREAD;
    }
    if mode == 2 {
        if result == MS_JAVA_OK {
            *owned = allocation;
        } else {
            free(allocation as *mut c_void);
            *owned_length = 0;
        }
    }
    result
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_check_string2(class_name: *const c_char, method_name: *const c_char) -> c_int {
    if class_name.is_null() || *class_name == 0 || method_name.is_null() || *method_name == 0 {
        return MS_JAVA_ARGUMENT;
    }
    string2_call(
        class_name,
        method_name,
        ptr::null(),
        ptr::null(),
        0,
        ptr::null_mut(),
        0,
        ptr::null_mut(),
        0,
        ptr::null_mut(),
        ptr::null_mut(),
    )
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_call_string2(
    class_name: *const c_char,
    method_name: *const c_char,
    first: *const c_char,
    second: *const c_char,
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
    if class_name.is_null()
        || method_name.is_null()
        || first.is_null()
        || second.is_null()
        || needed.is_null()
        || (output.is_null() && capacity > 0)
    {
        return MS_JAVA_ARGUMENT;
    }
    let result = string2_call(
        class_name,
        method_name,
        first,
        second,
        1,
        output,
        capacity,
        needed,
        0,
        ptr::null_mut(),
        ptr::null_mut(),
    );
    if result == MS_JAVA_CLASS_NOT_FOUND || result == MS_JAVA_METHOD_NOT_FOUND {
        return MS_JAVA_EXCEPTION;
    }
    result
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_call_string2_owned(
    class_name: *const c_char,
    method_name: *const c_char,
    first: *const c_char,
    second: *const c_char,
    maximum_bytes: usize,
    output: *mut *mut c_char,
    length: *mut usize,
) -> c_int {
    if !output.is_null() {
        *output = ptr::null_mut();
    }
    if !length.is_null() {
        *length = 0;
    }
    if class_name.is_null()
        || *class_name == 0
        || method_name.is_null()
        || *method_name == 0
        || first.is_null()
        || second.is_null()
        || output.is_null()
        || length.is_null()
        || maximum_bytes > MS_JAVA_MAX_STRING_BYTES
        || CStr::from_ptr(first).to_bytes().len() > 1024 * 1024
        || CStr::from_ptr(second).to_bytes().len() > 1024 * 1024
    {
        return MS_JAVA_ARGUMENT;
    }
    string2_call(
        class_name,
        method_name,
        first,
        second,
        2,
        ptr::null_mut(),
        0,
        ptr::null_mut(),
        maximum_bytes,
        output,
        length,
    )
}

#[no_mangle]
pub unsafe extern "C" fn ms_java_free_string(output: *mut c_char) {
    free(output as *mut c_void);
}

#[no_mangle]
pub extern "C" fn ms_java_register_native_net(handler: ms_native_net_fn, free_fn: ms_buffer_free_fn) {
    let mut g = NET_CALLBACKS.write().unwrap_or_else(|e| e.into_inner());
    g.net_fn = handler;
    g.free_fn = free_fn;
}

#[no_mangle]
pub extern "C" fn ms_java_register_native_channel(handler: ms_native_channel_fn) {
    let mut g = CHANNEL_CALLBACK.write().unwrap_or_else(|e| e.into_inner());
    *g = handler;
}

unsafe fn net_response(
    env: *mut JNIEnv,
    meta: *const c_void,
    meta_len: usize,
    body: *const c_void,
    body_len: usize,
) -> jobjectArray {
    if meta.is_null()
        || meta_len == 0
        || meta_len > MS_JAVA_NET_MAX_METADATA
        || body_len > MS_JAVA_NET_MAX_RESPONSE_BODY
        || (body.is_null() && body_len != 0)
    {
        return ptr::null_mut();
    }
    let f = jni_fn(env);
    let byte_array_class = (f.FindClass.unwrap())(env, b"[B\0".as_ptr() as *const c_char);
    if byte_array_class.is_null() {
        return ptr::null_mut();
    }
    let result = (f.NewObjectArray.unwrap())(env, 2, byte_array_class, ptr::null_mut());
    if result.is_null() {
        return ptr::null_mut();
    }
    let meta_out = (f.NewByteArray.unwrap())(env, meta_len as jsize);
    if meta_out.is_null() {
        return ptr::null_mut();
    }
    (f.SetByteArrayRegion.unwrap())(env, meta_out, 0, meta_len as jsize, meta as *const jbyte);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        return ptr::null_mut();
    }
    (f.SetObjectArrayElement.unwrap())(env, result, 0, meta_out);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        return ptr::null_mut();
    }
    let body_out = (f.NewByteArray.unwrap())(env, body_len as jsize);
    if body_out.is_null() {
        return ptr::null_mut();
    }
    if body_len != 0 {
        (f.SetByteArrayRegion.unwrap())(env, body_out, 0, body_len as jsize, body as *const jbyte);
        if (f.ExceptionCheck.unwrap())(env) != 0 {
            return ptr::null_mut();
        }
    }
    (f.SetObjectArrayElement.unwrap())(env, result, 1, body_out);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        ptr::null_mut()
    } else {
        result
    }
}

#[no_mangle]
pub unsafe extern "C" fn Java_org_tachiyomi_NativeNet_call_1utf8(
    env: *mut JNIEnv,
    _cls: jclass,
    json_utf8: jbyteArray,
    buffer: jobject,
) -> jobjectArray {
    if env.is_null() {
        return ptr::null_mut();
    }
    let f = jni_fn(env);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        return ptr::null_mut();
    }
    if (f.PushLocalFrame.unwrap())(env, 16) != JNI_OK {
        return ptr::null_mut();
    }

    let mut error: Option<&'static [u8]> = None;
    let mut result: jobjectArray = ptr::null_mut();
    let json_len: jsize;
    let mut json_bytes: *mut jbyte = ptr::null_mut();
    let mut req_body_len: usize = 0;
    let mut body_array: jbyteArray = ptr::null_mut();
    let mut body_bytes: *mut jbyte = ptr::null_mut();
    let mut resp_meta: *mut c_void = ptr::null_mut();
    let mut resp_body: *mut c_void = ptr::null_mut();
    let mut resp_meta_len: usize = 0;
    let mut resp_body_len: usize = 0;
    let mut free_fn: ms_buffer_free_fn = None;

    'respond_and_cleanup: {
        'respond: {
            if json_utf8.is_null() {
                error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request metadata\"}");
                break 'respond;
            }
            json_len = (f.GetArrayLength.unwrap())(env, json_utf8);
            if (f.ExceptionCheck.unwrap())(env) != 0 {
                break 'respond_and_cleanup;
            }
            if json_len <= 0 || (json_len as usize) > MS_JAVA_NET_MAX_METADATA {
                error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request metadata\"}");
                break 'respond;
            }

            if !buffer.is_null() {
                let byte_arr_cls = (f.FindClass.unwrap())(env, b"[B\0".as_ptr() as *const c_char);
                if byte_arr_cls.is_null() {
                    break 'respond_and_cleanup;
                }
                let mut expected_body_len: jlong = -1;
                if (f.IsInstanceOf.unwrap())(env, buffer, byte_arr_cls) != 0 {
                    body_array = buffer;
                } else {
                    let buf_cls = (f.GetObjectClass.unwrap())(env, buffer);
                    if buf_cls.is_null() {
                        break 'respond_and_cleanup;
                    }
                    let size_mid = (f.GetMethodID.unwrap())(
                        env,
                        buf_cls,
                        b"size\0".as_ptr() as *const c_char,
                        b"()J\0".as_ptr() as *const c_char,
                    );
                    if size_mid.is_null() {
                        if (f.ExceptionCheck.unwrap())(env) != 0 {
                            (f.ExceptionClear.unwrap())(env);
                        }
                        error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request body\"}");
                        break 'respond;
                    }
                    expected_body_len = (f.CallLongMethodA.unwrap())(env, buffer, size_mid, ptr::null());
                    if (f.ExceptionCheck.unwrap())(env) != 0
                        || expected_body_len < 0
                        || (expected_body_len as usize) > MS_JAVA_NET_MAX_REQUEST_BODY
                    {
                        if (f.ExceptionCheck.unwrap())(env) != 0 {
                            (f.ExceptionClear.unwrap())(env);
                        }
                        error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request body\"}");
                        break 'respond;
                    }
                    let read_bytes_mid = (f.GetMethodID.unwrap())(
                        env,
                        buf_cls,
                        b"readByteArray\0".as_ptr() as *const c_char,
                        b"()[B\0".as_ptr() as *const c_char,
                    );
                    if read_bytes_mid.is_null() {
                        if (f.ExceptionCheck.unwrap())(env) != 0 {
                            (f.ExceptionClear.unwrap())(env);
                        }
                        error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request body\"}");
                        break 'respond;
                    }
                    body_array = (f.CallObjectMethodA.unwrap())(env, buffer, read_bytes_mid, ptr::null());
                    if (f.ExceptionCheck.unwrap())(env) != 0 || body_array.is_null() {
                        if (f.ExceptionCheck.unwrap())(env) != 0 {
                            (f.ExceptionClear.unwrap())(env);
                        }
                        error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request body\"}");
                        break 'respond;
                    }
                }
                let b_len = (f.GetArrayLength.unwrap())(env, body_array);
                if (f.ExceptionCheck.unwrap())(env) != 0 {
                    break 'respond_and_cleanup;
                }
                if b_len < 0
                    || (b_len as usize) > MS_JAVA_NET_MAX_REQUEST_BODY
                    || (expected_body_len >= 0 && expected_body_len != b_len as jlong)
                {
                    if (f.ExceptionCheck.unwrap())(env) != 0 {
                        (f.ExceptionClear.unwrap())(env);
                    }
                    error = Some(b"{\"code\":400,\"error\":\"Invalid NativeNet request body\"}");
                    break 'respond;
                }
                req_body_len = b_len as usize;
                if b_len > 0 {
                    body_bytes = (f.GetByteArrayElements.unwrap())(env, body_array, ptr::null_mut());
                    if body_bytes.is_null() {
                        break 'respond_and_cleanup;
                    }
                }
            }

            json_bytes = (f.GetByteArrayElements.unwrap())(env, json_utf8, ptr::null_mut());
            if json_bytes.is_null() {
                break 'respond_and_cleanup;
            }

            let net_cb = {
                let g = NET_CALLBACKS.read().unwrap_or_else(|e| e.into_inner());
                free_fn = g.free_fn;
                g.net_fn
            };
            let (Some(net_fn), Some(_)) = (net_cb, free_fn) else {
                error = Some(b"{\"code\":500,\"error\":\"NativeNet transport unavailable\"}");
                break 'respond;
            };

            let status = net_fn(
                json_bytes as *const c_void,
                json_len as usize,
                body_bytes as *const c_void,
                req_body_len,
                &mut resp_meta,
                &mut resp_meta_len,
                &mut resp_body,
                &mut resp_body_len,
            );
            if status != 0 {
                error = Some(b"{\"code\":500,\"error\":\"NativeNet transport failed\"}");
            } else if resp_meta.is_null()
                || resp_meta_len == 0
                || resp_meta_len > MS_JAVA_NET_MAX_METADATA
                || resp_body_len > MS_JAVA_NET_MAX_RESPONSE_BODY
                || (resp_body.is_null() && resp_body_len != 0)
                || (!resp_body.is_null() && resp_body == resp_meta)
            {
                error = Some(b"{\"code\":500,\"error\":\"Invalid NativeNet transport response\"}");
            }
        }

        if !json_bytes.is_null() {
            (f.ReleaseByteArrayElements.unwrap())(env, json_utf8, json_bytes, JNI_ABORT);
            json_bytes = ptr::null_mut();
        }
        if !body_bytes.is_null() {
            (f.ReleaseByteArrayElements.unwrap())(env, body_array, body_bytes, JNI_ABORT);
            body_bytes = ptr::null_mut();
        }
        result = if let Some(err) = error {
            net_response(env, err.as_ptr() as *const c_void, err.len(), ptr::null(), 0)
        } else {
            net_response(env, resp_meta, resp_meta_len, resp_body, resp_body_len)
        };
    }

    if !json_bytes.is_null() {
        (f.ReleaseByteArrayElements.unwrap())(env, json_utf8, json_bytes, JNI_ABORT);
    }
    if !body_bytes.is_null() {
        (f.ReleaseByteArrayElements.unwrap())(env, body_array, body_bytes, JNI_ABORT);
    }
    if let Some(release) = free_fn {
        if !resp_meta.is_null() {
            release(resp_meta);
        }
        if !resp_body.is_null() && resp_body != resp_meta {
            release(resp_body);
        }
    }
    (f.PopLocalFrame.unwrap())(env, result)
}

#[no_mangle]
pub unsafe extern "C" fn Java_org_tachiyomi_NativeChannel_call_1utf8(
    env: *mut JNIEnv,
    _cls: jclass,
    topic_utf8: jbyteArray,
    content_utf8: jbyteArray,
) {
    if env.is_null() || topic_utf8.is_null() || content_utf8.is_null() {
        return;
    }
    let f = jni_fn(env);
    let topic_len = (f.GetArrayLength.unwrap())(env, topic_utf8);
    let content_len = (f.GetArrayLength.unwrap())(env, content_utf8);
    if topic_len <= 0 || topic_len > 64 * 1024 || content_len < 0 || content_len > 4 * 1024 * 1024 {
        return;
    }
    let topic_bytes = (f.GetByteArrayElements.unwrap())(env, topic_utf8, ptr::null_mut());
    let content_bytes = (f.GetByteArrayElements.unwrap())(env, content_utf8, ptr::null_mut());
    if topic_bytes.is_null() || content_bytes.is_null() {
        if !topic_bytes.is_null() {
            (f.ReleaseByteArrayElements.unwrap())(env, topic_utf8, topic_bytes, JNI_ABORT);
        }
        if !content_bytes.is_null() {
            (f.ReleaseByteArrayElements.unwrap())(env, content_utf8, content_bytes, JNI_ABORT);
        }
        return;
    }
    let cb = *CHANNEL_CALLBACK.read().unwrap_or_else(|e| e.into_inner());
    if let Some(channel_fn) = cb {
        channel_fn(
            topic_bytes as *const c_char,
            topic_len as usize,
            content_bytes as *const c_char,
            content_len as usize,
        );
    }
    (f.ReleaseByteArrayElements.unwrap())(env, topic_utf8, topic_bytes, JNI_ABORT);
    (f.ReleaseByteArrayElements.unwrap())(env, content_utf8, content_bytes, JNI_ABORT);
}

#[cfg(test)]
pub(crate) fn _reset_for_test_unused(_s: &[u8]) {
    let _ = _s.len();
}
