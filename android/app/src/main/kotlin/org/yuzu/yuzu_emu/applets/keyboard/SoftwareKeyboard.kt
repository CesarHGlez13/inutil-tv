package org.yuzu.yuzu_emu.applets.keyboard

import android.app.AlertDialog
import android.text.InputFilter
import android.widget.EditText
import androidx.annotation.Keep
import org.yuzu.yuzu_emu.NativeLibrary
import java.io.Serializable

@Keep
object SoftwareKeyboard {
    @Volatile
    private var resultData: KeyboardData = KeyboardData(SwkbdResult.Cancel.ordinal, "")
    private val dataLock = Object()

    @JvmStatic
    fun executeNormal(config: KeyboardConfig): KeyboardData {
        val act = NativeLibrary.hostActivity.get()
        if (act == null || act.isFinishing) {
            return KeyboardData(SwkbdResult.Ok.ordinal, config.initial_text ?: "Inutix")
        }
        resultData = KeyboardData(SwkbdResult.Cancel.ordinal, "")
        act.runOnUiThread {
            try {
                val input = EditText(act).apply {
                    setText(config.initial_text ?: "")
                    hint = config.guide_text ?: config.sub_text ?: "Escribe aquí"
                    if (config.max_text_length > 0) {
                        filters = arrayOf(InputFilter.LengthFilter(config.max_text_length))
                    }
                }
                AlertDialog.Builder(act)
                    .setTitle(config.header_text?.takeIf { it.isNotBlank() } ?: "Teclado Switch")
                    .setView(input)
                    .setCancelable(!config.disable_cancel_button)
                    .setPositiveButton(config.ok_text?.takeIf { it.isNotBlank() } ?: "Aceptar") { _, _ ->
                        resultData = KeyboardData(
                            SwkbdResult.Ok.ordinal,
                            input.text?.toString() ?: "",
                        )
                        synchronized(dataLock) { dataLock.notifyAll() }
                    }
                    .setNegativeButton("Cancelar") { _, _ ->
                        resultData = KeyboardData(SwkbdResult.Cancel.ordinal, "")
                        synchronized(dataLock) { dataLock.notifyAll() }
                    }
                    .setOnCancelListener {
                        resultData = KeyboardData(SwkbdResult.Cancel.ordinal, "")
                        synchronized(dataLock) { dataLock.notifyAll() }
                    }
                    .show()
            } catch (_: Throwable) {
                resultData = KeyboardData(SwkbdResult.Ok.ordinal, config.initial_text ?: "Inutix")
                synchronized(dataLock) { dataLock.notifyAll() }
            }
        }
        synchronized(dataLock) {
            try {
                dataLock.wait(60_000L)
            } catch (_: InterruptedException) {
            }
        }
        return resultData
    }

    @JvmStatic
    fun executeInline(config: KeyboardConfig) {
        NativeLibrary.submitInlineKeyboardText(config.initial_text ?: "Inutix")
    }

    @Keep
    enum class SwkbdResult {
        Ok,
        Cancel,
    }

    @Keep
    data class KeyboardConfig(
        var ok_text: String? = null,
        var header_text: String? = null,
        var sub_text: String? = null,
        var guide_text: String? = null,
        var initial_text: String? = null,
        var left_optional_symbol_key: Short = 0,
        var right_optional_symbol_key: Short = 0,
        var max_text_length: Int = 0,
        var min_text_length: Int = 0,
        var initial_cursor_position: Int = 0,
        var type: Int = 0,
        var password_mode: Int = 0,
        var text_draw_type: Int = 0,
        var key_disable_flags: Int = 0,
        var use_blur_background: Boolean = false,
        var enable_backspace_button: Boolean = false,
        var enable_return_button: Boolean = false,
        var disable_cancel_button: Boolean = false,
    ) : Serializable

    @Keep
    data class KeyboardData(var result: Int, var text: String)
}
