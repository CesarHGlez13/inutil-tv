package org.yuzu.yuzu_emu.utils

import androidx.annotation.Keep

@Keep
object NativeConfig {
    external fun initializeGlobalConfig()
    external fun unloadGlobalConfig()
    external fun reloadGlobalConfig()
    external fun saveGlobalConfig()
    external fun getBoolean(key: String, needGlobal: Boolean): Boolean
    external fun setBoolean(key: String, value: Boolean)
    external fun getInt(key: String, needGlobal: Boolean): Int
    external fun setInt(key: String, value: Int)
    external fun getFloat(key: String, needGlobal: Boolean): Float
    external fun setFloat(key: String, value: Float)
    external fun getString(key: String, needGlobal: Boolean): String
    external fun setString(key: String, value: String)
}
