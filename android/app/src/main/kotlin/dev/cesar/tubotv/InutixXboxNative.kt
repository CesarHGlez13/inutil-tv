package dev.cesar.tubotv

import android.content.Context
import android.util.Log
import android.view.Surface

/**
 * Enlace nativo al shim SDL3 ({@code libSDL3.so}) que inyecta la
 * {@link Surface} de Flutter y arranca {@code SDL_main} en {@code libhakuxcore.so}.
 */
object InutixXboxNative {
    private const val TAG = "InutixXboxNative"

    @Volatile
    private var loaded = false

    fun ensureLoaded(context: Context? = null): Boolean {
        if (loaded) return true
        return try {
            System.loadLibrary("SDL3")
            val resolved = context?.let {
                InutixCoreLocator.resolveCoreFile(it, "libhakuxcore.so")
            }
            if (resolved != null && context != null &&
                !InutixCoreLocator.isBundledInNativeDir(context, resolved)
            ) {
                System.load(resolved.absolutePath)
                nativeSetCorePath(resolved.absolutePath)
                Log.i(TAG, "libhakuxcore.so loaded dynamically from ${resolved.absolutePath}")
            } else {
                System.loadLibrary("hakuxcore")
                nativeSetCorePath("")
            }
            loaded = true
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to load libhakuxcore.so: ${t.message}", t)
            false
        }
    }

    external fun nativeSetCorePath(corePath: String)
    external fun nativeSetSurface(surface: Surface, width: Int, height: Int): Boolean
    external fun nativeClearSurface()
    external fun nativeRequestQuit()
    external fun nativeRunMain(args: Array<String>): Int
}
