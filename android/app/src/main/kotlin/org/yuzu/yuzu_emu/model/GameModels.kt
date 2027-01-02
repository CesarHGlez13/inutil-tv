package org.yuzu.yuzu_emu.model

import androidx.annotation.Keep

@Keep
data class GameDir(
    val uriString: String,
    var deepScan: Boolean,
)

@Keep
class Game(
    val title: String = "",
    val path: String = "",
    val programId: String = "",
    val developer: String = "",
    var version: String = "",
    val isHomebrew: Boolean = false,
)

@Keep
data class Patch(
    var enabled: Boolean,
    val name: String,
    val version: String,
    val type: Int,
    val programId: String,
    val titleId: String,
    val numericVersion: Long = 0,
    val source: Int = 0,
)
