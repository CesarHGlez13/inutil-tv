package org.yuzu.yuzu_emu.disk_shader_cache

import android.util.Log
import androidx.annotation.Keep
import org.yuzu.yuzu_emu.NativeLibrary

@Keep
object DiskShaderCacheProgress {
    @JvmStatic
    fun loadProgress(stage: Int, progress: Int, max: Int) {
        NativeLibrary.onShaderProgressCallback?.invoke(stage, progress, max)
        if (stage == LoadCallbackStage.Complete.ordinal || progress == max) {
            Log.i("InutixSwitchJNI", "Shader cache stage=$stage ($progress/$max)")
        }
    }

    @Keep
    enum class LoadCallbackStage {
        Prepare,
        Build,
        Complete,
    }
}
