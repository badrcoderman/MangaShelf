package org.tachiyomi;

/** Clean-room JNI declaration bound by MSJavaRuntime.c (Java_org_tachiyomi_NativeNet_call_1utf8). */
public final class NativeNet {
    private NativeNet() {}
    public static native byte[][] call_utf8(byte[] jsonUtf8, Object buffer);
}
