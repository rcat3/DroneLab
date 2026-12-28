package io.github.rcat3.dronelab.hivesight

import kotlin.math.abs
import kotlin.math.atan
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.tan

/**
 * Where a choice put to the viewer ([Asking]) sits and how it is picked by looking: pure maths and state, no Android,
 * tested by GazeTest.kt. The world is the head tracker's: x east-ish, y north-ish, z up, yaw clockwise from y, with
 * "north" the way the viewer faced at the last recenter.
 */

/**
 * One option on offer, a flat panel: [fwd] is the direction to its centre; [right], [up] and [normal] (unit vectors) are its
 * frame, which comes from [frameYaw] and [framePitch] (the way the whole group faces), so that every panel of a group is
 * turned the same way and the edges line up, instead of each leaning toward its own centre. [halfW] and [halfH] are tan
 * of half its angle.
 */
class GazeOption(
    val index: Int, val yaw: Float, val pitch: Float, val halfW: Float, val halfH: Float,
    frameYaw: Float = yaw, framePitch: Float = pitch,
) {
    val fwd = floatArrayOf((sin(yaw) * cos(pitch)), (cos(yaw) * cos(pitch)), sin(pitch))
    val normal = floatArrayOf((sin(frameYaw) * cos(framePitch)), (cos(frameYaw) * cos(framePitch)), sin(framePitch))
    val right = floatArrayOf(cos(frameYaw), -sin(frameYaw), 0f)
    val up = floatArrayOf(-sin(frameYaw) * sin(framePitch), -cos(frameYaw) * sin(framePitch), cos(framePitch))
}

object GazeLayout {
    /** Room across the view for a row of options, degrees between the outer centres. */
    private const val ROW_SPAN_DEG = 70f
    private const val ROW_STEP_DEG = 27f
    private const val STACK_STEP_DEG = 14.5f

    /** A grid is two across, and rows as close as a stack's. */
    private const val GRID_STEP_DEG = 27f
    private const val MAX_HALF_W_DEG = 12f

    /** How far up or down from level the options may sit, whatever way the viewer looks when they appear. */
    private const val MAX_PITCH_DEG = 20f

    /**
     * Where [options] sit for a viewer facing [facingYaw], [facingPitch] (radians): a `row` (left to right), a `stack`
     * (top down) or a `grid` (two across, filled left to right then down; a last one on its own is centred), centred on
     * the way they face, then the whole group moved [groupYaw] right and [groupPitch] up (degrees) and drawn [size] times
     * as big, and each option moved by its own `yaw` and `pitch` (degrees) if it has them. Panels are twice as wide as high.
     */
    fun place(
        options: List<AskedOption>, layout: String, facingYaw: Float, facingPitch: Float,
        groupYaw: Float = 0f, groupPitch: Float = 0f, size: Float = 1f,
    ): List<GazeOption> {
        val n = options.size
        val grid = layout == "grid" && n > 1
        val step = if (layout == "stack" || grid) 0f else if (n > 1) min(ROW_STEP_DEG, ROW_SPAN_DEG / (n - 1)) else 0f
        val halfWDeg = (if (layout == "stack" || n == 1) MAX_HALF_W_DEG else if (grid) min(MAX_HALF_W_DEG, 0.45f * GRID_STEP_DEG) else min(MAX_HALF_W_DEG, 0.45f * step)) * size
        val halfW = tan(Math.toRadians(halfWDeg.toDouble())).toFloat()
        val base = facingPitch.coerceIn(rad(-MAX_PITCH_DEG), rad(MAX_PITCH_DEG))
        val rows = (n + 1) / 2
        return options.mapIndexed { i, o ->
            val k = i - (n - 1) / 2f
            var dyaw = if (layout == "stack" || grid) 0f else k * step
            var dpitch = if (layout == "stack") -k * STACK_STEP_DEG else 0f
            if (grid) {
                val row = i / 2
                val inRow = if (row == rows - 1 && n % 2 == 1) 1 else 2
                dyaw = if (inRow == 1) 0f else (if (i % 2 == 0) -0.5f else 0.5f) * GRID_STEP_DEG * size
                dpitch = -(row - (rows - 1) / 2f) * STACK_STEP_DEG * size
            } else if (layout == "stack") dpitch *= size
            else dyaw *= size
            val pitch = (base + rad(groupPitch + dpitch + (o.pitch?.toFloat() ?: 0f))).coerceIn(rad(-70f), rad(70f))
            // Sideways steps are angles round the vertical axis, which cover less of the view the further from level a
            // panel is (by cos pitch): stretched back, so a lower row of a grid doesn't crowd together
            val spread = 1f / max(0.3f, cos(pitch))
            GazeOption(
                o.index,
                facingYaw + rad(groupYaw + dyaw * spread + (o.yaw?.toFloat() ?: 0f)),
                pitch,
                halfW, halfW / 2f,
                facingYaw + rad(groupYaw), (base + rad(groupPitch)).coerceIn(rad(-70f), rad(70f)),
            )
        }
    }

    /**
     * Where the question of a choice sits: a panel (not an option: nothing picks it) centred over the group [options] that
     * [place] put there for the same facing and group move, clear of the highest of them. [aspect] is its width over height.
     */
    fun question(
        options: List<GazeOption>, facingYaw: Float, facingPitch: Float, aspect: Float,
        groupYaw: Float = 0f, groupPitch: Float = 0f, size: Float = 1f,
    ): GazeOption {
        val halfW = tan(Math.toRadians((QUESTION_HALF_W_DEG * size).toDouble())).toFloat()
        val halfH = halfW / aspect
        val base = facingPitch.coerceIn(rad(-MAX_PITCH_DEG), rad(MAX_PITCH_DEG))
        val top = options.maxOf { it.pitch + atan(it.halfH) }
        val pitch = (top + rad(QUESTION_GAP_DEG * size) + atan(halfH)).coerceAtMost(rad(70f))
        val yaw = facingYaw + rad(groupYaw)
        return GazeOption(-1, yaw, pitch, halfW, halfH, yaw, (base + rad(groupPitch)).coerceIn(rad(-70f), rad(70f)))
    }

    private const val QUESTION_HALF_W_DEG = 24f
    private const val QUESTION_GAP_DEG = 2.5f

    private fun rad(d: Float) = Math.toRadians(d.toDouble()).toFloat()
}

/**
 * Picking by looking. [update] is called each frame with the way the viewer looks (a unit vector in the world); an option
 * the look rests on fills a ring over [dwell] seconds and is picked when it is full. Looking away drains it quickly. Nothing
 * is picked in the first [lockout] seconds after the options appear, so a look that was already there does nothing. A
 * controller can [move] a highlight and [confirm] it; the highlight holds until the look moves to something else.
 */
class Gaze(val dwell: Float, val lockout: Float = 0.7f, val manual: Boolean = false) {
    /** Seconds since the options appeared. */
    var age = 0f; private set

    /** The option the look (or the controller's highlight) is on, as a position in the list; -1 for none. */
    var focus = if (manual) 0 else -1; private set

    /** How full the ring is, 0 to 1. */
    var progress = 0f; private set

    /** The option picked, as a position in the list; -1 for none yet. */
    var picked = -1; private set

    // Controller only: the highlight starts on the first option, and where the viewer looks does nothing
    private var pinned = if (manual) 0 else -1
    private var gazeAtPin = -1
    private var lastHit = -1

    /** Whether the look is on [o] (a little more generously for the one it is already on, so the edge doesn't flicker). */
    private fun inside(g: FloatArray, o: GazeOption, slack: Float): Boolean {
        val gn = g[0] * o.normal[0] + g[1] * o.normal[1] + g[2] * o.normal[2]
        if (gn <= 0.1f) return false
        // where the look meets the panel's plane (through its centre, facing along its normal), measured from the centre
        val k = (o.fwd[0] * o.normal[0] + o.fwd[1] * o.normal[1] + o.fwd[2] * o.normal[2]) / gn
        val px = g[0] * k - o.fwd[0]
        val py = g[1] * k - o.fwd[1]
        val pz = g[2] * k - o.fwd[2]
        val tx = px * o.right[0] + py * o.right[1] + pz * o.right[2]
        val ty = px * o.up[0] + py * o.up[1] + pz * o.up[2]
        return abs(tx) <= o.halfW * slack && abs(ty) <= o.halfH * slack
    }

    /** Moves on by [dt] seconds with the viewer looking along [g]. Returns the position picked, or -1. */
    fun update(dt: Float, g: FloatArray, options: List<GazeOption>): Int {
        age += dt
        if (picked >= 0) return picked
        if (manual) return -1
        var hit = -1
        if (age >= lockout) {
            if (focus in options.indices && inside(g, options[focus], SLACK)) hit = focus
            else for (i in options.indices) if (inside(g, options[i], 1f)) { hit = i; break }
        }
        lastHit = hit
        if (pinned >= 0 && hit == gazeAtPin) {
            // a highlight put there by a button holds while the look stays where it was
            focus = pinned; progress = 0f
            return -1
        }
        pinned = -1
        if (hit >= 0) {
            if (hit != focus) { focus = hit; progress = 0f }
            progress = min(1f, progress + dt / dwell)
            if (progress >= 1f) picked = focus
        } else {
            progress = max(0f, progress - dt * DRAIN / dwell)
            if (progress <= 0f) focus = -1
        }
        return picked
    }

    /** A controller moved the highlight by [delta] places (wrapping round the [n] options). */
    fun move(delta: Int, n: Int) {
        if (n <= 0 || picked >= 0) return
        val base = if (pinned >= 0) pinned else focus
        pinned = if (base < 0) (if (delta > 0) 0 else n - 1) else ((base + delta) % n + n) % n
        gazeAtPin = lastHit
        focus = pinned
        progress = 0f
    }

    /** Forgets what was picked, so that it (or another) can be picked again; the highlight stays where it is. */
    fun again() {
        picked = -1
        progress = 0f
    }

    /** A controller's Confirm: picks the highlighted option (or the one looked at). Returns the position, or -1. */
    fun confirm(): Int {
        if (picked >= 0) return picked
        if (age < CONFIRM_LOCKOUT) return -1
        val i = if (pinned >= 0) pinned else focus
        if (i >= 0) { picked = i; progress = 1f }
        return picked
    }

    companion object {
        /** An option the look is already on counts a fifth bigger, so that the edge doesn't flicker. */
        const val SLACK = 1.2f

        /** The ring empties this many times faster than it fills. */
        const val DRAIN = 3f

        /** A button can't pick in the first moments, in case it was already pressed. */
        const val CONFIRM_LOCKOUT = 0.25f
    }
}
