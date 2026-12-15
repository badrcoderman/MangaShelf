use core::ffi::{c_char, c_int};

#[cfg(feature = "app-engine")]
use crate::java_bridge::ms_java_bridge_install;
#[cfg(feature = "app-engine")]
use crate::java_runtime::{ms_java_start_config, MS_JAVA_ARGUMENT, MS_JAVA_OK};
#[cfg(feature = "app-engine")]
use crate::jni_sys::{jint, JavaVM};
#[cfg(feature = "app-engine")]
use core::ffi::c_void;

#[cfg(feature = "app-engine")]
extern "C" {
    fn JNI_CreateJavaVM(vm: *mut *mut JavaVM, penv: *mut *mut c_void, args: *mut c_void) -> jint;
}

#[no_mangle]
pub extern "C" fn ms_app_engine_is_compiled() -> c_int {
    if cfg!(feature = "app-engine") {
        1
    } else {
        0
    }
}

#[no_mangle]
pub unsafe extern "C" fn ms_app_engine_start(
    java_home: *const c_char,
    classpath: *const c_char,
    temporary_directory: *const c_char,
) -> c_int {
    #[cfg(feature = "app-engine")]
    {
        if temporary_directory.is_null() || *temporary_directory == 0 {
            return MS_JAVA_ARGUMENT;
        }
        let result = ms_java_start_config(
            Some(JNI_CreateJavaVM),
            classpath,
            java_home,
            temporary_directory,
            b"\0".as_ptr() as *const c_char,
        );
        if result != MS_JAVA_OK {
            return result;
        }
        let bridge_res = ms_java_bridge_install(
            b"mangashelf/host/SourceRuntime\0".as_ptr() as *const c_char,
            b"dispatch\0".as_ptr() as *const c_char,
        );
        if bridge_res == 0 {
            0
        } else {
            100 + bridge_res
        }
    }
    #[cfg(not(feature = "app-engine"))]
    {
        let _ = (java_home, classpath, temporary_directory);
        4 /* MS_JAVA_NOT_STARTED: this build contains no linked VM. */
    }
}
