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
 *
 * An interactive recording ([Story]) is several of these timelines; the [runner] says which one plays and what
 * its `jump` and `choice` cues and its end lead to. A scene swap replaces the events and the clock and does
 * nothing else, so a jump carries on by default: sound, toys, settings and ramps go on from where they were
 * and the new scene's cues change what they say. A jump to a place in the scene (`at`) first brings up what
 * the scene's own cues before it said (catchUp), still without stopping what they say nothing about. A
 * `cut` jump stops everything ([onCut]), sets the scene's `start` and then does the same. Everything a
 * scene sets goes through the same paths as a single timeline's: [Params] (and the light pulse's consent),
 * the Vessel's toy permissions behind [HiveSightActivity.onToys], so no branch can get past a limit.
 * Scene changes keep the position ([position], [duration]) in the scene playing.
 *
 * A jump can say how the picture arrives (`transition`): it replaces the transition of the picture cue the target
 * scene shows at the arrival point. And a moment before a jump, the first video or still of the scene it is going to is got
 * ready ([prime], [Pictures.prepare]) so that it shows without a gap; the choice is looked at with [StoryRunner.peekCue]
 * (what the facts say now), and a guess that turns out wrong costs nothing but the old, short gap.
 *
 * A choice with an `ask` block is put to the viewer ([Asking], shown by [AskMenu]): the scene plays on while the options
 * are up, and the first of the viewer picking one (the runner's `answer`), the window running out or the scene ending
 * (its `timeout`, the default) decides. With no head sensor to look with, the default is taken at once.
 */
class Player(
    /** Which scene is playing and what comes next: one run of the story, kept by the view across pauses and seeks. */
    private val runner: StoryRunner,
    private val wordsOf: () -> Words,
    /** The pictures of this recording (null for one with none). */
    private val picturesOf: () -> Pictures? = { null },
    /** The recording's voice and music (null for one with none). */
    private val soundsOf: () -> Sounds? = { null },
    /** The Vessel has agreed to the recording's toys (the app still checks its permissions). */
    private val toysOn: Boolean = false,
    private val startAt: Double = 0.0,
    /** The recording ended (the last event, or its `end`, or an End of the story); the view fades out. */
    private val onEnd: () -> Unit,
    /** Bring the state at [startAt] up (settings, words, picture) and stop there, with no sound and no toys: a seek while paused. */
    private val startHeld: Boolean = false,
    /** A `cut` jump: stop the sound and toys (unless the jump has them fade out, which the player does), clear the words and picture and put the settings back, before the new scene is set up. */
    private val onCut: (stopSound: Boolean, stopToys: Boolean, keepAudio: Boolean) -> Unit = { _, _, _ -> },
    /** What conditions see of the phone, as [Vars.storyFacts] has it. */
    private val factsOf: () -> Map<String, Any?> = { emptyMap() },
    /** A scene starts playing (its length is what `remaining` counts down to). */
    private val onScene: (Scene) -> Unit = {},
    /** Where a choice put to the viewer is shown and picked (null: there is none, so such a choice takes its default). */
    private val menuOf: () -> AskMenu? = { null },
) {
    private var scene: Scene = runner.current
    init {
        // words can show the story's variables, and keep up as they change
        runner.onVars = { Vars.storyVars = it }
        Vars.storyVars = HashMap(runner.vars)
    }
    private var events: List<JSONObject> = scene.events
    /** The author made it to loop (`on_end: loop`): at its end it begins again at once, with no gap. A story goes round by its own loops. */
    val loops: Boolean get() = runner.story.isSingle && scene.loops
    /** The End the story came to, if it came to one. */
    @Volatile var endName: String? = null; private set
    @Volatile private var running = false
    @Volatile private var t0 = 0L
    @Volatile var ended = false; private set
    /** Where a held player ([startHeld]) is, in seconds; -1 when it isn't held. */
    @Volatile private var heldAt = if (startHeld) startAt else -1.0
    /** How long the scene playing runs: its last cue, or the end of the last ramp. */
    @Volatile var duration: Double = scene.length; private set
    private var thread: Thread? = null
    /** The transition the jump just taken asks for, until the picture cue at its arrival point has used it. */
    private var arrival: JSONObject? = null
    private var arrivalAt = 0.0
    /** How long the jump just taken gives the sound and the toys to change over, until the first cue at its arrival point has used it. */
    private var arrivalSoundS = 0.0
    private var arrivalToysS = 0.0
    /** What the toys are doing as far as we have said, and a glide that is moving them somewhere (a jump's `toys_s`). */
    private val toyState = ToyState()
    private var glide: ToyGlide? = null
    /** The audio settings (beats, noise, volumes) gliding to what a cut jump's scene sets (its `sound_s`). */
    private var settings: SettingsGlide? = null
    /** The exit the next scene's picture was last got ready for (an event's index, or past the end for the scene's end). */
    private var primedKey = -1

    private class Ramp(val path: String, val from: Float, val to: Float, val t0: Long, val ms: Long)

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
        menuOf()?.close()
        picturesOf()?.unprepare()
    }

    private fun settable(path: String) = path.substringBefore('.') in Params.RECORDED_SECTIONS

    private fun setValue(path: String, v: Any?) {
        if (v == null || v == JSONObject.NULL || v is JSONObject || v is JSONArray || !settable(path)) return
        Params.set(path, v, persist = false)
    }

    private fun vibeKind(b64: String): Int = runCatching { Base64.decode(b64, Base64.DEFAULT)[0].toInt() and 0xFF }.getOrDefault(-1)

    /** Sends a toys command (base64) to the app, noting what it says. */
    private fun sendToys(v: String) {
        val bytes = runCatching { Base64.decode(v, Base64.DEFAULT) }.getOrNull()
        bytes?.let { toyState.see(it) }
        when (vibeKind(v)) {
            ESTIM_STOP -> estimHold = null
            // a set with both levels at zero has nothing to keep playing
            ESTIM_SET -> if (bytes != null && bytes.size >= 3 && (bytes[1].toInt() != 0 || bytes[2].toInt() != 0)) {
                estimHold = v
                estimSentAt = System.nanoTime() / 1_000_000L
            } else estimHold = null
        }
        HiveSightActivity.onToys?.invoke(v)
    }

    /** The E-stim set that is playing (0x51), said again every [ESTIM_REFRESH_MS] so the phone's lease on the box doesn't lapse. */
    private var estimHold: String? = null
    private var estimSentAt = 0L

    /** Keeps the box's lease up while a set is playing. A pause, seek or leave ends this player, and the app stops the box then. */
    private fun estimTick(now: Long) {
        val v = estimHold ?: return
        if (toysOn && now - estimSentAt >= ESTIM_REFRESH_MS) sendToys(v)
    }

    /** What an E-stim cue's `v` is: 0x50 stop or 0x51 set, anything else is Vibe's. */
    private fun isEstim(v: String) = vibeKind(v) in 0x50..0x5F

    /** A toys cue (a set or a stop) at the arrival of a jump with `toys_s`: the toys glide there instead of jumping. */
    private fun toysArrive(v: String, now: Long) {
        val b = runCatching { Base64.decode(v, Base64.DEFAULT) }.getOrNull()
        val kind = b?.firstOrNull()?.toInt()?.and(0xFF)
        if (arrivalToysS > 0 && b != null && (kind == ToyState.SET || kind == ToyState.STOP)) {
            glide = ToyGlide.to(toyState, b, arrivalToysS, now)
            arrivalToysS = 0.0
        } else {
            glide = null
            sendToys(v)
        }
    }

    /** Moves a glide along: sends the next step, or the target itself at the end. */
    private fun glideTick(now: Long) {
        val g = glide ?: return
        val (cmd, done) = g.next(now, toyState) ?: return
        if (done) glide = null
        if (toysOn) sendToys(Base64.encodeToString(cmd, Base64.NO_WRAP))
    }

    /** The cue with the fade the jump gave the sound, when it is at the jump's arrival point. */
    private fun withSoundFade(e: JSONObject): JSONObject {
        if (arrivalSoundS <= 0 || e.optDouble("t", 0.0) > arrivalAt + 1e-6) return e
        return JSONObject(e.toString()).put("fade_s", arrivalSoundS)
    }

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
                "set" -> { val p = e.optString("path"); ramps.removeAll { it.path == p }; settings?.drop(p); setValue(p, e.opt("value")) }
                "ramp" -> {
                    val path = e.optString("path")
                    if (settable(path)) {
                        ramps.removeAll { it.path == path }
                        settings?.drop(path)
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
                    // E-stim is never given back by a seek, a resume or a jump into the middle of it: a set plays only when its time comes
                    if (isEstim(v)) Unit else if (vibeKind(v) == 0x45) parts.add(v) else lastToys = v
                }
            }
        }
        for ((layer, w) in words) wordsOf().show(layer, w)
        picture?.let { p ->
            val src = JSONObject(p.getJSONObject("source").toString())
            if (src.optString("kind") == "file" && !src.optBoolean("loop"))
                src.put("from_s", src.optDouble("from_s", 0.0) + (at - p.optDouble("t")))
            picturesOf()?.take(src, arrival)
        }
        for ((e, isVoice) in listOf(voice to true, music to false)) {
            if (silent) break
            e ?: continue
            val c = JSONObject(e.toString())
            c.put("from_s", c.optDouble("from_s", 0.0) + (at - e.optDouble("t")))
            c.put("fade_s", arrivalSoundS)
            soundsOf()?.play(c)
        }
        if (!silent && toysOn && lastToys != null && vibeKind(lastToys) != 0x40) {
            for (p in parts) sendToys(p)
            toysArrive(lastToys, now)
        }
        return next
    }

    /** The scene's `start` state, set. */
    private fun applyStart(s: Scene) {
        for (section in s.start.keys()) {
            val sec = s.start.optJSONObject(section) ?: continue
            for (k in sec.keys()) setValue("$section.$k", sec.opt(k))
        }
    }

    /**
     * Swaps to the scene [go] says, from where it says. Carrying on keeps everything going (the ramps too); a cut
     * stops it all and sets the scene's start first. Returns where in the new scene's events the clock
     * has got to: after a place in it, what its cues said before are brought up to date (cues that only run
     * the story, `set_var`, `jump` and `choice`, are not run again).
     */
    private fun enter(go: Go, ramps: ArrayList<Ramp>, now: Long): Int {
        scene = runner.story.scenes.getValue(go.scene)
        events = scene.events
        duration = scene.length
        onScene(scene)
        val soundS = go.transition?.sound ?: 0.0
        val toysS = go.transition?.toys ?: 0.0
        // a glide still under way goes on into the next scene (a cue there that sets the toys takes over from where it is)
        if (go.cut) {
            glide = null
            ramps.clear()
            // the sound and toys fade out over the jump's time instead of stopping (an arriving cue takes over from there)
            val glideToys = toysS > 0 && toyState.active
            // the beats, noise and volumes glide to the scene's too, over the same time
            val oldAudio = if (soundS > 0) Params.audioSnapshot() else null
            settings = null
            // the box doesn't glide: a set at zero lets it down on the wearer's own ramp, whatever happens to the Vibe toys
            if (toysOn && estimHold != null) sendToys(Base64.encodeToString(byteArrayOf(0x51, 0, 0, 0, 128.toByte()), Base64.NO_WRAP))
            onCut(soundS <= 0, !glideToys, soundS > 0)
            if (soundS > 0) soundsOf()?.fadeOutAll(soundS.toFloat())
            if (glideToys) glide = ToyGlide.to(toyState, ToyState.stop(), toysS, now) else toyState.see(ToyState.stop())
            if (oldAudio != null) Params.resetAudio()
            applyStart(scene)
            if (oldAudio != null) {
                val (g, start) = SettingsGlide.between(oldAudio, Params.audioSnapshot(), now, soundS)
                for ((k, v) in oldAudio) Params.set(k, v, persist = false)
                for ((k, v) in start) Params.set(k, v, persist = false)
                settings = g
            }
        }
        t0 = now - (go.at * 1000).toLong()
        // How the picture comes in: the jump's say replaces the transition of the picture cue at the arrival point (one
        // reached by the catch-up now, or, from the start, the one at t 0 the loop reaches next)
        arrival = go.transition?.takeIf { it.hasPicture }?.toJson()
        arrivalAt = go.at
        arrivalSoundS = soundS
        arrivalToysS = toysS
        primedKey = -1
        val n = if (go.at > 0) catchUp(go.at, ramps, now) else 0
        if (go.at > 0) { arrival = null; arrivalSoundS = 0.0; arrivalToysS = 0.0 }
        // a video got ready for this jump that no picture cue takes is let go after a moment
        picturesOf()?.expirePrepared()
        return n
    }

    /**
     * A moment before the scene's next exit (a `jump` or `choice` cue, else its end), gets the first video or still of the scene it
     * would go to ready, as far as the facts now say. Only once per exit.
     */
    private fun prime(t: Double, next: Int) {
        if (runner.story.isSingle) return
        val pics = picturesOf() ?: return
        var idx = -1
        for (i in next until events.size) {
            val ty = events[i].optString("type")
            if (ty == "jump" || ty == "choice") { idx = i; break }
        }
        val key: Int
        val at: Double
        if (idx >= 0) { key = idx; at = events[idx].optDouble("t", 0.0) }
        else if (scene.next != null) { key = events.size; at = scene.length }
        else return
        if (key == primedKey || t < at - PRELOAD_LEAD_S) return
        primedKey = key
        runner.facts = factsOf()
        val go = (if (idx >= 0) runner.peekCue(events[idx]) else runner.peekEnd()) ?: return
        val source = runner.story.scenes[go.scene]?.arrivalPicture(go.at) ?: return
        pics.prepare(source)
    }

    /** Does what the runner decided; false when the recording is over. */
    private fun take(step: Step, ramps: ArrayList<Ramp>, now: Long): Int? = when (step) {
        is Go -> enter(step, ramps, now)
        is Ended -> { endName = step.name; ended = true; null }
        else -> { ended = true; null }
    }

    private fun run() {
        applyStart(scene)
        val ramps = ArrayList<Ramp>()
        val begin = System.nanoTime() / 1_000_000L
        t0 = begin - (startAt * 1000).toLong()
        var next = if (startAt > 0 || startHeld) catchUp(startAt, ramps, begin, silent = startHeld) else 0
        if (startHeld) { heldAt = startAt; return }
        try {
            // The choice put to the viewer that is waiting for an answer
            var pending: Asking? = null
            while (running) {
                val now = System.nanoTime() / 1_000_000L
                val t = (now - t0) / 1000.0
                var swapped = false
                /** Does what the runner decided. */
                fun handle(step: Step) {
                    // "keep playing": nothing changes, the scene goes on
                    if (step is Stay) picturesOf()?.unprepare()
                    else {
                        val n = take(step, ramps, now)
                        if (n != null) { next = n; swapped = true }
                    }
                }
                while (next < events.size && events[next].optDouble("t", 0.0) <= t) {
                    val e = events[next++]
                    when (e.optString("type")) {
                        "set" -> {
                            val path = e.optString("path")
                            ramps.removeAll { it.path == path }
                            settings?.drop(path)
                            setValue(path, e.opt("value"))
                        }
                        "ramp" -> {
                            val path = e.optString("path")
                            if (settable(path)) {
                                ramps.removeAll { it.path == path }
                                settings?.drop(path)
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
                        "picture" -> e.optJSONObject("source")?.let {
                            // the jump that brought us here may say how this picture comes in
                            val tr = arrival?.takeIf { e.optDouble("t", 0.0) <= arrivalAt + 1e-6 } ?: e.optJSONObject("transition")
                            arrival = null
                            picturesOf()?.take(it, tr)
                        }
                        "video" -> picturesOf()?.video(e)
                        "toys" -> if (toysOn) {
                            if (e.optDouble("t", 0.0) <= arrivalAt + 1e-6) toysArrive(e.optString("v"), now)
                            else { glide = null; sendToys(e.optString("v")) }
                        }
                        "audio" -> soundsOf()?.play(withSoundFade(e))
                        "audio_stop" -> soundsOf()?.stop(withSoundFade(e))
                        "audio_ctl" -> soundsOf()?.control(e)
                        // in a story an `end` cue only sets how long its scene is: the story's own exits say what comes next
                        "end" -> { if (runner.story.isSingle) ended = true }
                        "set_var" -> runner.setVar(e)
                        "jump", "choice" -> {
                            runner.facts = factsOf()
                            val step = runner.cue(e)
                            if (step is Asking) {
                                val menu = menuOf()
                                if (menu != null && menu.available()) { menu.open(step); pending = step }
                                else handle(runner.timeout(step)) // nothing to look with: nobody answers
                            } else handle(step)
                        }
                    }
                    if (swapped || ended) break
                }
                // A choice put to the viewer: picked, or its window is over
                pending?.let { a ->
                    if (swapped || ended) { menuOf()?.close(); pending = null }
                    else {
                        val menu = menuOf()
                        val picked = menu?.takePicked() ?: -1
                        if (picked >= 0 && a.options.any { it.index == picked }) {
                            menu?.close(); pending = null
                            handle(runner.answer(a, picked, t))
                        } else if (t >= a.closes) {
                            menu?.close(); pending = null
                            handle(runner.timeout(a, t, atEnd = a.closes >= duration - 1e-6))
                        }
                    }
                }
                // the jump's transition is for the picture at its arrival point, not for one that comes later
                // (t is the old scene's clock in the pass that swapped scenes, so only a pass that didn't swap can say)
                if (!swapped && !ended) {
                    if (t > arrivalAt + 0.1) { arrival = null; arrivalSoundS = 0.0; arrivalToysS = 0.0 }
                    prime(t, next)
                }
                glideTick(now)
                estimTick(now)
                settings?.let { g ->
                    val (values, done) = g.at(now)
                    for ((k, v) in values) setValue(k, v)
                    if (done) { for ((k, v) in g.finishFor()) setValue(k, v); settings = null }
                }
                val it = ramps.iterator()
                while (it.hasNext()) {
                    val r = it.next()
                    val p = if (r.ms <= 0) 1f else ((now - r.t0).toFloat() / r.ms).coerceIn(0f, 1f)
                    setValue(r.path, (r.from + (r.to - r.from) * p).toDouble())
                    if (p >= 1f) it.remove()
                }
                if (!ended && !swapped && next >= events.size && ramps.isEmpty()) {
                    runner.facts = factsOf()
                    val n = take(runner.sceneEnded(), ramps, now)
                    if (n != null) { next = n; swapped = true }
                }
                if (ended) break
                Thread.sleep(20)
            }
        } catch (_: InterruptedException) {
            return
        }
        if (running) { ended = true; onEnd() }
    }

    companion object {
        /** How long before a jump the next scene's first video is got ready: longer than its decoder takes (0.1 to 0.6 s seen with an 8K video). */
        private const val PRELOAD_LEAD_S = 2.5
        private const val ESTIM_STOP = 0x50
        private const val ESTIM_SET = 0x51
        private const val ESTIM_REFRESH_MS = 2000L
    }
}
