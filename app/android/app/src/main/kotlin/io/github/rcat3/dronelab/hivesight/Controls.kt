package io.github.rcat3.dronelab.hivesight

import android.view.KeyEvent
import org.json.JSONArray
import org.json.JSONObject

/**
 * What a controller's button can mean to HiveSight. Everything is built on these; a button is only ever "mapped to" one.
 * Whatever sends key events (a gamepad, a keyboard-mode remote, a Bluetooth keyboard) can be mapped.
 */
enum class ButtonIntent(val label: String, val about: String) {
    CONFIRM("Select", "picks the highlighted option"),
    NEXT("Next option", "moves the highlight on"),
    PREVIOUS("Previous option", "moves the highlight back"),
    RECENTER("Face forward", "takes where you look as straight ahead"),
    MENU("Menu", "opens the player's controls"),
}

/** Which key codes mean which [ButtonIntent]; kept on the phone, with a default that suits most gamepads. */
object Controls {
    private const val KEY = "controls"

    val defaults: Map<ButtonIntent, Set<Int>> = mapOf(
        ButtonIntent.CONFIRM to setOf(KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_BUTTON_1, KeyEvent.KEYCODE_SPACE),
        ButtonIntent.NEXT to setOf(KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_DPAD_DOWN, KeyEvent.KEYCODE_BUTTON_R1),
        ButtonIntent.PREVIOUS to setOf(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_BUTTON_L1),
        ButtonIntent.RECENTER to setOf(KeyEvent.KEYCODE_BUTTON_Y, KeyEvent.KEYCODE_BUTTON_X),
        ButtonIntent.MENU to setOf(KeyEvent.KEYCODE_BUTTON_START),
    )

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
}
