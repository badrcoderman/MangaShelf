pub mod app_engine;
pub mod archive;
pub mod bridge;
pub mod java_bridge;
pub mod java_runtime;
pub mod jni_sys;

pub use app_engine::*;
pub use archive::*;
pub use bridge::*;
pub use java_bridge::*;
pub use java_runtime::*;

// The embedded iOS engine links one Rust staticlib; keep the codec JNI crate's
// exported entrypoints reachable so they are not dropped from the archive.
#[cfg(feature = "embedded-zstd")]
#[no_mangle]
pub extern "C" fn ms_embedded_zstd_keepalive() -> usize {
    let exports: [*const (); 12] = [
        mslzstd_jni::JNI_OnLoad_mslzstd as *const (),
        mslzstd_jni::JNI_OnUnload_mslzstd as *const (),
        mslzstd_jni::msl_zstd_shutdown as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdKt_createJniZstd as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdKt_jniGetErrorName as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdKt_createZstdCompressor as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdKt_createZstdDecompressor as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdCompressor_setParameter as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdCompressor_compressStream2 as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdCompressor_close as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdDecompressor_decompressStream as *const (),
        mslzstd_jni::Java_com_squareup_zstd_JniZstdDecompressor_close as *const (),
    ];
    core::hint::black_box(exports);
    exports.len()
}
