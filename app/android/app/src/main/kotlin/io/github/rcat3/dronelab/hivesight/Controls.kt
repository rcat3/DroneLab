package io.github.rcat3.dronelab.hivesight

import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.view.KeyEvent
import android.view.View
import android.widget.SeekBar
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
    BACK("Back", "goes back; closes a menu"),
    CONFIRM("Select", "picks the highlighted option, or presses the highlighted control"),
    RECENTER("Face forward", "takes where you look as straight ahead"),
    MENU("Menu", "opens the player's controls; closes them again"),
    STOP("STOP", "stops every toy at once, and holds commands until you allow them again; hold it for 5 seconds to allow them (works on any screen)"),
}

/** Which key codes mean which [ButtonIntent]; kept on the phone, with a default that suits most gamepads. */
object Controls {
    private const val KEY = "controls"

    val defaults: Map<ButtonIntent, Set<Int>> = mapOf(
        ButtonIntent.UP to setOf(KeyEvent.KEYCODE_DPAD_UP),
        ButtonIntent.DOWN to setOf(KeyEvent.KEYCODE_DPAD_DOWN),
        ButtonIntent.LEFT to setOf(KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_BUTTON_L1),
        ButtonIntent.RIGHT to setOf(KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_BUTTON_R1),
        ButtonIntent.BACK to setOf(KeyEvent.KEYCODE_BUTTON_B),
        ButtonIntent.CONFIRM to setOf(KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER,
            KeyEvent.KEYCODE_BUTTON_1, KeyEvent.KEYCODE_SPACE),
        ButtonIntent.RECENTER to setOf(KeyEvent.KEYCODE_BUTTON_Y, KeyEvent.KEYCODE_BUTTON_X),
        ButtonIntent.MENU to setOf(KeyEvent.KEYCODE_BUTTON_START),
        ButtonIntent.STOP to emptySet(),   // nothing by default: a button of the wearer's choosing
    )

    /** The arrow key an intent stands for in a menu (dialogs know only those); MENU closes, as Back does. */
    fun menuKey(i: ButtonIntent): Int = when (i) {
        ButtonIntent.UP -> KeyEvent.KEYCODE_DPAD_UP
        ButtonIntent.DOWN -> KeyEvent.KEYCODE_DPAD_DOWN
        ButtonIntent.LEFT -> KeyEvent.KEYCODE_DPAD_LEFT
        ButtonIntent.RIGHT -> KeyEvent.KEYCODE_DPAD_RIGHT
        ButtonIntent.CONFIRM -> KeyEvent.KEYCODE_DPAD_CENTER
        ButtonIntent.MENU, ButtonIntent.BACK -> KeyEvent.KEYCODE_BACK
        ButtonIntent.RECENTER, ButtonIntent.STOP -> 0
    }

    @Volatile private var map: Map<ButtonIntent, Set<Int>>? = null

    /** Keys that are never taken: they belong to the phone. */
    fun reserved(code: Int) = code == KeyEvent.KEYCODE_BACK || code == KeyEvent.KEYCODE_HOME ||
        code == KeyEvent.KEYCODE_POWER || code == KeyEvent.KEYCODE_APP_SWITCH

    private var context: android.content.Context? = null

    /** Where the mapping is kept: the same file as the view's other settings, reachable from the app's screens too. */
    fun attach(c: android.content.Context) { if (context == null) { context = c.applicationContext; map = null } }

    private fun prefs() = context?.getSharedPreferences("hivesight", android.content.Context.MODE_PRIVATE)

    fun current(): Map<ButtonIntent, Set<Int>> =
        map ?: parse(prefs()?.getString(KEY, null)).also { map = it }

    private val lastDown = HashMap<ButtonIntent, Long>()

    /**
     * Whether a key press should act. A controller can send one press twice (as two devices, or a key and a hat), so a
     * press of the same intent within [DOUBLE_MS] of the last one doesn't count; and a key held down repeats only where
     * [repeats] asks for it (a slider being moved).
     */
    @Synchronized fun accept(i: ButtonIntent, ev: KeyEvent, repeats: Boolean = false): Boolean {
        if (ev.repeatCount > 0) return repeats
        val last = lastDown[i]
        if (last != null && ev.eventTime - last in 0 until DOUBLE_MS) return false
        lastDown[i] = ev.eventTime
        return true
    }

    private const val DOUBLE_MS = 120L

    /** The STOP button went down (true) or up (false): set by the app, which stops every toy, and allows commands again when held. */
    @Volatile var onStop: ((Boolean) -> Unit)? = null

    /** A key press that is the STOP button: it stops every toy, and is taken. Null if the key isn't STOP's. */
    fun stopKey(e: KeyEvent): Boolean? {
        if (intentFor(e.keyCode) != ButtonIntent.STOP) return null
        stopEvent(e)
        return true
    }

    private fun stopEvent(e: KeyEvent) {
        if (e.action == KeyEvent.ACTION_DOWN) { if (accept(ButtonIntent.STOP, e)) onStop?.invoke(true) }
        else if (e.action == KeyEvent.ACTION_UP) onStop?.invoke(false)
    }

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
        prefs()?.edit()?.putString(KEY, toJson(m))?.apply()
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

    /** A slider that a controller can pick (Select) and then move with Left and Right: told when that starts and ends. */
    class SliderEdit(val start: () -> Unit, val stop: () -> Unit)

    /**
     * Lets a controller drive [d], whatever key codes it sends: Up, Down, Left and Right move the highlight between the
     * dialog's controls, Select presses the highlighted one, Menu closes the dialog. On a slider Select picks it up
     * instead: Left and Right then move it, and Select again lets go (the highlight goes back to moving between controls).
     * A slider with a [SliderEdit] as its tag is told when it is picked up and let go.
     */
    fun drive(d: android.app.Dialog) {
        val deco = d.window?.decorView ?: return
        val dp = d.context.resources.displayMetrics.density
        var editing: SeekBar? = null

        fun outline(v: View, picked: Boolean) {
            v.foreground = GradientDrawable().apply {
                setStroke((if (picked) 5 else 3).times(dp).toInt(), if (picked) Color.rgb(255, 64, 129) else Color.WHITE)
                cornerRadius = 10 * dp
            }
        }
        deco.viewTreeObserver.addOnGlobalFocusChangeListener { old, new ->
            old?.foreground = null
            if (new != null) outline(new, new === editing)
        }

        fun focusTo(dir: Int) {
            val f = d.currentFocus
            val n = (f ?: deco).focusSearch(if (f == null) View.FOCUS_DOWN else dir)
            n?.requestFocus()
        }
        fun release() {
            val b = editing ?: return
            editing = null
            (b.tag as? SliderEdit)?.stop?.invoke()
            if (b.hasFocus()) outline(b, false)
        }

        d.setOnKeyListener { _, code, ev ->
            val intent = intentFor(code)
            if (intent == ButtonIntent.STOP) {
                stopEvent(ev)
                true
            } else if (intent == null || intent == ButtonIntent.RECENTER) false
            else {
                val bar0 = editing
                val down = ev.action == KeyEvent.ACTION_DOWN &&
                    accept(intent, ev, repeats = bar0 != null && (intent == ButtonIntent.LEFT || intent == ButtonIntent.RIGHT))
                val f = d.currentFocus
                val bar = editing
                when {
                    intent == ButtonIntent.MENU || intent == ButtonIntent.BACK -> {
                        // Closes the dialog at once (a made-up Back key doesn't always get through its own handling)
                        if (down) { release(); d.cancel() }
                    }
                    !down -> {}
                    bar != null -> when (intent) {
                        ButtonIntent.LEFT, ButtonIntent.RIGHT ->
                            bar.onKeyDown(menuKey(intent), KeyEvent(ev.downTime, ev.eventTime, ev.action, menuKey(intent), ev.repeatCount))
                        ButtonIntent.CONFIRM -> release()
                        else -> {}
                    }
                    f == null -> focusTo(View.FOCUS_DOWN)
                    intent == ButtonIntent.CONFIRM ->
                        if (f is SeekBar) { editing = f; (f.tag as? SliderEdit)?.start?.invoke(); outline(f, true) } else f.performClick()
                    intent == ButtonIntent.UP -> focusTo(View.FOCUS_UP)
                    intent == ButtonIntent.DOWN -> focusTo(View.FOCUS_DOWN)
                    intent == ButtonIntent.LEFT -> focusTo(View.FOCUS_LEFT)
                    intent == ButtonIntent.RIGHT -> focusTo(View.FOCUS_RIGHT)
                }
                true
            }
        }
    }
}
