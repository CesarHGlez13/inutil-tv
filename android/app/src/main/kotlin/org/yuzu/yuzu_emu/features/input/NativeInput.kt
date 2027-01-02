package org.yuzu.yuzu_emu.features.input

import androidx.annotation.Keep
import org.yuzu.yuzu_emu.features.input.model.NativeAnalog
import org.yuzu.yuzu_emu.features.input.model.NativeButton

@Keep
interface YuzuInputDevice {
    fun getName(): String
    fun getGUID(): String
    fun getPort(): Int
    fun getSupportsVibration(): Boolean
    fun vibrate(intensity: Float)
    fun getAxes(): Array<Int> = arrayOf()
    fun hasKeys(keys: IntArray): BooleanArray = BooleanArray(0)
}

@Keep
object NativeInput {
    external fun isHandheldOnly(): Boolean
    external fun onGamePadButtonEvent(guid: String, port: Int, buttonId: Int, action: Int)
    external fun onGamePadAxisEvent(guid: String, port: Int, axis: Int, axisValue: Float)
    external fun onGamePadMotionEvent(
        guid: String,
        port: Int,
        deltaTimestamp: Long,
        xGyro: Float,
        yGyro: Float,
        zGyro: Float,
        xAccel: Float,
        yAccel: Float,
        zAccel: Float,
    )
    external fun onTouchPressed(fingerId: Int, xAxis: Float, yAxis: Float)
    external fun onTouchMoved(fingerId: Int, xAxis: Float, yAxis: Float)
    external fun onTouchReleased(fingerId: Int)

    fun onOverlayButtonEvent(port: Int, button: NativeButton, action: Int) =
        onOverlayButtonEventImpl(port, button.int, action)

    external fun onOverlayButtonEventImpl(port: Int, buttonId: Int, action: Int)

    fun onOverlayJoystickEvent(port: Int, stick: NativeAnalog, xAxis: Float, yAxis: Float) =
        onOverlayJoystickEventImpl(port, stick.int, xAxis, yAxis)

    external fun onOverlayJoystickEventImpl(
        port: Int,
        stickId: Int,
        xAxis: Float,
        yAxis: Float,
    )

    external fun reloadInputDevices()
    external fun loadInputProfiles()
    external fun resetControllerMappings(playerIndex: Int)

    fun connectControllers(playerIndex: Int, connected: Boolean = true) {
        val list = BooleanArray(8) { idx -> connected && idx <= playerIndex }
        connectControllersImpl(list)
    }

    external fun connectControllersImpl(connected: BooleanArray)
}
