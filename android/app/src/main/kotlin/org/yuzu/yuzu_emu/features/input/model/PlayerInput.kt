package org.yuzu.yuzu_emu.features.input.model

import androidx.annotation.Keep

@Keep
data class PlayerInput(
    var connected: Boolean,
    var buttons: Array<String>,
    var analogs: Array<String>,
    var motions: Array<String>,
    var vibrationEnabled: Boolean,
    var vibrationStrength: Int,
    var bodyColorLeft: Long,
    var bodyColorRight: Long,
    var buttonColorLeft: Long,
    var buttonColorRight: Long,
    var profileName: String,
    var useSystemVibrator: Boolean,
)

@Keep
enum class NativeButton(val int: Int) {
    A(0),
    B(1),
    X(2),
    Y(3),
    LStick(4),
    RStick(5),
    L(6),
    R(7),
    ZL(8),
    ZR(9),
    Plus(10),
    Minus(11),
    DLeft(12),
    DUp(13),
    DRight(14),
    DDown(15),
    SLLeft(16),
    SRLeft(17),
    Home(18),
    Capture(19),
    SLRight(20),
    SRRight(21),
}

@Keep
enum class NativeAnalog(val int: Int) {
    LStick(0),
    RStick(1),
}
