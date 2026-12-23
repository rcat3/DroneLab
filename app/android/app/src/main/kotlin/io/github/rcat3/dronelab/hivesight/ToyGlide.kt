package io.github.rcat3.dronelab.hivesight

import kotlin.math.roundToInt

/**
 * What a recording's toys are doing as far as its commands have said (an others.h Vibe command: 0x41 set, 0x40 stop),
 * and a glide from there to a new command: the levels step along a line over some seconds, as a jump's `toys_s` asks.
 * Pure, so it can be tested; [Player] sends what it makes through the same path as any toys cue.
 */
class ToyState {
    /** Each channel's level, 0 to [TOP]. */
    val levels = IntArray(CHANNELS)

    /** What follows the levels in the last set: speed (2 bytes), react, pattern. Kept so a glide down goes on with the same pattern. */
    var tail: ByteArray = byteArrayOf(100, 0, 0, 0)
        private set

    val active get() = levels.any { it > 0 }

    /** Takes note of a command that was sent. */
    fun see(cmd: ByteArray) {
        if (cmd.isEmpty()) return
        when (cmd[0].toInt() and 0xFF) {
            STOP -> levels.fill(0)
            SET -> parse(cmd)?.let { (mask, lv, t) ->
                for (c in 0 until CHANNELS) if (mask and (1 shl c) != 0) levels[c] = lv[c]
                tail = t
            }
        }
    }

    companion object {
        const val STOP = 0x40
        const val SET = 0x41
        const val CHANNELS = 6
        const val TOP = 20

        /** A set command's channels, their levels and the tail; null if it isn't one that reads. */
        fun parse(cmd: ByteArray): Triple<Int, IntArray, ByteArray>? {
            if (cmd.size < 2 || (cmd[0].toInt() and 0xFF) != SET) return null
            val mask = cmd[1].toInt() and ((1 shl CHANNELS) - 1)
            var at = 2
            val lv = IntArray(CHANNELS)
            for (c in 0 until CHANNELS) if (mask and (1 shl c) != 0) {
                if (at >= cmd.size) return null
                lv[c] = (cmd[at++].toInt() and 0xFF).coerceIn(0, TOP)
            }
            if (at + 3 > cmd.size) return null
            return Triple(mask, lv, cmd.copyOfRange(at, cmd.size))
        }

        fun set(mask: Int, levels: IntArray, tail: ByteArray): ByteArray {
            val out = ArrayList<Byte>()
            out.add(SET.toByte()); out.add(mask.toByte())
            for (c in 0 until CHANNELS) if (mask and (1 shl c) != 0) out.add(levels[c].coerceIn(0, TOP).toByte())
            out.addAll(tail.toList())
            return out.toByteArray()
        }

        fun stop() = byteArrayOf(STOP.toByte())
    }
}

/** A glide of the toys from [from] (their levels when it began) to [target], a set or a stop command, over [ms]. */
class ToyGlide(private val from: IntArray, val target: ByteArray, private val t0: Long, private val ms: Long, private val tail: ByteArray) {
    private val toLevels = IntArray(ToyState.CHANNELS)
    private var toMask = (1 shl ToyState.CHANNELS) - 1
    private var lastSent = from.copyOf()
    private var lastAt = -1_000_000L

    init {
        ToyState.parse(target)?.let { (mask, lv, _) -> toMask = mask; lv.copyInto(toLevels) }
    }

    /** The command to send at [now], if the levels have moved on enough since the last (null: nothing to send yet). [done] is set when the target itself should be sent. */
    fun next(now: Long, state: ToyState): Pair<ByteArray, Boolean>? {
        val p = if (ms <= 0) 1.0 else ((now - t0).toDouble() / ms).coerceIn(0.0, 1.0)
        if (p >= 1.0) return target to true
        if (now - lastAt < MIN_GAP_MS) return null
        var mask = 0
        val lv = IntArray(ToyState.CHANNELS)
        for (c in 0 until ToyState.CHANNELS) {
            if (toMask and (1 shl c) == 0) continue
            lv[c] = (from[c] + (toLevels[c] - from[c]) * p).roundToInt()
            if (lv[c] != lastSent[c]) mask = mask or (1 shl c)
        }
        if (mask == 0) return null
        lastAt = now
        for (c in 0 until ToyState.CHANNELS) if (mask and (1 shl c) != 0) lastSent[c] = lv[c]
        return ToyState.set(mask, lv, tail) to false
    }

    companion object {
        /** The least time between two commands to the unit. */
        const val MIN_GAP_MS = 200L

        /** A glide from what [state] is doing to [target] over [seconds]; a stop is glided down with the pattern it has. */
        fun to(state: ToyState, target: ByteArray, seconds: Double, now: Long): ToyGlide {
            val tail = ToyState.parse(target)?.third ?: state.tail
            return ToyGlide(state.levels.copyOf(), target, now, (seconds * 1000).toLong(), tail)
        }
    }
}
