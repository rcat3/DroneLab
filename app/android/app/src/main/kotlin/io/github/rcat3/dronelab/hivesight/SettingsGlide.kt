package io.github.rcat3.dronelab.hivesight

/**
 * The audio settings (`mix.*`, `beats.*`: the binaural beats, noise and the volumes) gliding from what they were to what a
 * scene entered by a `cut` jump sets, over the jump's `sound_s`, instead of snapping back to the defaults and then to the
 * scene's start. Numbers glide in a line; [finish] (the settings that can't glide: whether the beats are on, their source,
 * and the beats' own volume once they are down) is applied when it is over. A cue in the new scene that sets or ramps a
 * setting takes it out of the glide ([drop]). Pure, so it can be tested; [Player] applies what it makes.
 */
class SettingsGlide(
    private val from: Map<String, Double>,
    private val to: Map<String, Double>,
    private val t0: Long,
    private val ms: Long,
    val finish: Map<String, Any>,
) {
    private val dropped = HashSet<String>()

    fun drop(path: String) { dropped.add(path) }

    /** The values to set at [now], and whether the glide is over (then [finish] is to be applied too). */
    fun at(now: Long): Pair<Map<String, Double>, Boolean> {
        val p = if (ms <= 0) 1.0 else ((now - t0).toDouble() / ms).coerceIn(0.0, 1.0)
        val out = HashMap<String, Double>()
        for ((k, a) in from) {
            if (k in dropped) continue
            val b = to[k] ?: a
            out[k] = a + (b - a) * p
        }
        return out to (p >= 1.0)
    }

    fun finishFor(): Map<String, Any> = finish.filterKeys { it !in dropped }

    companion object {
        /** Settings that are set at once: a buffer size is not something to slide. */
        private val IMMEDIATE = setOf("mix.jitter_ms")

        /**
         * A glide from [old] to [target] (each a snapshot of the audio settings): what is on in one and off in the other
         * fades in or out with the beats' volume, and a setting that was only on or off switches at the end.
         * Returns the glide, and the settings to put in place at once ([start]) before it begins.
         */
        fun between(old: Map<String, Any>, target: Map<String, Any>, now: Long, seconds: Double): Pair<SettingsGlide, Map<String, Any>> {
            val oldOn = old["beats.on"] == true
            val newOn = target["beats.on"] == true
            val from = HashMap<String, Double>()
            val to = HashMap<String, Double>()
            val start = HashMap<String, Any>()
            val finish = HashMap<String, Any>()
            for ((k, v) in target) {
                val a = (old[k] as? Number)?.toDouble()
                val b = (v as? Number)?.toDouble()
                if (a == null || b == null || k in IMMEDIATE) { if (k != "beats.on" && k != "beats.source") start[k] = v; continue }
                from[k] = a; to[k] = b
            }
            // the beats come in from nothing, or go down to nothing, and switch at the end
            val vol = "mix.beats_vol"
            from[vol] = if (oldOn) (old[vol] as? Number)?.toDouble() ?: 0.0 else 0.0
            to[vol] = if (newOn) (target[vol] as? Number)?.toDouble() ?: 0.0 else 0.0
            start["beats.on"] = oldOn || newOn
            // the source and the beat's own settings stay the old ones until the beats are down (or are the new ones if they come in from nothing)
            start["beats.source"] = if (oldOn && !newOn) old["beats.source"] ?: target["beats.source"]!! else target["beats.source"] ?: old["beats.source"]!!
            finish["beats.on"] = newOn
            finish["beats.source"] = target["beats.source"] ?: ""
            target[vol]?.let { finish[vol] = it }
            return SettingsGlide(from, to, now, (seconds * 1000).toLong(), finish) to start
        }
    }
}
