#![allow(non_camel_case_types, non_snake_case, dead_code)]

use core::ffi::{c_char, c_int, c_void};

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
pub type jbooleanArray = jarray;
pub type jbyteArray = jarray;
pub type jcharArray = jarray;
pub type jshortArray = jarray;
pub type jintArray = jarray;
pub type jlongArray = jarray;
pub type jfloatArray = jarray;
pub type jdoubleArray = jarray;
pub type jobjectArray = jarray;
pub type jweak = jobject;

pub type jfieldID = *mut c_void;
pub type jmethodID = *mut c_void;

pub const JNI_FALSE: jboolean = 0;
pub const JNI_TRUE: jboolean = 1;

pub const JNI_OK: jint = 0;
pub const JNI_ERR: jint = -1;
pub const JNI_EDETACHED: jint = -2;
pub const JNI_EVERSION: jint = -3;

pub const JNI_COMMIT: jint = 1;
pub const JNI_ABORT: jint = 2;

pub const JNI_VERSION_1_8: jint = 0x0001_0008;

#[repr(C)]
#[derive(Copy, Clone)]
pub union jvalue {
    pub z: jboolean,
    pub b: jbyte,
    pub c: jchar,
    pub s: jshort,
    pub i: jint,
    pub j: jlong,
    pub f: jfloat,
    pub d: jdouble,
    pub l: jobject,
}

impl Default for jvalue {
    fn default() -> Self {
        Self { j: 0 }
    }
}

#[repr(C)]
pub struct JavaVMOption {
    pub optionString: *mut c_char,
    pub extraInfo: *mut c_void,
}

#[repr(C)]
pub struct JavaVMInitArgs {
    pub version: jint,
    pub nOptions: jint,
    pub options: *mut JavaVMOption,
    pub ignoreUnrecognized: jboolean,
}

#[repr(C)]
pub struct JNINativeMethod {
    pub name: *mut c_char,
    pub signature: *mut c_char,
    pub fnPtr: *mut c_void,
}

pub type JNIEnv = *const JNINativeInterface_;
pub type JavaVM = *const JNIInvokeInterface_;

type Op = Option<unsafe extern "C" fn()>;

#[repr(C)]
pub struct JNIInvokeInterface_ {
    pub reserved0: *mut c_void,
    pub reserved1: *mut c_void,
    pub reserved2: *mut c_void,
    pub DestroyJavaVM: Option<unsafe extern "C" fn(vm: *mut JavaVM) -> jint>,
    pub AttachCurrentThread:
        Option<unsafe extern "C" fn(vm: *mut JavaVM, penv: *mut *mut c_void, args: *mut c_void) -> jint>,
    pub DetachCurrentThread: Option<unsafe extern "C" fn(vm: *mut JavaVM) -> jint>,
    pub GetEnv: Option<unsafe extern "C" fn(vm: *mut JavaVM, penv: *mut *mut c_void, version: jint) -> jint>,
    pub AttachCurrentThreadAsDaemon:
        Option<unsafe extern "C" fn(vm: *mut JavaVM, penv: *mut *mut c_void, args: *mut c_void) -> jint>,
}

/// Exact C ABI layout of OpenJDK `struct JNINativeInterface_` on 64-bit LP64 (236 slots = 1888 bytes).
#[repr(C)]
pub struct JNINativeInterface_ {
    pub reserved0: *mut c_void,
    pub reserved1: *mut c_void,
    pub reserved2: *mut c_void,
    pub reserved3: *mut c_void,
    pub GetVersion: Op,                                                     // 4
    pub DefineClass: Op,                                                    // 5
    pub FindClass: Option<unsafe extern "C" fn(*mut JNIEnv, *const c_char) -> jclass>, // 6
    pub FromReflectedMethod: Op,                                            // 7
    pub FromReflectedField: Op,                                             // 8
    pub ToReflectedMethod: Op,                                              // 9
    pub GetSuperclass: Op,                                                  // 10
    pub IsAssignableFrom: Op,                                               // 11
    pub ToReflectedField: Op,                                               // 12
    pub Throw: Op,                                                          // 13
    pub ThrowNew: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char) -> jint>, // 14
    pub ExceptionOccurred: Option<unsafe extern "C" fn(*mut JNIEnv) -> jthrowable>, // 15
    pub ExceptionDescribe: Option<unsafe extern "C" fn(*mut JNIEnv)>,       // 16
    pub ExceptionClear: Option<unsafe extern "C" fn(*mut JNIEnv)>,          // 17
    pub FatalError: Op,                                                     // 18
    pub PushLocalFrame: Option<unsafe extern "C" fn(*mut JNIEnv, jint) -> jint>, // 19
    pub PopLocalFrame: Option<unsafe extern "C" fn(*mut JNIEnv, jobject) -> jobject>, // 20
    pub NewGlobalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject) -> jobject>, // 21
    pub DeleteGlobalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject)>, // 22
    pub DeleteLocalRef: Option<unsafe extern "C" fn(*mut JNIEnv, jobject)>, // 23
    pub IsSameObject: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jobject) -> jboolean>, // 24
    pub NewLocalRef: Op,                                                    // 25
    pub EnsureLocalCapacity: Op,                                            // 26
    pub AllocObject: Op,                                                    // 27
    pub NewObject: Op,                                                      // 28
    pub NewObjectV: Op,                                                     // 29
    pub NewObjectA: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, jmethodID, *const jvalue) -> jobject>, // 30
    pub GetObjectClass: Option<unsafe extern "C" fn(*mut JNIEnv, jobject) -> jclass>, // 31
    pub IsInstanceOf: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jclass) -> jboolean>, // 32
    pub GetMethodID: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char, *const c_char) -> jmethodID>, // 33
    pub CallObjectMethod: Op,                                               // 34
    pub CallObjectMethodV: Op,                                              // 35
    pub CallObjectMethodA: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jmethodID, *const jvalue) -> jobject>, // 36
    pub CallBooleanMethod: Op,                                              // 37
    pub CallBooleanMethodV: Op,                                             // 38
    pub CallBooleanMethodA: Op,                                             // 39
    pub CallByteMethod: Op,                                                 // 40
    pub CallByteMethodV: Op,                                                // 41
    pub CallByteMethodA: Op,                                                // 42
    pub CallCharMethod: Op,                                                 // 43
    pub CallCharMethodV: Op,                                                // 44
    pub CallCharMethodA: Op,                                                // 45
    pub CallShortMethod: Op,                                                // 46
    pub CallShortMethodV: Op,                                               // 47
    pub CallShortMethodA: Op,                                               // 48
    pub CallIntMethod: Op,                                                  // 49
    pub CallIntMethodV: Op,                                                 // 50
    pub CallIntMethodA: Op,                                                 // 51
    pub CallLongMethod: Op,                                                 // 52
    pub CallLongMethodV: Op,                                                // 53
    pub CallLongMethodA: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jmethodID, *const jvalue) -> jlong>, // 54
    pub CallFloatMethod: Op,                                                // 55
    pub CallFloatMethodV: Op,                                               // 56
    pub CallFloatMethodA: Op,                                               // 57
    pub CallDoubleMethod: Op,                                               // 58
    pub CallDoubleMethodV: Op,                                              // 59
    pub CallDoubleMethodA: Op,                                              // 60
    pub CallVoidMethod: Op,                                                 // 61
    pub CallVoidMethodV: Op,                                                // 62
    pub CallVoidMethodA: Op,                                                // 63
    pub CallNonvirtualObjectMethod: Op,                                     // 64
    pub CallNonvirtualObjectMethodV: Op,                                    // 65
    pub CallNonvirtualObjectMethodA: Op,                                    // 66
    pub CallNonvirtualBooleanMethod: Op,                                    // 67
    pub CallNonvirtualBooleanMethodV: Op,                                   // 68
    pub CallNonvirtualBooleanMethodA: Op,                                   // 69
    pub CallNonvirtualByteMethod: Op,                                       // 70
    pub CallNonvirtualByteMethodV: Op,                                      // 71
    pub CallNonvirtualByteMethodA: Op,                                      // 72
    pub CallNonvirtualCharMethod: Op,                                       // 73
    pub CallNonvirtualCharMethodV: Op,                                      // 74
    pub CallNonvirtualCharMethodA: Op,                                      // 75
    pub CallNonvirtualShortMethod: Op,                                      // 76
    pub CallNonvirtualShortMethodV: Op,                                     // 77
    pub CallNonvirtualShortMethodA: Op,                                     // 78
    pub CallNonvirtualIntMethod: Op,                                        // 79
    pub CallNonvirtualIntMethodV: Op,                                       // 80
    pub CallNonvirtualIntMethodA: Op,                                       // 81
    pub CallNonvirtualLongMethod: Op,                                       // 82
    pub CallNonvirtualLongMethodV: Op,                                      // 83
    pub CallNonvirtualLongMethodA: Op,                                      // 84
    pub CallNonvirtualFloatMethod: Op,                                      // 85
    pub CallNonvirtualFloatMethodV: Op,                                     // 86
    pub CallNonvirtualFloatMethodA: Op,                                     // 87
    pub CallNonvirtualDoubleMethod: Op,                                     // 88
    pub CallNonvirtualDoubleMethodV: Op,                                    // 89
    pub CallNonvirtualDoubleMethodA: Op,                                    // 90
    pub CallNonvirtualVoidMethod: Op,                                       // 91
    pub CallNonvirtualVoidMethodV: Op,                                      // 92
    pub CallNonvirtualVoidMethodA: Op,                                      // 93
    pub GetFieldID: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char, *const c_char) -> jfieldID>, // 94
    pub GetObjectField: Op,                                                 // 95
    pub GetBooleanField: Op,                                                // 96
    pub GetByteField: Op,                                                   // 97
    pub GetCharField: Op,                                                   // 98
    pub GetShortField: Op,                                                  // 99
    pub GetIntField: Op,                                                    // 100
    pub GetLongField: Op,                                                   // 101
    pub GetFloatField: Op,                                                  // 102
    pub GetDoubleField: Op,                                                 // 103
    pub SetObjectField: Op,                                                 // 104
    pub SetBooleanField: Op,                                                // 105
    pub SetByteField: Op,                                                   // 106
    pub SetCharField: Op,                                                   // 107
    pub SetShortField: Op,                                                  // 108
    pub SetIntField: Option<unsafe extern "C" fn(*mut JNIEnv, jobject, jfieldID, jint)>, // 109
    pub SetLongField: Op,                                                   // 110
    pub SetFloatField: Op,                                                  // 111
    pub SetDoubleField: Op,                                                 // 112
    pub GetStaticMethodID: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const c_char, *const c_char) -> jmethodID>, // 113
    pub CallStaticObjectMethod: Op,                                         // 114
    pub CallStaticObjectMethodV: Op,                                        // 115
    pub CallStaticObjectMethodA: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, jmethodID, *const jvalue) -> jobject>, // 116
    pub CallStaticBooleanMethod: Op,                                        // 117
    pub CallStaticBooleanMethodV: Op,                                       // 118
    pub CallStaticBooleanMethodA: Op,                                       // 119
    pub CallStaticByteMethod: Op,                                           // 120
    pub CallStaticByteMethodV: Op,                                          // 121
    pub CallStaticByteMethodA: Op,                                          // 122
    pub CallStaticCharMethod: Op,                                           // 123
    pub CallStaticCharMethodV: Op,                                          // 124
    pub CallStaticCharMethodA: Op,                                          // 125
    pub CallStaticShortMethod: Op,                                          // 126
    pub CallStaticShortMethodV: Op,                                         // 127
    pub CallStaticShortMethodA: Op,                                         // 128
    pub CallStaticIntMethod: Op,                                            // 129
    pub CallStaticIntMethodV: Op,                                           // 130
    pub CallStaticIntMethodA: Op,                                           // 131
    pub CallStaticLongMethod: Op,                                           // 132
    pub CallStaticLongMethodV: Op,                                          // 133
    pub CallStaticLongMethodA: Op,                                          // 134
    pub CallStaticFloatMethod: Op,                                          // 135
    pub CallStaticFloatMethodV: Op,                                         // 136
    pub CallStaticFloatMethodA: Op,                                         // 137
    pub CallStaticDoubleMethod: Op,                                         // 138
    pub CallStaticDoubleMethodV: Op,                                        // 139
    pub CallStaticDoubleMethodA: Op,                                        // 140
    pub CallStaticVoidMethod: Op,                                           // 141
    pub CallStaticVoidMethodV: Op,                                          // 142
    pub CallStaticVoidMethodA: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, jmethodID, *const jvalue)>, // 143
    pub GetStaticFieldID: Op,                                               // 144
    pub GetStaticObjectField: Op,                                           // 145
    pub GetStaticBooleanField: Op,                                          // 146
    pub GetStaticByteField: Op,                                             // 147
    pub GetStaticCharField: Op,                                             // 148
    pub GetStaticShortField: Op,                                            // 149
    pub GetStaticIntField: Op,                                              // 150
    pub GetStaticLongField: Op,                                             // 151
    pub GetStaticFloatField: Op,                                            // 152
    pub GetStaticDoubleField: Op,                                           // 153
    pub SetStaticObjectField: Op,                                           // 154
    pub SetStaticBooleanField: Op,                                          // 155
    pub SetStaticByteField: Op,                                             // 156
    pub SetStaticCharField: Op,                                             // 157
    pub SetStaticShortField: Op,                                            // 158
    pub SetStaticIntField: Op,                                              // 159
    pub SetStaticLongField: Op,                                             // 160
    pub SetStaticFloatField: Op,                                            // 161
    pub SetStaticDoubleField: Op,                                           // 162
    pub NewString: Op,                                                      // 163
    pub GetStringLength: Op,                                                // 164
    pub GetStringChars: Op,                                                 // 165
    pub ReleaseStringChars: Op,                                             // 166
    pub NewStringUTF: Option<unsafe extern "C" fn(*mut JNIEnv, *const c_char) -> jstring>, // 167
    pub GetStringUTFLength: Op,                                             // 168
    pub GetStringUTFChars: Op,                                              // 169
    pub ReleaseStringUTFChars: Op,                                          // 170
    pub GetArrayLength: Option<unsafe extern "C" fn(*mut JNIEnv, jarray) -> jsize>, // 171
    pub NewObjectArray: Option<unsafe extern "C" fn(*mut JNIEnv, jsize, jclass, jobject) -> jobjectArray>, // 172
    pub GetObjectArrayElement: Op,                                          // 173
    pub SetObjectArrayElement: Option<unsafe extern "C" fn(*mut JNIEnv, jobjectArray, jsize, jobject)>, // 174
    pub NewBooleanArray: Op,                                                // 175
    pub NewByteArray: Option<unsafe extern "C" fn(*mut JNIEnv, jsize) -> jbyteArray>, // 176
    pub NewCharArray: Op,                                                   // 177
    pub NewShortArray: Op,                                                  // 178
    pub NewIntArray: Op,                                                    // 179
    pub NewLongArray: Op,                                                   // 180
    pub NewFloatArray: Op,                                                  // 181
    pub NewDoubleArray: Op,                                                 // 182
    pub GetBooleanArrayElements: Op,                                        // 183
    pub GetByteArrayElements: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, *mut jboolean) -> *mut jbyte>, // 184
    pub GetCharArrayElements: Op,                                           // 185
    pub GetShortArrayElements: Op,                                          // 186
    pub GetIntArrayElements: Op,                                            // 187
    pub GetLongArrayElements: Op,                                           // 188
    pub GetFloatArrayElements: Op,                                          // 189
    pub GetDoubleArrayElements: Op,                                         // 190
    pub ReleaseBooleanArrayElements: Op,                                    // 191
    pub ReleaseByteArrayElements: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, *mut jbyte, jint)>, // 192
    pub ReleaseCharArrayElements: Op,                                       // 193
    pub ReleaseShortArrayElements: Op,                                      // 194
    pub ReleaseIntArrayElements: Op,                                        // 195
    pub ReleaseLongArrayElements: Op,                                       // 196
    pub ReleaseFloatArrayElements: Op,                                      // 197
    pub ReleaseDoubleArrayElements: Op,                                     // 198
    pub GetBooleanArrayRegion: Op,                                          // 199
    pub GetByteArrayRegion: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, jsize, jsize, *mut jbyte)>, // 200
    pub GetCharArrayRegion: Op,                                             // 201
    pub GetShortArrayRegion: Op,                                            // 202
    pub GetIntArrayRegion: Op,                                              // 203
    pub GetLongArrayRegion: Op,                                             // 204
    pub GetFloatArrayRegion: Op,                                            // 205
    pub GetDoubleArrayRegion: Op,                                           // 206
    pub SetBooleanArrayRegion: Op,                                          // 207
    pub SetByteArrayRegion: Option<unsafe extern "C" fn(*mut JNIEnv, jbyteArray, jsize, jsize, *const jbyte)>, // 208
    pub SetCharArrayRegion: Op,                                             // 209
    pub SetShortArrayRegion: Op,                                            // 210
    pub SetIntArrayRegion: Op,                                              // 211
    pub SetLongArrayRegion: Op,                                             // 212
    pub SetFloatArrayRegion: Op,                                            // 213
    pub SetDoubleArrayRegion: Op,                                           // 214
    pub RegisterNatives: Option<unsafe extern "C" fn(*mut JNIEnv, jclass, *const JNINativeMethod, jint) -> jint>, // 215
    pub UnregisterNatives: Op,                                              // 216
    pub MonitorEnter: Op,                                                   // 217
    pub MonitorExit: Op,                                                    // 218
    pub GetJavaVM: Op,                                                      // 219
    pub GetStringRegion: Op,                                                // 220
    pub GetStringUTFRegion: Op,                                             // 221
    pub GetPrimitiveArrayCritical: Op,                                      // 222
    pub ReleasePrimitiveArrayCritical: Op,                                  // 223
    pub GetStringCritical: Op,                                              // 224
    pub ReleaseStringCritical: Op,                                          // 225
    pub NewWeakGlobalRef: Op,                                               // 226
    pub DeleteWeakGlobalRef: Op,                                            // 227
    pub ExceptionCheck: Option<unsafe extern "C" fn(*mut JNIEnv) -> jboolean>, // 228
    pub NewDirectByteBuffer: Op,                                            // 229
    pub GetDirectBufferAddress: Op,                                         // 230
    pub GetDirectBufferCapacity: Op,                                        // 231
    pub GetObjectRefType: Op,                                               // 232
    pub GetModule: Op,                                                      // 233
    pub IsVirtualThread: Op,                                                // 234
    pub GetStringUTFLengthAsLong: Op,                                       // 235
}

pub const SIZEOF_JNI_NATIVE_INTERFACE: usize = core::mem::size_of::<JNINativeInterface_>();
const _: () = assert!(SIZEOF_JNI_NATIVE_INTERFACE == 236 * core::mem::size_of::<*mut c_void>());

pub type ms_create_vm_fn =
    Option<unsafe extern "C" fn(vm: *mut *mut JavaVM, env: *mut *mut c_void, args: *mut c_void) -> jint>;
pub type c_size_t = usize;
pub type ms_c_int = c_int;

#[cfg(test)]
mod layout_tests {
    use super::*;
    use core::mem::{offset_of, size_of};

    #[test]
    fn jni_vtable_offsets_match_openjdk_header() {
        assert_eq!(size_of::<JavaVMOption>(), 16);
        assert_eq!(size_of::<JavaVMInitArgs>(), 24);
        assert_eq!(size_of::<JNINativeInterface_>(), 1888);

        assert_eq!(offset_of!(JNIInvokeInterface_, DestroyJavaVM), 24);
        assert_eq!(offset_of!(JNIInvokeInterface_, AttachCurrentThread), 32);
        assert_eq!(offset_of!(JNIInvokeInterface_, DetachCurrentThread), 40);
        assert_eq!(offset_of!(JNIInvokeInterface_, GetEnv), 48);

        assert_eq!(offset_of!(JNINativeInterface_, FindClass), 48);
        assert_eq!(offset_of!(JNINativeInterface_, ThrowNew), 112);
        assert_eq!(offset_of!(JNINativeInterface_, ExceptionOccurred), 120);
        assert_eq!(offset_of!(JNINativeInterface_, ExceptionDescribe), 128);
        assert_eq!(offset_of!(JNINativeInterface_, ExceptionClear), 136);
        assert_eq!(offset_of!(JNINativeInterface_, PushLocalFrame), 152);
        assert_eq!(offset_of!(JNINativeInterface_, PopLocalFrame), 160);
        assert_eq!(offset_of!(JNINativeInterface_, NewGlobalRef), 168);
        assert_eq!(offset_of!(JNINativeInterface_, DeleteGlobalRef), 176);
        assert_eq!(offset_of!(JNINativeInterface_, DeleteLocalRef), 184);
        assert_eq!(offset_of!(JNINativeInterface_, IsSameObject), 192);
        assert_eq!(offset_of!(JNINativeInterface_, NewObjectA), 240);
        assert_eq!(offset_of!(JNINativeInterface_, GetObjectClass), 248);
        assert_eq!(offset_of!(JNINativeInterface_, IsInstanceOf), 256);
        assert_eq!(offset_of!(JNINativeInterface_, GetMethodID), 264);
        assert_eq!(offset_of!(JNINativeInterface_, CallObjectMethodA), 288);
        assert_eq!(offset_of!(JNINativeInterface_, CallLongMethodA), 432);
        assert_eq!(offset_of!(JNINativeInterface_, GetFieldID), 752);
        assert_eq!(offset_of!(JNINativeInterface_, SetIntField), 872);
        assert_eq!(offset_of!(JNINativeInterface_, GetStaticMethodID), 904);
        assert_eq!(offset_of!(JNINativeInterface_, CallStaticObjectMethodA), 928);
        assert_eq!(offset_of!(JNINativeInterface_, NewStringUTF), 1336);
        assert_eq!(offset_of!(JNINativeInterface_, GetArrayLength), 1368);
        assert_eq!(offset_of!(JNINativeInterface_, NewObjectArray), 1376);
        assert_eq!(offset_of!(JNINativeInterface_, SetObjectArrayElement), 1392);
        assert_eq!(offset_of!(JNINativeInterface_, NewByteArray), 1408);
        assert_eq!(offset_of!(JNINativeInterface_, GetByteArrayElements), 1472);
        assert_eq!(offset_of!(JNINativeInterface_, ReleaseByteArrayElements), 1536);
        assert_eq!(offset_of!(JNINativeInterface_, GetByteArrayRegion), 1600);
        assert_eq!(offset_of!(JNINativeInterface_, SetByteArrayRegion), 1664);
        assert_eq!(offset_of!(JNINativeInterface_, RegisterNatives), 1720);
        assert_eq!(offset_of!(JNINativeInterface_, ExceptionCheck), 1824);
    }
}
