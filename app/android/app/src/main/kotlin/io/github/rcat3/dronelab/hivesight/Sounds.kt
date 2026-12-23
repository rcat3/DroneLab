package io.github.rcat3.dronelab.hivesight

import android.os.Handler
import android.os.Looper
import org.json.JSONObject
import java.io.File

/**
 * The sound a recording carries, played from the files inside it: the Guide's
 * voice (one track, from `audio {track: voice}`) and music (one track at a
 * time, a new one crossfading over the last). A video's own sound is played by
 * [Pictures] with the video.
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
    private class Playing(val track: TrackPcm, val decoder: AudioFileDecoder, val file: LongArray, val gain: Float)

    private var voice: Playing? = null
    private var music: Playing? = null
    private val handler = Handler(Looper.getMainLooper())
    private val retiring = ArrayList<Playing>()

    /** Lets [p] fade out over [s] seconds, then stops it (a track that has faded to nothing would otherwise go on decoding). */
    private fun retire(p: Playing, s: Float) {
        p.track.fadeTo(0f, s)
        retiring.add(p)
        handler.postDelayed({ synchronized(this) { if (retiring.remove(p)) { p.track.stop(); p.decoder.stop() } } }, (s * 1000).toLong() + 300)
    }

    /** Everything playing fades out over [s] seconds (a cut that takes its time). */
    @Synchronized
    fun fadeOutAll(s: Float) {
        for (p in listOfNotNull(voice, music)) retire(p, s)
        voice = null; music = null
    }

    @Synchronized
    fun play(e: JSONObject) {
        val r = ranges[e.optString("file")] ?: return
        val isVoice = e.optString("track") == "voice"
        val fade = e.optDouble("fade_s", 0.0).coerceIn(0.0, 60.0).toFloat()
        val gain = e.optDouble("gain", 1.0).coerceIn(0.0, 2.0).toFloat()
        val track = TrackPcm()
        if (fade > 0f) { track.setGain(0f); track.fadeTo(gain, fade) } else track.setGain(gain)
        val d = AudioFileDecoder(zip, r[0], r[1], e.optDouble("from_s", 0.0), false, track)
        val now = Playing(track, d, r, gain)
        if (isVoice) {
            voice?.let { if (fade > 0f) retire(it, fade) else { it.track.stop(); it.decoder.stop() } }
            voice = now
            audioOf()?.localVoice?.add(track)
        } else {
            music?.let { old -> if (fade > 0f) retire(old, fade) else old.track.fadeTo(0f, fade) }
            music = now
            audioOf()?.localMedia?.add(track)
        }
        d.start()
    }

    /** `audio_ctl {track: music, paused | seek}`: the music is held or let go, or moved to a place. */
    @Synchronized
    fun control(e: JSONObject) {
        if (e.optString("track") != "music") return
        val p = music ?: return
        if (e.has("paused")) p.track.paused = e.optBoolean("paused")
        if (e.has("seek")) {
            val held = p.track.paused
            p.track.stop(); p.decoder.stop()
            val track = TrackPcm()
            track.setGain(p.gain)
            track.paused = held
            val d = AudioFileDecoder(zip, p.file[0], p.file[1], e.optDouble("seek", 0.0).coerceAtLeast(0.0), false, track)
            music = Playing(track, d, p.file, p.gain)
            audioOf()?.localMedia?.add(track)
            d.start()
        }
    }

    @Synchronized
    fun stop(e: JSONObject) {
        if (e.optString("track") != "music") return
        val fade = e.optDouble("fade_s", 0.0).coerceIn(0.0, 60.0).toFloat()
        music?.let { if (fade > 0f) retire(it, fade) else it.track.fadeTo(0f, fade) }
        music = null
    }

    @Synchronized
    fun release() {
        handler.removeCallbacksAndMessages(null)
        for (p in listOfNotNull(voice, music) + retiring) { p.track.stop(); p.decoder.stop() }
        retiring.clear()
        voice = null; music = null
    }
}
