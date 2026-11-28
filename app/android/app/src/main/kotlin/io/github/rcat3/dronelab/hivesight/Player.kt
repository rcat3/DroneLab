package io.github.rcat3.dronelab.hivesight

import org.json.JSONArray
import org.json.JSONObject

/**
 * Plays a recording's timeline: a clock feeding the same inputs the Guide's
 * messages feed (settings, words), with no network. Only the sections in
 * [Params.RECORDED_SECTIONS] can be set; the light pulse still needs the
 * Vessel's consent ([Params.lightPulse]) and the renderer's own limits.
 *
 * Events are `{"t": seconds, "type": ...}`:
 *   set {path, value}        a setting, at once
 *   ramp {path, to, s}       a number glides to a value over s seconds
 *   words / words_append / words_clear   the Guide's wire messages, as sent
 *   picture {source, transition}   what's on the picture (see Pictures)
 *   audio / audio_stop   the voice and music (see Sounds)
 *   toys {v}   an others.h Vibe command, base64, as the Guide sent it: given to the app, which
 *              checks the Vessel's permissions and holds the unit's lease (VesselToys)
 *   end                      the recording is over
 * "start" is a {"section": {"key": value}} state applied before the first.
 * The format is described in docs/development/hivesight-recordings.md.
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
    /** The recording ended (the last event, or its `end`); the view fades out. */
    private val onEnd: () -> Unit,
) {
    private val start: JSONObject
    private val events: List<JSONObject>
    @Volatile private var running = false
    private var thread: Thread? = null

    private class Ramp(val path: String, val from: Float, val to: Float, val t0: Long, val ms: Long)

    init {
        val j = JSONObject(timeline)
        start = j.optJSONObject("start") ?: JSONObject()
        val a = j.optJSONArray("events") ?: JSONArray()
        events = (0 until a.length()).mapNotNull { a.optJSONObject(it) }
    }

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

    private fun run() {
        for (section in start.keys()) {
            val sec = start.optJSONObject(section) ?: continue
            for (k in sec.keys()) setValue("$section.$k", sec.opt(k))
        }
        val t0 = System.nanoTime() / 1_000_000L
        val ramps = ArrayList<Ramp>()
        var next = 0
        var ended = false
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
                        "toys" -> if (toysOn) HiveSightActivity.onToys?.invoke(e.optString("v"))
                        "audio" -> soundsOf()?.play(e)
                        "audio_stop" -> soundsOf()?.stop(e)
                        "end" -> ended = true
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
        if (running) onEnd()
    }
}
