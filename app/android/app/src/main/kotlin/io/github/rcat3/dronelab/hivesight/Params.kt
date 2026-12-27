package io.github.rcat3.dronelab.hivesight

import android.content.Context
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap

/**
 * Flat, thread-safe store of everything the Guide console can change,
 * keyed by dotted path ("fx.fade", "beats.carrier_hz", ...). Mirrors the
 * sender's state tree. Read from GL, audio and decoder threads; written by
 * the control client.
 *
 * The "view.*" section is the lens calibration for this phone + viewer, so it
 * is persisted locally and offered to the sender on connect.
 *
 * The light pulse ("photic.on") stays off unless the Vessel allows this
 * Guide it ([lightPulse], from Permissions when the session was joined).
 */
object Params {
    private val map = ConcurrentHashMap<String, Any>()
    private const val PREFS = "hivesight"
    private var appContext: Context? = null
    @Volatile var lightPulse = false
        set(v) { field = v; if (!v) map["photic.on"] = false }

    private val DEFAULTS = mapOf<String, Any>(
        "mix.master" to 1.0, "mix.voice_vol" to 0.9, "mix.voice_pan" to 0.0,
        "mix.autopan_hz" to 0.0, "mix.beats_vol" to 0.25, "mix.noise_vol" to 0.0, "mix.media_vol" to 1.0, "mix.type_vol" to 0.5,
        "mix.jitter_ms" to 40,
        "beats.on" to false, "beats.carrier_hz" to 200.0, "beats.beat_hz" to 6.0,
        "beats.glide_s" to 4.0, "beats.source" to "tone", "beats.noise_bw" to 1500.0, "beats.bg_color" to "pink", "beats.bg_tone" to "full",
        "fx.fade" to 1.0, "fx.fade_s" to 1.5, "fx.screen" to 0.0, "fx.delay_ms" to 0, "fx.swap" to false,
        "fx.mirror" to false, "fx.rotate180" to false, "fx.mono" to false,
        "fx.brightness" to 0.0, "fx.contrast" to 1.0, "fx.saturation" to 1.0,
        "fx.tint_r" to 1.0, "fx.tint_g" to 1.0, "fx.tint_b" to 1.0, "fx.invert" to false,
        "fx.vignette" to 0.35,
        "view.lens_sep_mm" to 64.0, "view.lens_y_mm" to 0.0, "view.k1" to 0.34,
        "view.k2" to 0.55, "view.zoom" to 1.0, "view.convergence" to 0.0,
        "view.vertical" to 0.0, "view.grid" to false, "view.stats" to false,
        "spiral.amount" to 0.0, "spiral.speed" to 0.25, "spiral.arms" to 3, "spiral.twist" to 6.0,
        "spiral.sharp" to 0.5, "spiral.hue" to 0.0, "spiral.sat" to 0.0, "spiral.zoom_hz" to 0.0,
        "photic.on" to false, "photic.sync" to true, "photic.hz" to 10.0, "photic.depth" to 0.5,
        "photic.amount" to 0.3, "photic.hue" to 0.6, "photic.sat" to 0.8, "photic.hue_cycle_s" to 0.0,
        "photic.alternate" to false,
        // A recording's still picture (zoom, place, fit) and colour, which it can change as it plays
        "image.layout" to "auto", "image.fit" to "fit", "image.zoom" to 1.0, "image.x" to 0.0, "image.y" to 0.0,
        // A 360 picture's action (yaw right, pitch up, degrees) and whether the viewer keeps their place from the last 360 picture
        "image.heading_yaw" to 0.0, "image.heading_pitch" to 0.0, "image.carry_yaw" to false, "image.carry_pitch" to true, "live.reaim" to 0,
        "color.rgb" to 0x202020,
        "preview.video" to false, "preview.audio" to false, "preview.fps" to 10,
                "stream.layout" to "sbs", "stream.width" to 2560, "stream.height" to 720,
        "stream.fps" to 30,
    )

    init {
        map.putAll(DEFAULTS)
    }

    fun init(ctx: Context) {
        appContext = ctx.applicationContext
        val saved = prefs()?.getString("view", null) ?: return
        runCatching {
            val j = JSONObject(saved)
            for (k in j.keys()) if (k != "stats") set("view.$k", j.get(k), persist = false)
        }
    }

    /** What a recording may set (anything else in one is ignored): the Guide's view, stream and preview settings stay ours. */
    val RECORDED_SECTIONS = setOf("mix", "beats", "fx", "spiral", "photic", "image", "color")

    /** Back to the defaults for what a recording sets, so it starts from the same place each time. */
    fun resetForPlayback(keepAudio: Boolean = false) {
        for ((k, v) in DEFAULTS) if (k.substringBefore('.') in RECORDED_SECTIONS && !(keepAudio && isAudio(k))) map[k] = allowed(k, v)
    }

    /** The settings that make sound (the volumes, the beats and noise): a jump can glide these instead of resetting them. */
    fun isAudio(key: String) = key.startsWith("mix.") || key.startsWith("beats.")

    fun audioSnapshot(): Map<String, Any> = DEFAULTS.keys.filter(::isAudio).associateWith { map[it] ?: DEFAULTS[it]!! }

    /** The audio settings back to their defaults (before a scene's start sets its own). */
    fun resetAudio() { for ((k, v) in DEFAULTS) if (isAudio(k)) map[k] = allowed(k, v) }

    /** Changes when any setting does (a cheap check for whether the picture could be moving). */
    fun signature(): Int = map.hashCode()

    fun f(key: String): Float = (map[key] as? Number)?.toFloat() ?: 0f
    fun i(key: String): Int = (map[key] as? Number)?.toInt() ?: 0
    fun b(key: String): Boolean = map[key] as? Boolean ?: false
    fun s(key: String): String = map[key]?.toString() ?: ""

    private fun allowed(key: String, value: Any): Any =
        if (key == "photic.on" && !lightPulse) false else value

    /** Told the key of each setting set from outside (the Activity follows the screen brightness). */
    @Volatile var onChange: ((String) -> Unit)? = null

    fun set(key: String, value: Any, persist: Boolean = true) {
        if (value == JSONObject.NULL) return
        map[key] = allowed(key, value)
        onChange?.invoke(key)
        if (persist && key.startsWith("view.")) saveView()
    }

    /** Apply a full {"section": {"key": value}} state tree from the sender. */
    fun applyState(state: JSONObject) {
        for (section in state.keys()) {
            val sec = state.optJSONObject(section) ?: continue
            for (k in sec.keys()) {
                val v = sec.get(k)
                if (v is JSONObject || v is org.json.JSONArray) continue
                map["$section.$k"] = allowed("$section.$k", v)
            }
        }
        saveView()
        onChange?.invoke("fx.screen")
    }

    fun viewJson(): JSONObject {
        val j = JSONObject()
        // The stats overlay (Guide toggle or the long-press menu) is for this session only: never kept, so a view never opens showing it
        for ((k, v) in map) if (k.startsWith("view.") && k != "view.stats") j.put(k.removePrefix("view."), v)
        return j
    }

    fun prefs() = appContext?.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    private fun saveView() {
        prefs()?.edit()?.putString("view", viewJson().toString())?.apply()
    }
}
