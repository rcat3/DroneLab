package io.github.rcat3.dronelab.hivesight

import android.view.KeyEvent
import org.json.JSONArray
import org.json.JSONObject

/**
 * What a controller's button can mean to HiveSight. Everything is built on these; a button is only ever "mapped to" one.
 * Whatever sends key events (a gamepad, a keyboard-mode remote, a Bluetooth keyboard) can be mapped.
 */
enum class ButtonIntent(val label: String, val about: String) {
    UP("Up", "moves up (a choice's highlight, or a control in a menu)"),
    DOWN("Down", "moves down"),
    LEFT("Left", "moves left (or lowers a slider)"),
    RIGHT("Right", "moves right (or raises a slider)"),
    CONFIRM("Select", "picks the highlighted option, or presses the highlighted control"),
    RECENTER("Face forward", "takes where you look as straight ahead"),
    MENU("Menu", "opens the player's controls; closes them again"),
}

/** Which key codes mean which [ButtonIntent]; kept on the phone, with a default that suits most gamepads. */
object Controls {
    private const val KEY = "controls"

    val defaults: Map<ButtonIntent, Set<Int>> = mapOf(
        ButtonIntent.UP to setOf(KeyEvent.KEYCODE_DPAD_UP),
        ButtonIntent.DOWN to setOf(KeyEvent.KEYCODE_DPAD_DOWN),
        ButtonIntent.LEFT to setOf(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_BUTTON_L1),
        ButtonIntent.RIGHT to setOf(KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_BUTTON_R1),
        ButtonIntent.CONFIRM to setOf(KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_BUTTON_1, KeyEvent.KEYCODE_SPACE),
        ButtonIntent.RECENTER to setOf(KeyEvent.KEYCODE_BUTTON_Y, KeyEvent.KEYCODE_BUTTON_X),
        ButtonIntent.MENU to setOf(KeyEvent.KEYCODE_BUTTON_START),
    )

    /** The arrow key an intent stands for in a menu (dialogs know only those); MENU closes, as Back does. */
    fun menuKey(i: ButtonIntent): Int = when (i) {
        ButtonIntent.UP -> KeyEvent.KEYCODE_DPAD_UP
        ButtonIntent.DOWN -> KeyEvent.KEYCODE_DPAD_DOWN
        ButtonIntent.LEFT -> KeyEvent.KEYCODE_DPAD_LEFT
        ButtonIntent.RIGHT -> KeyEvent.KEYCODE_DPAD_RIGHT
        ButtonIntent.CONFIRM -> KeyEvent.KEYCODE_DPAD_CENTER
        ButtonIntent.MENU -> KeyEvent.KEYCODE_BACK
        ButtonIntent.RECENTER -> 0
    }

    @Volatile private var map: Map<ButtonIntent, Set<Int>>? = null

    /** Keys that are never taken: they belong to the phone. */
    fun reserved(code: Int) = code == KeyEvent.KEYCODE_BACK || code == KeyEvent.KEYCODE_HOME ||
        code == KeyEvent.KEYCODE_POWER || code == KeyEvent.KEYCODE_APP_SWITCH

    fun current(): Map<ButtonIntent, Set<Int>> =
        map ?: parse(Params.prefs()?.getString(KEY, null)).also { map = it }

    /** The intent a key means, or null if it isn't mapped (so the phone keeps it). */
    fun intentFor(code: Int): ButtonIntent? = if (reserved(code)) null else current().entries.firstOrNull { code in it.value }?.key

    /** Makes [code] mean [intent] and nothing else. */
    fun assign(intent: ButtonIntent, code: Int) {
        if (reserved(code)) return
        save(current().mapValues { (i, s) -> if (i == intent) s + code else s - code })
    }

    /** Takes every button off [intent]. */
    fun clear(intent: ButtonIntent) = save(current().mapValues { (i, s) -> if (i == intent) emptySet() else s })

    fun reset() = save(defaults)

    private fun save(m: Map<ButtonIntent, Set<Int>>) {
        map = m
        Params.prefs()?.edit()?.putString(KEY, toJson(m))?.apply()
    }

    /** What is stored → a mapping. Anything missing or unreadable falls back to the default for that intent. */
    fun parse(text: String?): Map<ButtonIntent, Set<Int>> {
        val j = try { if (text.isNullOrBlank()) null else JSONObject(text) } catch (_: Exception) { null }
        return ButtonIntent.values().associateWith { i ->
            val a = j?.optJSONArray(i.name)
            if (a == null) defaults.getValue(i) else (0 until a.length()).map { a.optInt(it, -1) }.filter { it > 0 && !reserved(it) }.toSet()
        }
    }

    fun toJson(m: Map<ButtonIntent, Set<Int>>): String =
        JSONObject().also { o -> for ((i, s) in m) o.put(i.name, JSONArray(s.sorted())) }.toString()

    /** "BUTTON_A" for a key code. */
    fun keyName(code: Int): String = KeyEvent.keyCodeToString(code).removePrefix("KEYCODE_")

    /** Set while a menu key is being handed to a dialog, so that it isn't translated twice. */
    @Volatile var handing = false

    /**
     * Lets a controller drive [d]: a mapped button goes in as the arrow, select or back key it stands for, so that focus
     * moves between the dialog's controls and sliders move, whatever key codes the controller sends.
     */
    fun drive(d: android.app.Dialog) {
        d.setOnKeyListener { _, code, ev ->
            val intent = if (handing) null else intentFor(code)
            val to = intent?.let { menuKey(it) } ?: 0
            if (to == 0 || to == code) false
            else {
                handing = true
                try {
                    d.window?.decorView?.dispatchKeyEvent(android.view.KeyEvent(ev.downTime, ev.eventTime, ev.action, to, ev.repeatCount))
                } finally { handing = false }
                true
            }
        }
    }
}
