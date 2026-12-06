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
 * What a recording shows as its picture: black, a colour, a still, or a video
 * played from where it lies inside the recording's zip (so a long video is
 * never unpacked). A `picture` cue's source is put on the [StereoRenderer],
 * through a cut, a fade (out through black and in) or a dissolve (the new
 * picture over the old, which stays on until the new one has its first
 * picture; the renderer holds the two pictures at once, one per slot).
 *
 *   source {kind: black}
 *          {kind: color, rgb}
 *          {kind: image, file, layout}
 *          {kind: file, file, layout, from_s, loop}
 *   transition {effect: cut|fade|dissolve, s}
 *
 * A video's own sound isn't played yet.
 */
class Pictures(
    private val renderer: StereoRenderer,
    /** The surface a video in slot `i` is decoded to. */
    private val surface: (Int) -> Surface?,
    private val zip: File,
    /** name -> [offset, size] of each media file inside [zip]. */
    private val ranges: Map<String, LongArray>,
    /** Where a video's own sound goes. */
    private val audio: () -> AudioEngine? = { null },
) {
    private val thread = HandlerThread("pictures").apply { start() }
    private val h = Handler(thread.looper)
    /** The video on the picture that shows, and the one coming in during a dissolve. */
    private var video: VideoPlayer? = null
    private var inVideo: VideoPlayer? = null
    /** Every video started and not known to be over: one surface has one video decoding to it, whatever happened to the others. */
    private val players = ArrayList<VideoPlayer>()
    /** A dissolve is waiting for its new picture or going on. */
    private var incoming = false

    fun take(source: JSONObject, transition: JSONObject?) {
        val effect = transition?.optString("effect", "cut") ?: "cut"
        val secs = (transition?.optDouble("s", 0.0) ?: 0.0).coerceIn(0.0, 60.0)
        // How the picture going out is framed, as it is now: read here, where the picture's cue is being played, and not in the task
        // below. The cues that come right after it (the next picture's starting zoom and place) are played before that task runs,
        // and would be what was frozen, so the one going out jumped to them.
        val look = Look.now()
        h.post {
            h.removeCallbacksAndMessages(null)
            settle()
            if (effect == "dissolve" && secs > 0.05) {
                dissolve(source, secs, look)
            } else {
                // A fade goes out through black and in once the new one has a picture; the one going out keeps its framing meanwhile
                if (effect != "cut" && secs > 0.05) renderer.slots[renderer.cur].frozen = look
                PictureFlow.take(effect == "cut" || secs <= 0.05, secs, { renderer.pictureMix }, { renderer.pictureMix = it },
                    { from, to, t, done -> ramp({ renderer.pictureMix = it }, from, to, t, done) }) { ready ->
                    swap(source, ready)
                }
            }
        }
    }

    /**
     * The new picture goes into the other slot while the old one stays; once it has its first picture it
     * mixes in over [secs] and then becomes the current one.
     */
    private fun dissolve(source: JSONObject, secs: Double, look: Look) {
        incoming = true
        // The picture going out keeps the look it had when the new one was taken: the settings now belong to the one coming in
        renderer.slots[renderer.cur].frozen = look
        val idx = 1 - renderer.cur
        renderer.slots[idx].clear()
        renderer.dissolveT = 0f
        PictureFlow.dissolve(secs, { ready ->
            val outgoing = video
            // A video going out has to keep its last picture if a second decoder isn't to be had
            val retry: (() -> Unit)? = if (outgoing != null && source.optString("kind") == "file") {
                { h.post { holdOutgoing(source, idx, secs, ready) } }
            } else null
            load(source, idx, { video?.fadeSound(secs); ready() }, retry, secs)
        }, { from, to, t, done -> ramp({ renderer.dissolveT = it }, from, to, t, done) }, ::promote)
    }

    /** No second video decoder: the old video stops where it is (its last picture stays) and the new one tries again. */
    private fun holdOutgoing(source: JSONObject, idx: Int, secs: Double, ready: () -> Unit) {
        if (!incoming) return
        Log.w(TAG, "no second decoder: the old video holds its last picture")
        video?.stop(); video = null
        inVideo?.stop(); inVideo = null
        load(source, idx, ready, null, secs)
    }

    /** The picture coming in becomes the current one; the old one is let go. */
    private fun promote() {
        val old = renderer.cur
        renderer.promote()
        video?.stop()
        video = inVideo; inVideo = null
        renderer.slots[old].clear()
        incoming = false
    }

    /** The picture coming in is dropped, the current one stays. */
    private fun discard() {
        inVideo?.stop(); inVideo = null
        renderer.dissolveT = 0f
        renderer.slots[1 - renderer.cur].clear()
        incoming = false
    }

    /** A new picture arrives while a dissolve is on: it goes to whichever picture it was nearer to. */
    private fun settle() {
        if (!incoming) return
        if (renderer.dissolveT > 0.5f) promote() else discard()
    }

    /** `video {paused | seek}`: the video on the picture is held or let go, or moved to a place. */
    fun video(e: JSONObject) {
        h.post {
            val f = (if (incoming) inVideo else video) ?: return@post
            if (e.has("paused")) f.paused = e.optBoolean("paused")
            if (e.has("seek")) f.seekReq = e.optDouble("seek", 0.0).coerceAtLeast(0.0)
        }
    }

    fun release() {
        h.removeCallbacksAndMessages(null)
        h.post { for (o in players) o.stop(); players.clear(); video = null; inVideo = null }
        thread.quitSafely()
    }

    private fun ramp(set: (Float) -> Unit, from: Float, to: Float, secs: Double, done: () -> Unit) {
        val t0 = System.nanoTime()
        val step = object : Runnable {
            override fun run() {
                val p = ((System.nanoTime() - t0) / 1e9 / secs).toFloat().coerceIn(0f, 1f)
                set(from + (to - from) * p)
                if (p < 1f) h.postDelayed(this, 25) else done()
            }
        }
        step.run()
    }

    /** Puts [src] on the current picture (a cut or a fade). */
    private fun swap(src: JSONObject, ready: () -> Unit) {
        video?.stop(); video = null
        renderer.slots[renderer.cur].frozen = null
        load(src, renderer.cur, ready)
    }

    /**
     * Loads [src] into slot [idx]; [ready] is called when it has its first picture. A video that can't get a
     * decoder, or no picture in time, calls [failed] (when given) instead of [ready]. [soundIn] fades a video's
     * sound in over that many seconds.
     */
    private fun load(src: JSONObject, idx: Int, ready: () -> Unit, failed: (() -> Unit)? = null, soundIn: Double = 0.0) {
        val sl = renderer.slots[idx]
        if (src.optString("kind") == "file") { playVideo(src, idx, ready, failed, soundIn); return }
        when (src.optString("kind")) {
            "color" -> {
                // The colour is a setting too (color.rgb): a recording can change it while it's showing
                Params.set("color.rgb", src.optInt("rgb", 0).toDouble(), persist = false)
                sl.picW = 1280; sl.picH = 720; sl.layout = "mono"
                sl.mode = 3
            }
            "image" -> still(src, sl)
            else -> sl.mode = 0
        }
        ready()
    }

    private fun range(name: String): LongArray? = ranges[name]

    private fun still(src: JSONObject, sl: PictureSlot) {
        val r = range(src.optString("file"))
        if (r == null || r[1] > 64L shl 20) { sl.mode = 0; return }
        try {
            val bytes = ByteArray(r[1].toInt())
            RandomAccessFile(zip, "r").use { it.seek(r[0]); it.readFully(bytes) }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            var sample = 1
            // A 360 picture is spread over the whole sphere, so it gets more pixels (a stereo pair is two of them)
            val limit = when (src.optString("layout", "mono")) { "eq" -> 6144; else -> 4096 }
            while (maxOf(bounds.outWidth, bounds.outHeight) / sample > limit) sample *= 2
            val bmp = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            if (bmp == null) { sl.mode = 0; return }
            // Placed in the eye's frame as the Guide had it: zoom, place and fit are settings (image.*)
            for (k in listOf("zoom", "x", "y")) if (src.has(k)) Params.set("image.$k", src.optDouble(k), persist = false)
            if (src.has("fit")) Params.set("image.fit", src.optString("fit"), persist = false)
            sl.stillW = bmp.width; sl.stillH = bmp.height
            sl.layout = src.optString("layout", "mono")
            // The frame is the whole picture, so that each eye's part of it is 16:9 (the shape each eye's frame has):
            // twice as wide for side-by-side, twice as tall for top-bottom (Geo halves them again)
            sl.picW = if (sl.layout == "sbs") 2560 else 1280
            sl.picH = if (sl.layout == "tb") 1440 else 720
            sl.pendingStill = bmp
            sl.mode = 2
        } catch (e: Exception) {
            Log.w(TAG, "still failed: ${e.message}")
            sl.mode = 0
        }
    }

    private fun playVideo(src: JSONObject, idx: Int, ready: () -> Unit, failed: (() -> Unit)?, soundIn: Double) {
        val sl = renderer.slots[idx]
        val r = range(src.optString("file"))
        if (r == null) { sl.mode = 0; ready(); return }
        // The view's surface isn't made yet for a video at the very start: wait for it a moment
        sl.mode = 0
        // A surface of its own: the last video's decoder may still be letting go of the old one
        renderer.renewSurface(idx)
        PictureFlow.await({ surface(idx) }, { again -> h.postDelayed(again, PictureFlow.EVERY_MS) },
            { surf -> startVideo(src, r, surf, sl, ready, failed, soundIn) }, { ready() })
    }

    private fun startVideo(src: JSONObject, r: LongArray, surf: Surface, sl: PictureSlot, ready: () -> Unit,
                           failed: (() -> Unit)?, soundIn: Double) {
        // A video that is still decoding to this picture's surface (one this class lost track of, or slow to stop) would
        // keep the new one from connecting to it, and the picture would stay black: none stays
        for (o in players.filter { it.slot === sl }) o.stop()
        players.removeAll { it.slot === sl || !it.alive }
        val p = VideoPlayer(zip, r[0], r[1], surf, src.optString("layout", "mono"), src.optDouble("from_s", 0.0),
            src.optBoolean("loop"), sl, audio(), soundIn, failed?.let { f -> { h.post(f); Unit } }) { h.post(ready) }
        if (incoming) inVideo = p else video = p
        players.add(p)
        p.start()
    }

    /** Decodes a video inside the zip to the renderer's surface, paced by its own timestamps. */
    private class VideoPlayer(
        private val zip: File, private val offset: Long, private val size: Long, private val surf: Surface,
        private val layout: String, private val from: Double, private val loop: Boolean,
        val slot: PictureSlot, private val audio: AudioEngine?,
        /** The video's sound fades in over this long (0: at once). */
        private val soundInSecs: Double = 0.0,
        /** Called instead of [onShown] if the video can't start or has no picture in time; null: [onShown] anyway. */
        private val onFailed: (() -> Unit)? = null,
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
            thread = Thread(::run, "video").also { it.start() }
        }

        /** Its sound glides out (a dissolve). */
        fun fadeSound(secs: Double) { sound?.track?.fadeTo(0f, secs.toFloat()) }

        val alive get() = thread?.isAlive == true

        fun stop() {
            running = false
            runCatching { sound?.stop() }
            thread?.interrupt()
            thread?.join(3000)
            if (alive) Log.w(TAG, "a video didn't stop in time")
        }

        private fun run() {
            try {
                FileInputStream(zip).use { fis ->
                    do { playOnce(fis) } while (running && loop)
                }
            } catch (_: InterruptedException) {
            } catch (e: Exception) {
                Log.w(TAG, "video failed: $e")
                if (!told && running && onFailed != null) { told = true; onFailed.invoke() }
            } finally {
                // A video that never got a picture still lets the fade go on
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
                slot.picW = fmt.getInteger(MediaFormat.KEY_WIDTH)
                slot.picH = fmt.getInteger(MediaFormat.KEY_HEIGHT)
                slot.layout = layout
                if (from > 0.0) ex.seekTo((from * 1e6).toLong(), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
                // The video before this one on the same surface may still be letting go of it (a hardware decoder drops
                // its hold a moment after release()), and then configure fails: try again a few times before giving up
                var tries = 0
                while (true) {
                    val c = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME)!!)
                    try {
                        c.configure(fmt, surf, null, 0)
                        c.start()
                        codec = c
                        break
                    } catch (e: Exception) {
                        runCatching { c.release() }
                        if (!running || ++tries >= CONFIGURE_TRIES) throw e
                        Log.w(TAG, "decoder not ready ($e), trying again")
                        Thread.sleep(CONFIGURE_WAIT_MS)
                    }
                }
                val codec = codec!!
                val info = MediaCodec.BufferInfo()
                var inputDone = false
                var firstPts = -1L
                var baseNs = System.nanoTime()
                var shown = false
                var pausedAt = 0L
                val startedNs = System.nanoTime()
                while (running) {
                    // A second decoder that never gives a picture is as good as none
                    if (!shown && onFailed != null && System.nanoTime() - startedNs > NO_PICTURE_NS) throw IllegalStateException("no first picture")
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
                            shown = true; slot.mode = 1
                            if (!told) { told = true; onShown() }
                            // The video's own sound starts with its picture
                            if (audio != null) {
                                val t = TrackPcm()
                                if (soundInSecs > 0.0) { t.setGain(0f); t.fadeTo(1f, soundInSecs.toFloat()) }
                                audio.localMedia.add(t)
                                sound = AudioFileDecoder(zip, offset, size, from, false, t).also { it.start() }
                            }
                        }
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                }
            } finally {
                // The decoder and the extractor go first, and each step on its own: this thread has been interrupted by stop(),
                // and stopping the sound waits (join), which throws at once on an interrupted thread; when it came first it
                // skipped the rest, and the decoder was never released (a hardware decoder, held until the app closed)
                runCatching { codec?.stop() }
                runCatching { codec?.release() }
                runCatching { ex.release() }
                // A video that has played to its end lets its sound finish (it's buffered a little ahead)
                runCatching { if (!running || loop) sound?.stop() }
            }
        }
    }

    companion object {
        private const val TAG = "HiveSightPictures"
        /** How long a video coming in over another may take to show its first picture before it counts as not started. */
        private const val NO_PICTURE_NS = 2_000_000_000L
        /** A decoder that won't configure on a surface the last one is still letting go of: how many tries, and how long between. */
        private const val CONFIGURE_TRIES = 25
        private const val CONFIGURE_WAIT_MS = 80L
    }
}
