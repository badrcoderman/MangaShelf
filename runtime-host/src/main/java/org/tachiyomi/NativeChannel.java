package org.tachiyomi;

/** Clean-room JNI declaration bound by MSJavaRuntime.c (Java_org_tachiyomi_NativeChannel_call_1utf8). */
public final class NativeChannel {
    private NativeChannel() {}
    public static native void call_utf8(byte[] topicUtf8, byte[] contentUtf8);
}
