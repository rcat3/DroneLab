package io.github.rcat3.dronelab.hivesight

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.util.Log
import java.io.File
import java.io.FileInputStream
import kotlin.math.abs

/** Something the audio engine pulls a block of interleaved stereo (48 kHz) floats from. */
interface Pcm {
    fun pull(out: FloatArray)
}

/**
 * One track of decoded sound for a recording: a decoder thread writes (and
 * waits when the buffer's full, which paces it), the engine pulls. Its level
 * can be faded; one that's faded to nothing, or that has run out, ends.
 */
class TrackPcm : Pcm {
    private val cap = 48000 * 2 * 2 // 2 s of stereo
    private val ring = FloatArray(cap)
    private var head = 0
    private var fill = 0
    private val lock = Object()
    @Volatile private var stopped = false
    @Volatile private var drained = false // the decoder has nothing more
    @Volatile var finished = false; private set
    /** Held: nothing is heard and nothing is used up, until it goes on. */
    @Volatile var paused = false
    private var gain = 1f
    @Volatile private var target = 1f
    @Volatile private var step = 0f

    fun setGain(g: Float) { gain = g; target = g; step = 0f }

    /** Glides to [to] over [secs] seconds; at 0 the track ends. */
    fun fadeTo(to: Float, secs: Float) {
        target = to
        step = if (secs <= 0.005f) abs(to - gain) else abs(to - gain) / (secs * BLOCKS_PER_S)
        if (secs <= 0.005f) gain = to
    }

    /** Blocks while the buffer is full; false once the track's been stopped. */
    fun write(src: FloatArray, n: Int): Boolean {
        var done = 0
        synchronized(lock) {
            while (done < n) {
                if (stopped) return false
                val room = cap - fill
                if (room == 0) { lock.wait(20); continue }
                val k = minOf(room, n - done)
                for (i in 0 until k) ring[(head + fill + i) % cap] = src[done + i]
                fill += k
                done += k
            }
        }
        return true
    }

    fun finishWriting() { drained = true }

    fun stop() {
        stopped = true
        synchronized(lock) { lock.notifyAll() }
        finished = true
    }

    override fun pull(out: FloatArray) {
        val n = out.size
        if (paused) { java.util.Arrays.fill(out, 0f); return }
        synchronized(lock) {
            val k = minOf(fill, n)
            for (i in 0 until k) out[i] = ring[(head + i) % cap]
            head = (head + k) % cap
            fill -= k
            if (k < n) java.util.Arrays.fill(out, k, n, 0f)
            lock.notifyAll()
            if (drained && fill == 0) finished = true
        }
        if (gain != target) {
            gain = if (step <= 0f) target else if (gain < target) minOf(target, gain + step) else maxOf(target, gain - step)
            if (target <= 0f && gain <= 0f) finished = true
        }
        val g = gain
        if (g != 1f) for (i in 0 until n) out[i] *= g
    }

    companion object { private const val BLOCKS_PER_S = 200f }
}

/** Several tracks, summed; the ones that have ended are let go. */
class PcmSum : Pcm {
    private val tracks = java.util.concurrent.CopyOnWriteArrayList<TrackPcm>()
    private var tmp = FloatArray(0)

    fun add(t: TrackPcm) { tracks.add(t) }
    fun clear() { for (t in tracks) t.stop(); tracks.clear() }

    override fun pull(out: FloatArray) {
        java.util.Arrays.fill(out, 0f)
        if (tmp.size != out.size) tmp = FloatArray(out.size)
        for (t in tracks) {
            t.pull(tmp)
            for (i in out.indices) out[i] += tmp[i]
            if (t.finished) { tracks.remove(t); t.stop() }
        }
    }
}

/**
 * Decodes the first sound track of a file inside the recording's zip (a video's
 * own sound, music, the Guide's voice as Opus) into a [TrackPcm], resampled to
 * 48 kHz stereo.
 */
class AudioFileDecoder(
    private val zip: File, private val offset: Long, private val size: Long,
    private val from: Double, private val loop: Boolean, val track: TrackPcm,
) {
    @Volatile private var running = false
    private var thread: Thread? = null

    fun start() {
        running = true
        thread = Thread(::run, "audio-file").also { it.start() }
    }

    fun stop() {
        running = false
        track.stop()
        thread?.interrupt()
        thread?.join(1500)
    }

    private fun run() {
        try {
            FileInputStream(zip).use { fis ->
                do { decodeOnce(fis) } while (running && loop)
            }
        } catch (_: InterruptedException) {
        } catch (e: Exception) {
            Log.w(TAG, "audio failed: ${e.message}")
        }
        if (running) track.finishWriting()
    }

    private fun decodeOnce(fis: FileInputStream) {
        val ex = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            ex.setDataSource(fis.fd, offset, size)
            val idx = (0 until ex.trackCount).firstOrNull {
                ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            } ?: return
            ex.selectTrack(idx)
            val fmt = ex.getTrackFormat(idx)
            if (from > 0.0) ex.seekTo((from * 1e6).toLong(), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            codec = MediaCodec.createDecoderByType(fmt.getString(MediaFormat.KEY_MIME)!!)
            codec.configure(fmt, null, null, 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var inDone = false
            var rate = fmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var ch = fmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            var float = false
            val rs = Resampler()
            while (running) {
                if (!inDone) {
                    val i = codec.dequeueInputBuffer(5_000)
                    if (i >= 0) {
                        val n = ex.readSampleData(codec.getInputBuffer(i)!!, 0)
                        if (n < 0) { codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inDone = true }
                        else { codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0); ex.advance() }
                    }
                }
                val o = codec.dequeueOutputBuffer(info, 5_000)
                if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val f = codec.outputFormat
                    rate = f.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    ch = f.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    float = f.containsKey(MediaFormat.KEY_PCM_ENCODING) &&
                        f.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_FLOAT
                } else if (o >= 0) {
                    val buf = codec.getOutputBuffer(o)!!
                    buf.position(info.offset); buf.limit(info.offset + info.size)
                    val frames = info.size / (ch * if (float) 4 else 2)
                    val stereo = FloatArray(frames * 2)
                    val fb = if (float) buf.asFloatBuffer() else null
                    val sb = if (float) null else buf.asShortBuffer()
                    for (k in 0 until frames) {
                        val l = if (float) fb!!.get(k * ch) else sb!!.get(k * ch) / 32768f
                        val r = if (ch < 2) l else if (float) fb!!.get(k * ch + 1) else sb!!.get(k * ch + 1) / 32768f
                        stereo[2 * k] = l; stereo[2 * k + 1] = r
                    }
                    codec.releaseOutputBuffer(o, false)
                    if (!rs.feed(stereo, frames, rate, track)) return
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                }
            }
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            ex.release()
        }
    }

    /** Linear resampling of interleaved stereo to 48 kHz, continuous across buffers. */
    private class Resampler {
        private var pos = 0.0
        private var prevL = 0f
        private var prevR = 0f

        fun feed(src: FloatArray, n: Int, rate: Int, track: TrackPcm): Boolean {
            if (n == 0) return true
            if (rate == 48000) return track.write(src, n * 2)
            val ratio = rate / 48000.0
            val out = FloatArray(((n / ratio) + 4).toInt() * 2)
            var m = 0
            while (pos < n) {
                val i = pos.toInt()
                val f = (pos - i).toFloat()
                val al = if (i == 0) prevL else src[2 * (i - 1)]
                val ar = if (i == 0) prevR else src[2 * (i - 1) + 1]
                val bl = src[2 * i]; val br = src[2 * i + 1]
                out[m++] = al + (bl - al) * f
                out[m++] = ar + (br - ar) * f
                pos += ratio
            }
            pos -= n
            prevL = src[2 * (n - 1)]; prevR = src[2 * (n - 1) + 1]
            return track.write(out, m)
        }
    }

    companion object { private const val TAG = "HiveSightAudio" }
}
