package io.github.rcat3.dronelab.hivesight

import org.json.JSONObject
import java.io.File

/**
 * The sound a recording carries, played from the files inside it: the Guide's
 * voice (one track, from `audio {track: voice}`) and music (one track at a
 * time, a new one crossfading over the last). A film's own sound is played by
 * [Pictures] with the film.
 *
 *   audio {track: voice|music, file, from_s, gain, fade_s}
 *   audio_stop {track: music, fade_s}
 */
class Sounds(
    private val audioOf: () -> AudioEngine?,
    private val zip: File,
    /** name -> [offset, size] of each media file inside [zip]. */
    private val ranges: Map<String, LongArray>,
) {
    private class Playing(val track: TrackPcm, val decoder: AudioFileDecoder)

    private var voice: Playing? = null
    private var music: Playing? = null

    @Synchronized
    fun play(e: JSONObject) {
        val r = ranges[e.optString("file")] ?: return
        val isVoice = e.optString("track") == "voice"
        val fade = e.optDouble("fade_s", 0.0).coerceIn(0.0, 60.0).toFloat()
        val gain = e.optDouble("gain", 1.0).coerceIn(0.0, 2.0).toFloat()
        val track = TrackPcm()
        if (fade > 0f) { track.setGain(0f); track.fadeTo(gain, fade) } else track.setGain(gain)
        val d = AudioFileDecoder(zip, r[0], r[1], e.optDouble("from_s", 0.0), false, track)
        val now = Playing(track, d)
        if (isVoice) {
            voice?.let { it.track.stop(); it.decoder.stop() }
            voice = now
            audioOf()?.localVoice?.add(track)
        } else {
            music?.let { old -> old.track.fadeTo(0f, fade) }
            music = now
            audioOf()?.localMedia?.add(track)
        }
        d.start()
    }

    @Synchronized
    fun stop(e: JSONObject) {
        if (e.optString("track") != "music") return
        music?.track?.fadeTo(0f, e.optDouble("fade_s", 0.0).coerceIn(0.0, 60.0).toFloat())
        music = null
    }

    @Synchronized
    fun release() {
        for (p in listOfNotNull(voice, music)) { p.track.stop(); p.decoder.stop() }
        voice = null; music = null
    }
}
