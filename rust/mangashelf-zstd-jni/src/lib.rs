#![allow(non_camel_case_types, non_snake_case, dead_code)]

use core::ffi::{c_char, c_int, c_uint, c_void};
use core::ptr;
use std::collections::HashMap;
#[cfg(feature = "testing")]
use std::sync::Condvar;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::Mutex;

pub type jint = i32;
pub type jlong = i64;
pub type jbyte = i8;
pub type jboolean = u8;
pub type jchar = u16;
pub type jshort = i16;
pub type jfloat = f32;
pub type jdouble = f64;
pub type jsize = jint;

pub type jobject = *mut c_void;
pub type jclass = jobject;
pub type jthrowable = jobject;
pub type jstring = jobject;
pub type jarray = jobject;
pub type jbyteArray = jarray;
pub type jfieldID = *mut c_void;
pub type JNIEnv = *const JNINativeInterface_;
pub type JavaVM = *const JNIInvokeInterface_;

const JNI_FALSE: jboolean = 0;
const JNI_TRUE: jboolean = 1;
const JNI_OK: jint = 0;
const JNI_ERR: jint = -1;
const JNI_ABORT: jint = 2;
const JNI_VERSION_1_8: jint = 0x0001_0008;

type Op = Option<unsafe extern "C" fn()>;

#[repr(C)]
pub struct JNIInvokeInterface_ {
    pub reserved0: *mut c_void,
    pub reserved1: *mut c_void,
    pub reserved2: *mut c_void,
    pub DestroyJavaVM: Op,
    pub AttachCurrentThread: Op,
    pub DetachCurrentThread: Op,
    pub GetEnv: Option<unsafe extern "C" fn(*mut JavaVM, *mut *mut c_void, jint) -> jint>,
    pub AttachCurrentThreadAsDaemon: Op,
}

#[repr(C)]
pub struct JNINativeInterface_ {
    pub reserved0: *mut c_void,
    pub reserved1: *mut c_void,
    pub reserved2: *mut c_void,
    pub reserved3: *mut c_void,
    pub _pad4_5: [Op; 2],
    pub FindClass: Option<unsafe extern "C" fn(*mut JNIEnv, *const c_char) -> jclass>, // 6
    pub _pad7_13: [Op; 7],
    pub ThrowNew: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char) -> jint>, // 14
    pub _pad15_20: [Op; 6],
    pub NewGlobalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject) -> jobject>, // 21
    pub DeleteGlobalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject)>,         // 22
    pub DeleteLocalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject)>,          // 23
    pub IsSameObject: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jobject) -> jboolean>, // 24
    pub _pad25_93: [Op; 69],
    pub GetFieldID: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char, *const c_char) -> jfieldID>, // 94
    pub _pad95_108: [Op; 14],
    pub SetIntField: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jfieldID, jint)>, // 109
    pub _pad110_166: [Op; 57],
    pub NewStringUTF: Option<unsafe extern "C" fn(*mut JNIEnv, *const c_char) -> jstring>, // 167
    pub _pad168_170: [Op; 3],
    pub GetArrayLength: Option<unsafe extern "C" fn(*mut JNIEnv, jarray) -> jsize>, // 171
    pub _pad172_183: [Op; 12],
    pub GetByteArrayElements: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, *mut jboolean) -> *mut jbyte>, // 184
    pub _pad185_191: [Op; 7],
    pub ReleaseByteArrayElements: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, *mut jbyte, jint)>, // 192
    pub _pad193_227: [Op; 35],
    pub ExceptionCheck: Option<unsafe extern "C" fn(*mut JNIEnv) -> jboolean>, // 228
    pub _pad229_235: [Op; 7],
}

const _: () = assert!(core::mem::size_of::<JNINativeInterface_>() == 236 * core::mem::size_of::<*mut c_void>());

/* ---- Upstream Zstd C Codec FFI ---- */

const ZSTD_E_CONTINUE: c_int = 0;
const ZSTD_E_END: c_int = 2;
const ZSTD_D_WINDOW_LOG_MAX: c_int = 100;

#[repr(C)]
struct ZSTD_inBuffer {
    src: *const c_void,
    size: usize,
    pos: usize,
}

#[repr(C)]
struct ZSTD_outBuffer {
    dst: *mut c_void,
    size: usize,
    pos: usize,
}

extern "C" {
    fn ZSTD_createCCtx() -> *mut c_void;
    fn ZSTD_freeCCtx(cctx: *mut c_void) -> usize;
    fn ZSTD_createDCtx() -> *mut c_void;
    fn ZSTD_freeDCtx(dctx: *mut c_void) -> usize;
    fn ZSTD_CCtx_setParameter(cctx: *mut c_void, param: c_int, value: c_int) -> usize;
    fn ZSTD_DCtx_setParameter(dctx: *mut c_void, param: c_int, value: c_int) -> usize;
    fn ZSTD_compressStream2(
        cctx: *mut c_void,
        output: *mut ZSTD_outBuffer,
        input: *mut ZSTD_inBuffer,
        end_op: c_int,
    ) -> usize;
    fn ZSTD_decompressStream(
        dctx: *mut c_void,
        output: *mut ZSTD_outBuffer,
        input: *mut ZSTD_inBuffer,
    ) -> usize;
    fn ZSTD_isError(code: usize) -> c_uint;
    fn ZSTD_getErrorName(code: usize) -> *const c_char;
}

const MSL_ZSTD_TABLE: jlong = 0x4d53_4c5a;
const MSL_ZSTD_LIMIT: usize = 128;

#[derive(Copy, Clone, PartialEq, Eq)]
enum ContextKind {
    Compressor,
    Decompressor,
}

#[derive(Copy, Clone)]
struct Metadata {
    compressor: usize,
    decompressor: usize,
    compressor_input: usize,
    compressor_output: usize,
    decompressor_input: usize,
    decompressor_output: usize,
}

impl Metadata {
    const fn empty() -> Self {
        Self {
            compressor: 0,
            decompressor: 0,
            compressor_input: 0,
            compressor_output: 0,
            decompressor_input: 0,
            decompressor_output: 0,
        }
    }
}

#[inline(always)]
unsafe fn jni_fn(env: *mut JNIEnv) -> &'static JNINativeInterface_ {
    &*(*env)
}

unsafe fn throw_error(env: *mut JNIEnv, typ: &[u8], msg: &[u8]) {
    let f = jni_fn(env);
    if (f.ExceptionCheck.unwrap())(env) != 0 {
        return;
    }
    let cls = (f.FindClass.unwrap())(env, typ.as_ptr() as *const c_char);
    if !cls.is_null() {
        (f.ThrowNew.unwrap())(env, cls, msg.as_ptr() as *const c_char);
        (f.DeleteLocalRef.unwrap())(env, cls);
    }
}

unsafe fn illegal_state(env: *mut JNIEnv, msg: &[u8]) {
    throw_error(env, b"java/lang/IllegalStateException\0", msg);
}

#[cfg(feature = "testing")]
mod test_hooks {
    use super::*;
    use core::cell::Cell;
    use std::sync::atomic::{AtomicI32, Ordering};

    thread_local! {
        static FAULT: Cell<jint> = const { Cell::new(0) };
    }
    pub static GLOBAL_REFERENCES: AtomicI32 = AtomicI32::new(0);
    pub static LOAD_KIND: AtomicI32 = AtomicI32::new(0);
    static GATE: (Mutex<(bool, bool, bool)>, Condvar) =
        (Mutex::new((false, false, false)), Condvar::new());

    pub fn fail_at(stage: i32) -> bool {
        FAULT.with(|f| {
            if f.get() == stage {
                f.set(0);
                true
            } else {
                false
            }
        })
    }

    pub fn operation_gate() {
        let (lock, cv) = &GATE;
        let mut st = lock.lock().unwrap();
        if st.0 {
            st.0 = false;
            st.1 = true;
            while !st.2 {
                st = cv.wait(st).unwrap();
            }
        }
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_faultNext(
        _env: *mut JNIEnv,
        _cls: jclass,
        stage: jint,
    ) {
        FAULT.with(|f| f.set(stage));
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_activeContexts(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) -> jint {
        LIVE_CONTEXTS.load(Ordering::SeqCst) as jint
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_armGate(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) {
        let (lock, _cv) = &GATE;
        let mut st = lock.lock().unwrap();
        *st = (true, false, false);
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_gateEntered(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) -> jboolean {
        let (lock, _cv) = &GATE;
        if lock.lock().unwrap().1 { JNI_TRUE } else { JNI_FALSE }
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_releaseGate(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) {
        let (lock, cv) = &GATE;
        let mut st = lock.lock().unwrap();
        st.2 = true;
        cv.notify_all();
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_loadKind(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) -> jint {
        LOAD_KIND.load(Ordering::SeqCst)
    }

    #[no_mangle]
    pub extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_globalReferences(
        _env: *mut JNIEnv,
        _cls: jclass,
    ) -> jint {
        GLOBAL_REFERENCES.load(Ordering::SeqCst)
    }

    #[no_mangle]
    pub unsafe extern "C" fn Java_mangashelf_host_ZstdNativeTestHooks_shutdown(
        env: *mut JNIEnv,
        _cls: jclass,
    ) -> jint {
        msl_zstd_shutdown(env)
    }
}

#[cfg(not(feature = "testing"))]
mod test_hooks {
    #[inline(always)]
    pub fn fail_at(_stage: i32) -> bool {
        false
    }
    #[inline(always)]
    pub fn operation_gate() {}
}

unsafe fn global_class(env: *mut JNIEnv, value: jclass, stage: i32) -> jclass {
    if test_hooks::fail_at(stage) {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_class_reference\0");
        return ptr::null_mut();
    }
    let f = jni_fn(env);
    let res = if test_hooks::fail_at(7) {
        ptr::null_mut()
    } else {
        (f.NewGlobalRef.unwrap())(env, value)
    };
    if res.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_class_reference\0");
    } else {
        #[cfg(feature = "testing")]
        {
            test_hooks::GLOBAL_REFERENCES.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        }
    }
    res
}

unsafe fn delete_global_class(env: *mut JNIEnv, value: jclass) {
    if value.is_null() {
        return;
    }
    (jni_fn(env).DeleteGlobalRef.unwrap())(env, value);
    #[cfg(feature = "testing")]
    {
        test_hooks::GLOBAL_REFERENCES.fetch_sub(1, std::sync::atomic::Ordering::SeqCst);
    }
}

unsafe fn delete_metadata(env: *mut JNIEnv, m: &mut Metadata) {
    delete_global_class(env, m.compressor as jclass);
    delete_global_class(env, m.decompressor as jclass);
    *m = Metadata::empty();
}

struct SafeCodec {
    kind: ContextKind,
    codec: usize,
    op_lock: Mutex<()>,
}

static LIVE_CONTEXTS: AtomicUsize = AtomicUsize::new(0);

impl Drop for SafeCodec {
    fn drop(&mut self) {
        LIVE_CONTEXTS.fetch_sub(1, Ordering::SeqCst);
        unsafe {
            if self.codec != 0 {
                if self.kind == ContextKind::Compressor {
                    ZSTD_freeCCtx(self.codec as *mut c_void);
                } else {
                    ZSTD_freeDCtx(self.codec as *mut c_void);
                }
            }
        }
    }
}

static CODECS: Mutex<Option<(jlong, HashMap<jlong, std::sync::Arc<SafeCodec>>, Metadata)>> = Mutex::new(None);

fn with_codecs<R>(f: impl FnOnce(&mut jlong, &mut HashMap<jlong, std::sync::Arc<SafeCodec>>, &mut Metadata) -> R) -> R {
    let mut g = CODECS.lock().unwrap_or_else(|e| e.into_inner());
    let tuple = g.get_or_insert_with(|| (1, HashMap::new(), Metadata::empty()));
    f(&mut tuple.0, &mut tuple.1, &mut tuple.2)
}

unsafe fn array_elements(env: *mut JNIEnv, array: jbyteArray, stage: i32) -> *mut jbyte {
    if test_hooks::fail_at(stage) {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_array_acquisition\0");
        return ptr::null_mut();
    }
    let elements = (jni_fn(env).GetByteArrayElements.unwrap())(env, array, ptr::null_mut());
    if elements.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_array_acquisition\0");
    }
    elements
}

unsafe fn init_meta_codecs(env: *mut JNIEnv) -> bool {
    if with_codecs(|_, _, m| m.compressor != 0) {
        return true;
    }
    let f = jni_fn(env);
    let compressor = (f.FindClass.unwrap())(env, b"com/squareup/zstd/ZstdCompressor\0".as_ptr() as *const c_char);
    if compressor.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_metadata_class\0");
        return false;
    }
    let decompressor = (f.FindClass.unwrap())(env, b"com/squareup/zstd/ZstdDecompressor\0".as_ptr() as *const c_char);
    if decompressor.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_metadata_class\0");
        (f.DeleteLocalRef.unwrap())(env, compressor);
        return false;
    }
    let mut prepared = Metadata::empty();
    let ok = 'prep: {
        let in_name = if test_hooks::fail_at(6) {
            b"authored_missing_field\0".as_ptr()
        } else {
            b"inputBytesProcessed\0".as_ptr()
        } as *const c_char;
        let ci = (f.GetFieldID.unwrap())(env, compressor, in_name, b"I\0".as_ptr() as *const c_char);
        if ci.is_null() { break 'prep false; }
        let co = (f.GetFieldID.unwrap())(env, compressor, b"outputBytesProcessed\0".as_ptr() as *const c_char, b"I\0".as_ptr() as *const c_char);
        if co.is_null() { break 'prep false; }
        let di = (f.GetFieldID.unwrap())(env, decompressor, b"inputBytesProcessed\0".as_ptr() as *const c_char, b"I\0".as_ptr() as *const c_char);
        if di.is_null() { break 'prep false; }
        let d_out = (f.GetFieldID.unwrap())(env, decompressor, b"outputBytesProcessed\0".as_ptr() as *const c_char, b"I\0".as_ptr() as *const c_char);
        if d_out.is_null() { break 'prep false; }
        let cg = global_class(env, compressor, 4);
        if cg.is_null() { break 'prep false; }
        prepared.compressor = cg as usize;
        let dg = global_class(env, decompressor, 5);
        if dg.is_null() { break 'prep false; }
        prepared.decompressor = dg as usize;
        prepared.compressor_input = ci as usize;
        prepared.compressor_output = co as usize;
        prepared.decompressor_input = di as usize;
        prepared.decompressor_output = d_out as usize;
        true
    };
    if !ok {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_metadata_lookup\0");
        delete_metadata(env, &mut prepared);
        (f.DeleteLocalRef.unwrap())(env, compressor);
        (f.DeleteLocalRef.unwrap())(env, decompressor);
        return false;
    }
    let mut leftover = with_codecs(|_, _, m| {
        if m.compressor == 0 {
            *m = prepared;
            Metadata::empty()
        } else {
            prepared
        }
    });
    delete_metadata(env, &mut leftover);
    (f.DeleteLocalRef.unwrap())(env, compressor);
    (f.DeleteLocalRef.unwrap())(env, decompressor);
    true
}

unsafe fn create_codec(env: *mut JNIEnv, kind: ContextKind) -> jlong {
    if !init_meta_codecs(env) {
        return 0;
    }
    if test_hooks::fail_at(1) {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_context_allocation\0");
        return 0;
    }
    let codec = if kind == ContextKind::Compressor { ZSTD_createCCtx() } else { ZSTD_createDCtx() };
    if codec.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_codec_allocation\0");
        return 0;
    }
    if kind == ContextKind::Decompressor && ZSTD_isError(ZSTD_DCtx_setParameter(codec, ZSTD_D_WINDOW_LOG_MAX, 26)) != 0 {
        ZSTD_freeDCtx(codec);
        illegal_state(env, b"zstd_window_limit_configuration\0");
        return 0;
    }
    LIVE_CONTEXTS.fetch_add(1, Ordering::SeqCst);
    let arc = std::sync::Arc::new(SafeCodec {
        kind,
        codec: codec as usize,
        op_lock: Mutex::new(()),
    });
    let res = with_codecs(|next_id, map, _| {
        if map.len() >= MSL_ZSTD_LIMIT || *next_id == jlong::MAX {
            Err(())
        } else {
            let id = *next_id;
            *next_id += 1;
            map.insert(id, arc);
            Ok(id)
        }
    });
    match res {
        Ok(id) => id,
        Err(()) => {
            illegal_state(env, b"zstd_context_limit\0");
            0
        }
    }
}

unsafe fn acquire_codec(env: *mut JNIEnv, id: jlong, kind: ContextKind) -> Option<std::sync::Arc<SafeCodec>> {
    let found = with_codecs(|_, map, _| {
        map.get(&id).filter(|c| c.kind == kind).cloned()
    });
    if found.is_none() {
        illegal_state(env, b"zstd_context_closed_or_invalid\0");
    }
    found
}

fn close_codec(id: jlong, kind: ContextKind) {
    let _removed = with_codecs(|_, map, _| {
        if map.get(&id).is_some_and(|c| c.kind == kind) {
            map.remove(&id)
        } else {
            None
        }
    });
}

unsafe fn stream_op(
    env: *mut JNIEnv,
    receiver: jobject,
    table: jlong,
    handle: jlong,
    output: jbyteArray,
    output_end: jint,
    output_start: jint,
    input: jbyteArray,
    input_end: jint,
    input_start: jint,
    mode: jint,
    kind: ContextKind,
) -> jlong {
    if table != MSL_ZSTD_TABLE {
        illegal_state(env, b"zstd_metadata_invalid\0");
        return 0;
    }
    if output.is_null() || input.is_null() {
        throw_error(env, b"java/lang/NullPointerException\0", b"zstd_array_null\0");
        return 0;
    }
    let f = jni_fn(env);
    let output_length = (f.GetArrayLength.unwrap())(env, output);
    let input_length = (f.GetArrayLength.unwrap())(env, input);
    if input_start < 0
        || input_end < input_start
        || input_end > input_length
        || output_start < 0
        || output_end < output_start
        || output_end > output_length
    {
        throw_error(env, b"java/lang/IndexOutOfBoundsException\0", b"zstd_array_bounds\0");
        return 0;
    }
    if mode < ZSTD_E_CONTINUE || mode > ZSTD_E_END {
        throw_error(env, b"java/lang/IllegalArgumentException\0", b"zstd_stream_mode\0");
        return 0;
    }
    if (f.IsSameObject.unwrap())(env, input, output) != 0 && input_start < output_end && output_start < input_end {
        throw_error(env, b"java/lang/IllegalArgumentException\0", b"zstd_array_overlap\0");
        return 0;
    }
    let ctx = match acquire_codec(env, handle, kind) {
        Some(c) => c,
        None => return 0,
    };
    let _op_guard = ctx.op_lock.lock().unwrap_or_else(|e| e.into_inner());
    let (input_field, output_field) = with_codecs(|_, _, m| {
        if kind == ContextKind::Compressor {
            (m.compressor_input as jfieldID, m.compressor_output as jfieldID)
        } else {
            (m.decompressor_input as jfieldID, m.decompressor_output as jfieldID)
        }
    });
    if input_field.is_null() || output_field.is_null() {
        illegal_state(env, b"zstd_metadata_unavailable\0");
        return 0;
    }
    test_hooks::operation_gate();
    (f.SetIntField.unwrap())(env, receiver, input_field, 0);
    (f.SetIntField.unwrap())(env, receiver, output_field, 0);
    let input_bytes = array_elements(env, input, 2);
    if input_bytes.is_null() {
        return 0;
    }
    let output_bytes = array_elements(env, output, 3);
    if output_bytes.is_null() {
        (f.ReleaseByteArrayElements.unwrap())(env, input, input_bytes, JNI_ABORT);
        return 0;
    }
    let mut z_in = ZSTD_inBuffer {
        src: input_bytes as *const c_void,
        size: input_end as usize,
        pos: input_start as usize,
    };
    let mut z_out = ZSTD_outBuffer {
        dst: output_bytes as *mut c_void,
        size: output_end as usize,
        pos: output_start as usize,
    };
    let result = if kind == ContextKind::Compressor {
        ZSTD_compressStream2(ctx.codec as *mut c_void, &mut z_out, &mut z_in, mode)
    } else {
        ZSTD_decompressStream(ctx.codec as *mut c_void, &mut z_out, &mut z_in)
    };
    (f.ReleaseByteArrayElements.unwrap())(env, input, input_bytes, JNI_ABORT);
    (f.ReleaseByteArrayElements.unwrap())(env, output, output_bytes, 0);
    (f.SetIntField.unwrap())(env, receiver, input_field, (z_in.pos as jint) - input_start);
    (f.SetIntField.unwrap())(env, receiver, output_field, (z_out.pos as jint) - output_start);
    result as jlong
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdKt_createJniZstd(
    env: *mut JNIEnv,
    _type: jclass,
) -> jlong {
    if init_meta_codecs(env) { MSL_ZSTD_TABLE } else { 0 }
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdKt_jniGetErrorName(
    env: *mut JNIEnv,
    _type: jclass,
    code: jlong,
) -> jstring {
    if ZSTD_isError(code as usize) == 0 {
        return ptr::null_mut();
    }
    let res = if test_hooks::fail_at(8) {
        ptr::null_mut()
    } else {
        (jni_fn(env).NewStringUTF.unwrap())(env, ZSTD_getErrorName(code as usize))
    };
    if res.is_null() {
        throw_error(env, b"java/lang/OutOfMemoryError\0", b"zstd_error_string\0");
    }
    res
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdKt_createZstdCompressor(
    env: *mut JNIEnv,
    _type: jclass,
) -> jlong {
    create_codec(env, ContextKind::Compressor)
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdKt_createZstdDecompressor(
    env: *mut JNIEnv,
    _type: jclass,
) -> jlong {
    create_codec(env, ContextKind::Decompressor)
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdCompressor_setParameter(
    env: *mut JNIEnv,
    _receiver: jobject,
    handle: jlong,
    parameter: jint,
    value: jint,
) -> jlong {
    let ctx = match acquire_codec(env, handle, ContextKind::Compressor) {
        Some(c) => c,
        None => return 0,
    };
    let _op_guard = ctx.op_lock.lock().unwrap_or_else(|e| e.into_inner());
    ZSTD_CCtx_setParameter(ctx.codec as *mut c_void, parameter, value) as jlong
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdCompressor_compressStream2(
    env: *mut JNIEnv,
    receiver: jobject,
    table: jlong,
    handle: jlong,
    output: jbyteArray,
    output_end: jint,
    output_start: jint,
    input: jbyteArray,
    input_end: jint,
    input_start: jint,
    mode: jint,
) -> jlong {
    stream_op(
        env,
        receiver,
        table,
        handle,
        output,
        output_end,
        output_start,
        input,
        input_end,
        input_start,
        mode,
        ContextKind::Compressor,
    )
}

#[no_mangle]
pub unsafe extern "C" fn Java_com_squareup_zstd_JniZstdDecompressor_decompressStream(
    env: *mut JNIEnv,
    receiver: jobject,
    table: jlong,
    handle: jlong,
    output: jbyteArray,
    output_end: jint,
    output_start: jint,
    input: jbyteArray,
    input_end: jint,
    input_start: jint,
) -> jlong {
    stream_op(
        env,
        receiver,
        table,
        handle,
        output,
        output_end,
        output_start,
        input,
        input_end,
        input_start,
        ZSTD_E_CONTINUE,
        ContextKind::Decompressor,
    )
}

#[no_mangle]
pub extern "C" fn Java_com_squareup_zstd_JniZstdCompressor_close(
    _env: *mut JNIEnv,
    _receiver: jobject,
    handle: jlong,
) {
    close_codec(handle, ContextKind::Compressor);
}

#[no_mangle]
pub extern "C" fn Java_com_squareup_zstd_JniZstdDecompressor_close(
    _env: *mut JNIEnv,
    _receiver: jobject,
    handle: jlong,
) {
    close_codec(handle, ContextKind::Decompressor);
}

#[no_mangle]
pub unsafe extern "C" fn msl_zstd_shutdown(env: *mut JNIEnv) -> c_int {
    if env.is_null() {
        return JNI_ERR;
    }
    let res = with_codecs(|_, map, metadata| {
        if map.values().any(|arc| std::sync::Arc::strong_count(arc) != 1)
            || LIVE_CONTEXTS.load(Ordering::SeqCst) != map.len()
        {
            return Err(());
        }
        let owned_meta = *metadata;
        *metadata = Metadata::empty();
        let drained: Vec<_> = map.drain().map(|(_, v)| v).collect();
        Ok((owned_meta, drained))
    });
    match res {
        Ok((mut owned_meta, drained)) => {
            drop(drained);
            delete_metadata(env, &mut owned_meta);
            JNI_OK
        }
        Err(()) => JNI_ERR,
    }
}

#[no_mangle]
pub extern "C" fn JNI_OnLoad_mslzstd(_vm: *mut JavaVM, _reserved: *mut c_void) -> jint {
    #[cfg(feature = "testing")]
    {
        test_hooks::LOAD_KIND.store(2, std::sync::atomic::Ordering::SeqCst);
    }
    JNI_VERSION_1_8
}

#[no_mangle]
pub unsafe extern "C" fn JNI_OnUnload_mslzstd(vm: *mut JavaVM, _reserved: *mut c_void) {
    let mut env_ptr: *mut c_void = ptr::null_mut();
    if let Some(get_env) = (*(*vm)).GetEnv {
        if get_env(vm, &mut env_ptr, JNI_VERSION_1_8) == JNI_OK {
            let _ = msl_zstd_shutdown(env_ptr as *mut JNIEnv);
        }
    }
}

#[cfg(not(feature = "static-jni"))]
#[no_mangle]
pub extern "C" fn JNI_OnLoad(vm: *mut JavaVM, reserved: *mut c_void) -> jint {
    let version = JNI_OnLoad_mslzstd(vm, reserved);
    #[cfg(feature = "testing")]
    {
        test_hooks::LOAD_KIND.store(1, std::sync::atomic::Ordering::SeqCst);
    }
    version
}

#[cfg(not(feature = "static-jni"))]
#[no_mangle]
pub unsafe extern "C" fn JNI_OnUnload(vm: *mut JavaVM, reserved: *mut c_void) {
    JNI_OnUnload_mslzstd(vm, reserved);
}

#[cfg(test)]
mod layout_tests {
    use super::*;
    use core::mem::{offset_of, size_of};

    #[test]
    fn zstd_jni_offsets_match_openjdk_header() {
        assert_eq!(size_of::<JNINativeInterface_>(), 1888);
        assert_eq!(offset_of!(JNIInvokeInterface_, GetEnv), 48);
        assert_eq!(offset_of!(JNINativeInterface_, FindClass), 48);
        assert_eq!(offset_of!(JNINativeInterface_, ThrowNew), 112);
        assert_eq!(offset_of!(JNINativeInterface_, NewGlobalRef), 168);
        assert_eq!(offset_of!(JNINativeInterface_, DeleteGlobalRef), 176);
        assert_eq!(offset_of!(JNINativeInterface_, DeleteLocalRef), 184);
        assert_eq!(offset_of!(JNINativeInterface_, IsSameObject), 192);
        assert_eq!(offset_of!(JNINativeInterface_, GetFieldID), 752);
        assert_eq!(offset_of!(JNINativeInterface_, SetIntField), 872);
        assert_eq!(offset_of!(JNINativeInterface_, NewStringUTF), 1336);
        assert_eq!(offset_of!(JNINativeInterface_, GetArrayLength), 1368);
        assert_eq!(offset_of!(JNINativeInterface_, GetByteArrayElements), 1472);
        assert_eq!(offset_of!(JNINativeInterface_, ReleaseByteArrayElements), 1536);
        assert_eq!(offset_of!(JNINativeInterface_, ExceptionCheck), 1824);
    }
}
