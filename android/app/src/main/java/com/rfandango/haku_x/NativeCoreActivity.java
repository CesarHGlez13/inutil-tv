package com.rfandango.haku_x;

import androidx.annotation.Keep;

/**
 * Puentes JNI estáticos exactos requeridos por {@code libhakuxcore.so} (hakuX 1.3.0).
 * No renombrar ni mover: los símbolos nativos están vinculados a
 * {@code Java_com_rfandango_haku_1x_NativeCoreActivity_*}.
 */
@Keep
public final class NativeCoreActivity {
    private NativeCoreActivity() {}

    public static native void nativeSetOverlayPad(
        int digitalMask,
        int analogButtonsMask,
        float lx,
        float ly,
        float rx,
        float ry,
        float lt,
        float rt
    );

    public static native void nativeSetPad(
        int port,
        int digitalMask,
        long analogPacked,
        int lx,
        int ly,
        int rx,
        int ry
    );

    public static native void nativeSetPads(int mask);

    public static native void nativeSetPaused(boolean paused);

    public static native String nativeSaveState(String path);

    public static native String nativeStateCheck(String path);

    public static native boolean nativeStatesAvailable();

    public static native void nativeSetCheat(int index, boolean enabled);

    public static native float[] nativeGetFrameStats();

    public static native boolean nativeGetFrameShown();

    public static native String nativeGetFatal();

    public static native int nativeGetFatalKind();

    public static native boolean nativeGetQuit();

    public static native int nativeGetRumble(int port);
}
