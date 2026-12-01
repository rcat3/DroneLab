package io.github.rcat3.dronelab.hivesight

import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject

/**
 * Plays a recording's timeline: a clock feeding the same inputs the Guide's
 * messages feed (settings, words, pictures, sound, toys), with no network.
 * Only the sections in [Params.RECORDED_SECTIONS] can be set; the light pulse
 * still needs the Vessel's consent ([Params.lightPulse]) and the renderer's
 * own limits.
 *
 * Events are `{"t": seconds, "type": ...}`:
 *   set {path, value}        a setting, at once
 *   ramp {path, to, s}       a number glides to a value over s seconds
 *   words / words_append / words_clear   the Guide's wire messages, as sent
 *   picture {source, transition}   what's on the picture (see Pictures)
 *   video {paused | seek}     the video on the picture is paused or resumed, or moved to a place
 *   audio / audio_stop / audio_ctl   the voice and music (see Sounds)
 *   toys {v}   an others.h Vibe command, base64, as the Guide sent it: given to the app, which
 *              checks the Vessel's permissions and holds the unit's lease (VesselToys)
 *   end                      the recording is over
 * "start" is a {"section": {"key": value}} state applied before the first. "on_end": "loop" (at the top
 * of the timeline, beside "start") makes it begin again at the end, which the view does ([loops]).
 * The format is described in docs/development/hivesight-recordings.md.
 *
 * [startAt] carries on from a place in it: what has been set, said, shown and
 * played by then is brought up to date first (a video or a track starts at the
 * right point in itself), then the clock runs on from there.
 */
class Player(
    timeline: String,
    private val wordsOf: () -> Words,
    /** The pictures of this recording (null for one with none). */
    private val picturesOf: () -> Pictures? = { null },
    /** The recording's voice and music (null for one with none). */
    private val soundsOf: () -> Sounds? = { null },
    /** The Vessel has agreed to the recording's toys (the app still checks its permissions). */
    private val toysOn: Boolean = false,
    private val startAt: Double = 0.0,
    /** The recording ended (the last event, or its `end`); the view fades out. */
    private val onEnd: () -> Unit,
    /** Bring the state at [startAt] up (settings, words, picture) and stop there, with no sound and no toys: a seek while paused. */
    private val startHeld: Boolean = false,
) {
    private val start: JSONObject
    private val events: List<JSONObject>
    /** The author made it to loop (`on_end: loop`): at its end it begins again at once, with no gap. */
    val loops: Boolean
    @Volatile private var running = false
    @Volatile private var t0 = 0L
    @Volatile var ended = false; private set
    /** Where a held player ([startHeld]) is, in seconds; -1 when it isn't held. */
    @Volatile private var heldAt = if (startHeld) startAt else -1.0
    /** How long the recording runs: its last cue, or the end of the last ramp. */
    val duration: Double
    private var thread: Thread? = null

    private class Ramp(val path: String, val from: Float, val to: Float, val t0: Long, val ms: Long)

    init {
        val j = JSONObject(timeline)
        start = j.optJSONObject("start") ?: JSONObject()
        loops = j.optString("on_end") == "loop"
        val a = j.optJSONArray("events") ?: JSONArray()
        events = (0 until a.length()).mapNotNull { a.optJSONObject(it) }
        duration = events.maxOfOrNull { it.optDouble("t", 0.0) + (if (it.optString("type") == "ramp") it.optDouble("s", 0.0) else 0.0) } ?: 0.0
    }

    /** Where it has got to, in seconds. */
    fun position(): Double = if (heldAt >= 0) heldAt else if (!running && t0 == 0L) startAt else (System.nanoTime() / 1_000_000L - t0) / 1000.0

    fun start() {
        if (running) return
        running = true
        thread = Thread(::run, "recording").apply { start() }
    }

    fun stop() {
        running = false
        thread?.interrupt()
        thread = null
    }

    private fun settable(path: String) = path.substringBefore('.') in Params.RECORDED_SECTIONS

    private fun setValue(path: String, v: Any?) {
        if (v == null || v == JSONObject.NULL || v is JSONObject || v is JSONArray || !settable(path)) return
        Params.set(path, v, persist = false)
    }

    private fun vibeKind(b64: String): Int = runCatching { Base64.decode(b64, Base64.DEFAULT)[0].toInt() and 0xFF }.getOrDefault(-1)

    /** What [events] up to [at] have done, done now: the settings, words showing, the picture, sound and toys. */
    private fun catchUp(at: Double, ramps: ArrayList<Ramp>, now: Long, silent: Boolean = false): Int {
        val words = HashMap<Int, JSONObject>()
        var picture: JSONObject? = null
        var music: JSONObject? = null
        var voice: JSONObject? = null
        val parts = ArrayList<String>()
        var lastToys: String? = null
        var next = 0
        while (next < events.size && events[next].optDouble("t", 0.0) <= at) {
            val e = events[next++]
            val t = e.optDouble("t", 0.0)
            when (e.optString("type")) {
                "set" -> { val p = e.optString("path"); ramps.removeAll { it.path == p }; setValue(p, e.opt("value")) }
                "ramp" -> {
                    val path = e.optString("path")
                    if (settable(path)) {
                        ramps.removeAll { it.path == path }
                        val s = e.optDouble("s", 0.0).coerceIn(0.0, 3600.0)
                        val frac = if (s <= 0) 1.0 else ((at - t) / s).coerceIn(0.0, 1.0)
                        val from = Params.f(path)
                        val to = e.optDouble("to").toFloat()
                        setValue(path, (from + (to - from) * frac).toDouble())
                        if (frac < 1.0) ramps.add(Ramp(path, from, to, now - ((at - t) * 1000).toLong(), (s * 1000).toLong()))
                    }
                }
                "words" -> words[e.optInt("layer", -1)] = JSONObject(e.toString())
                "words_append" -> words[e.optInt("layer", -1)]?.let {
                    it.put("text", it.optString("text") + (if (e.optBoolean("newline", true)) "\n" else "") + e.optString("text"))
                }
                "words_clear" -> {
                    val l = e.optJSONArray("layers")
                    if (l == null) words.clear() else for (i in 0 until l.length()) words.remove(l.optInt(i, -1))
                }
                "picture" -> picture = JSONObject(e.toString()).also { it.put("t", t) }
                "audio" -> if (e.optString("track") == "voice") voice = JSONObject(e.toString()) else music = JSONObject(e.toString())
                "audio_stop" -> music = null
                "toys" -> {
                    val v = e.optString("v")
                    if (vibeKind(v) == 0x45) parts.add(v) else lastToys = v
                }
            }
        }
        for ((layer, w) in words) wordsOf().show(layer, w)
        picture?.let { p ->
            val src = JSONObject(p.getJSONObject("source").toString())
            if (src.optString("kind") == "file" && !src.optBoolean("loop"))
                src.put("from_s", src.optDouble("from_s", 0.0) + (at - p.optDouble("t")))
            picturesOf()?.take(src, null)
        }
        for ((e, isVoice) in listOf(voice to true, music to false)) {
            if (silent) break
            e ?: continue
            val c = JSONObject(e.toString())
            c.put("from_s", c.optDouble("from_s", 0.0) + (at - e.optDouble("t")))
            c.put("fade_s", 0.0)
            soundsOf()?.play(c)
        }
        if (!silent && toysOn && lastToys != null && vibeKind(lastToys) != 0x40) {
            for (p in parts) HiveSightActivity.onToys?.invoke(p)
            HiveSightActivity.onToys?.invoke(lastToys)
        }
        return next
    }

    private fun run() {
        for (section in start.keys()) {
            val sec = start.optJSONObject(section) ?: continue
            for (k in sec.keys()) setValue("$section.$k", sec.opt(k))
        }
        val ramps = ArrayList<Ramp>()
        val begin = System.nanoTime() / 1_000_000L
        t0 = begin - (startAt * 1000).toLong()
        var next = if (startAt > 0 || startHeld) catchUp(startAt, ramps, begin, silent = startHeld) else 0
        if (startHeld) { heldAt = startAt; return }
        try {
            while (running) {
                val now = System.nanoTime() / 1_000_000L
                val t = (now - t0) / 1000.0
                while (next < events.size && events[next].optDouble("t", 0.0) <= t) {
                    val e = events[next++]
                    when (e.optString("type")) {
                        "set" -> {
                            val path = e.optString("path")
                            ramps.removeAll { it.path == path }
                            setValue(path, e.opt("value"))
                        }
                        "ramp" -> {
                            val path = e.optString("path")
                            if (settable(path)) {
                                ramps.removeAll { it.path == path }
                                ramps.add(Ramp(path, Params.f(path), e.optDouble("to").toFloat(), now,
                                    (e.optDouble("s", 0.0).coerceIn(0.0, 3600.0) * 1000).toLong()))
                            }
                        }
                        "words" -> wordsOf().show(e.optInt("layer", -1), e)
                        "words_append" -> wordsOf().append(e.optInt("layer", -1), e)
                        "words_clear" -> wordsOf().clear(
                            e.optJSONArray("layers")?.let { a -> (0 until a.length()).map { a.optInt(it, -1) } },
                            e.optDouble("fade", 1.0).toFloat(),
                        )
                        "picture" -> e.optJSONObject("source")?.let { picturesOf()?.take(it, e.optJSONObject("transition")) }
                        "video" -> picturesOf()?.video(e)
                        "toys" -> if (toysOn) HiveSightActivity.onToys?.invoke(e.optString("v"))
                        "audio" -> soundsOf()?.play(e)
                        "audio_stop" -> soundsOf()?.stop(e)
                        "audio_ctl" -> soundsOf()?.control(e)
                        "end" -> { ended = true }
                    }
                }
                val it = ramps.iterator()
                while (it.hasNext()) {
                    val r = it.next()
                    val p = if (r.ms <= 0) 1f else ((now - r.t0).toFloat() / r.ms).coerceIn(0f, 1f)
                    setValue(r.path, (r.from + (r.to - r.from) * p).toDouble())
                    if (p >= 1f) it.remove()
                }
                if (ended || (next >= events.size && ramps.isEmpty())) break
                Thread.sleep(20)
            }
        } catch (_: InterruptedException) {
            return
        }
        if (running) { ended = true; onEnd() }
    }
}
