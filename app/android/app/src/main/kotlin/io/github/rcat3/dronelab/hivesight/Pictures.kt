package io.github.rcat3.dronelab.hivesight

import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.RandomAccessFile

/**
 * What a recording shows as its picture: black, a colour, a still, or a film
 * played from where it lies inside the recording's zip (so a long film is
 * never unpacked). A `picture` cue's source is put on the [StereoRenderer],
 * through a cut or a fade (a dissolve fades too, for now).
 *
 *   source {kind: black}
 *          {kind: color, rgb}
 *          {kind: image, file, layout}
 *          {kind: file, file, layout, from_s, loop}
 *   transition {effect: cut|fade|dissolve, s}
 *
 * A film's own sound isn't played yet.
 */
class Pictures(
    private val renderer: StereoRenderer,
    private val surface: () -> Surface?,
    private val zip: File,
    /** name -> [offset, size] of each media file inside [zip]. */
    private val ranges: Map<String, LongArray>,
    /** Where a film's own sound goes. */
    private val audio: () -> AudioEngine? = { null },
) {
    private val thread = HandlerThread("pictures").apply { start() }
    private val h = Handler(thread.looper)
    private var film: FilmPlayer? = null

    fun take(source: JSONObject, transition: JSONObject?) {
        val effect = transition?.optString("effect", "cut") ?: "cut"
        val secs = (transition?.optDouble("s", 0.0) ?: 0.0).coerceIn(0.0, 60.0)
        h.post {
            h.removeCallbacksAndMessages(null)
            if (effect == "cut" || secs <= 0.05) {
                swap(source) {}; renderer.pictureMix = 1f
            } else {
                // Out through black, the new one in (once it has a picture: the old one's last frame mustn't
                // come back). A dissolve is the same, for now.
                ramp(renderer.pictureMix, 0f, secs / 2) { swap(source) { ramp(0f, 1f, secs / 2) {} } }
            }
        }
    }

    /** `film {paused | seek}`: the film on the picture is held or let go, or moved to a place. */
    fun film(e: JSONObject) {
        h.post {
            val f = film ?: return@post
            if (e.has("paused")) f.paused = e.optBoolean("paused")
            if (e.has("seek")) f.seekReq = e.optDouble("seek", 0.0).coerceAtLeast(0.0)
        }
    }

    fun release() {
        h.removeCallbacksAndMessages(null)
        h.post { film?.stop(); film = null }
        thread.quitSafely()
    }

    private fun ramp(from: Float, to: Float, secs: Double, done: () -> Unit) {
        val t0 = System.nanoTime()
        val step = object : Runnable {
            override fun run() {
                val p = ((System.nanoTime() - t0) / 1e9 / secs).toFloat().coerceIn(0f, 1f)
                renderer.pictureMix = from + (to - from) * p
                if (p < 1f) h.postDelayed(this, 25) else done()
            }
        }
        step.run()
    }

    private fun swap(src: JSONObject, ready: () -> Unit) {
        film?.stop(); film = null
        if (src.optString("kind") == "file") { playFilm(src, ready); return }
        when (src.optString("kind")) {
            "color" -> {
                // The colour is a setting too (color.rgb): a recording can change it while it's showing
                Params.set("color.rgb", src.optInt("rgb", 0).toDouble(), persist = false)
                renderer.picW = 1280; renderer.picH = 720; renderer.layoutOverride = "mono"
                renderer.pictureMode = 3
            }
            "image" -> still(src)
            else -> renderer.pictureMode = 0
        }
        ready()
    }

    private fun range(name: String): LongArray? = ranges[name]

    private fun still(src: JSONObject) {
        val r = range(src.optString("file"))
        if (r == null || r[1] > 64L shl 20) { renderer.pictureMode = 0; return }
        try {
            val bytes = ByteArray(r[1].toInt())
            RandomAccessFile(zip, "r").use { it.seek(r[0]); it.readFully(bytes) }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            while (maxOf(bounds.outWidth, bounds.outHeight) / sample > 4096) sample *= 2
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            if (bmp == null) { renderer.pictureMode = 0; return }
            // Placed in the eye's frame as the Guide had it: zoom, place and fit are settings (image.*)
            for (k in listOf("zoom", "x", "y")) if (src.has(k)) Params.set("image.$k", src.optDouble(k), persist = false)
            if (src.has("fit")) Params.set("image.fit", src.optString("fit"), persist = false)
            renderer.stillW = bmp.width; renderer.stillH = bmp.height
            renderer.picW = 1280; renderer.picH = 720
            renderer.layoutOverride = src.optString("layout", "mono")
            renderer.pendingStill = bmp
            renderer.pictureMode = 2
        } catch (e: Exception) {
            Log.w(TAG, "still failed: ${e.message}")
            renderer.pictureMode = 0
        }
    }

    private fun playFilm(src: JSONObject, ready: () -> Unit, waited: Int = 0) {
        val r = range(src.optString("file")); val surf = surface()
        if (r == null) { renderer.pictureMode = 0; ready(); return }
        if (surf == null) {
            // The view's surface isn't made yet (a film at the very start): wait for it a moment
            renderer.pictureMode = 0
            if (waited < 80) h.postDelayed({ playFilm(src, ready, waited + 1) }, 50) else ready()
            return
        }
        film = FilmPlayer(zip, r[0], r[1], surf, src.optString("layout", "mono"), src.optDouble("from_s", 0.0),
            src.optBoolean("loop"), renderer, audio()) { h.post(ready) }.also { it.start() }
    }

    /** Decodes a film inside the zip to the renderer's surface, paced by its own timestamps. */
    private class FilmPlayer(
        private val zip: File, private val offset: Long, private val size: Long, private val surf: Surface,
        private val layout: String, private val from: Double, private val loop: Boolean,
        private val renderer: StereoRenderer, private val audio: AudioEngine?,
        /** Called once, when the first frame is on the picture. */
        private val onShown: () -> Unit = {},
    ) {
        private var told = false
        @Volatile private var running = false
        private var thread: Thread? = null
        @Volatile var paused = false
        @Volatile var seekReq = -1.0
        @Volatile private var sound: AudioFileDecoder? = null

        fun start() {
            running = true
            thread = Thread(::run, "film").also { it.start() }
        }

        fun stop() {
            running = false
            sound?.stop()
            thread?.interrupt()
            thread?.join(1500)
        }

        private fun run() {
            try {
                FileInputStream(zip).use { fis ->
                    do { playOnce(fis) } while (running && loop)
                }
            } catch (_: InterruptedException) {
            } catch (e: Exception) {
                Log.w(TAG, "film failed: ${e.message}")
            }            finally {
                // A film that never got a picture still lets the fade go on
                if (!told && running) { told = true; onShown() }
            }
        }

        private fun playOnce(fis: FileInputStream) {
            val ex = MediaExtractor()
            var codec: MediaCodec? = null
            try {
                ex.setDataSource(fis.fd, offset, size)
                val track = (0 until ex.trackCount).firstOrNull {
                    ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
                } ?: return
                ex.selectTrack(track)
                val fmt = ex.getTrackFormat(track)
                renderer.picW = fmt.getInteger(MediaFormat.KEY_WIDTH)
                renderer.picH = fmt.getInteger(MediaFormat.KEY_HEIGHT)
                renderer.layoutOverride = layout
                if (from > 0.0) ex.seekTo((from * 1e6).toLong(), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                codec = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME)!!)
                codec.configure(fmt, surf, null, 0)
                codec.start()
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var firstPts = -1L
                var baseNs = System.nanoTime()
                var shown = false
                var pausedAt = 0L
                while (running) {
                    // Held: nothing moves, and the time it was held for isn't counted
                    if (paused) {
                        if (pausedAt == 0L) { pausedAt = System.nanoTime(); sound?.track?.paused = true }
                        Thread.sleep(20)
                        continue
                    }
                    if (pausedAt != 0L) { baseNs += System.nanoTime() - pausedAt; pausedAt = 0L; sound?.track?.paused = false }
                    val seek = seekReq
                    if (seek >= 0.0) {
                        seekReq = -1.0
                        ex.seekTo((seek * 1e6).toLong(), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                        codec.flush()
                        inputDone = false; firstPts = -1L; baseNs = System.nanoTime()
                        if (sound != null) {
                            sound?.stop()
                            val t = TrackPcm()
                            audio?.localMedia?.add(t)
                            sound = AudioFileDecoder(zip, offset, size, seek, false, t).also { it.start() }
                        }
                    }
                    if (!inputDone) {
                        val i = codec.dequeueInputBuffer(5_000)
                        if (i >= 0) {
                            val n = ex.readSampleData(codec.getInputBuffer(i)!!, 0)
                            if (n < 0) {
                                codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                                inputDone = true
                            } else {
                                codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0)
                                ex.advance()
                            }
                        }
                    }
                    val o = codec.dequeueOutputBuffer(info, 5_000)
                    if (o >= 0) {
                        if (firstPts < 0) firstPts = info.presentationTimeUs
                        val due = baseNs + (info.presentationTimeUs - firstPts) * 1000
                        val wait = (due - System.nanoTime()) / 1_000_000
                        if (wait > 0) Thread.sleep(wait)
                        codec.releaseOutputBuffer(o, true)
                        if (!shown) {
                            shown = true; renderer.pictureMode = 1
                            if (!told) { told = true; onShown() }
                            // The film's own sound starts with its picture
                            if (audio != null) {
                                val t = TrackPcm()
                                audio.localMedia.add(t)
                                sound = AudioFileDecoder(zip, offset, size, from, false, t).also { it.start() }
                            }
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            } finally {
                // A film that has played to its end lets its sound finish (it's buffered a little ahead)
                if (!running || loop) sound?.stop()
                runCatching { codec?.stop() }
                runCatching { codec?.release() }
                ex.release()
            }
        }
    }

    companion object {
        private const val TAG = "HiveSightPictures"
    }
}
