package io.github.rcat3.dronelab.hivesight

import kotlin.math.cos
import kotlin.math.sin
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class GazeTest {
    private fun rad(d: Double) = Math.toRadians(d).toFloat()
    private fun look(yawDeg: Double, pitchDeg: Double = 0.0): FloatArray {
        val y = rad(yawDeg); val p = rad(pitchDeg)
        return floatArrayOf(sin(y) * cos(p), cos(y) * cos(p), sin(p))
    }
    private fun opts(n: Int, layout: String = "row") =
        GazeLayout.place((0 until n).map { AskedOption(it, "o$it", null, null, null) }, layout, 0f, 0f)

    @Test fun rowIsCentredLeftToRight() {
        val o = opts(3)
        assertEquals(0.0, Math.toDegrees(o[1].yaw.toDouble()), 1e-3)
        assertEquals(-27.0, Math.toDegrees(o[0].yaw.toDouble()), 1e-3)
        assertEquals(27.0, Math.toDegrees(o[2].yaw.toDouble()), 1e-3)
        // four options squeeze together to fit the view, and the panels get narrower
        val four = opts(4)
        assertEquals(70.0, Math.toDegrees((four[3].yaw - four[0].yaw).toDouble()), 1e-3)
        assertTrue(four[0].halfW < o[0].halfW)
        assertEquals(four[0].halfW / 2, four[0].halfH, 1e-6f)
    }

    @Test fun questionSitsAboveEveryOption() {
        for (layout in listOf("row", "stack", "grid")) {
            val o = opts(4, layout)
            val q = GazeLayout.question(o, 0f, 0f, 4f)
            assertEquals(0f, q.yaw, 1e-6f)
            for (x in o) assertTrue(q.pitch - kotlin.math.atan(q.halfH) > x.pitch + kotlin.math.atan(x.halfH))
            assertEquals(q.halfW / 4, q.halfH, 1e-6f)
        }
        // it goes with the group
        val moved = GazeLayout.place(listOf(AskedOption(0, "a", null, null, null)), "row", 0f, 0f, 20f, -30f)
        val q = GazeLayout.question(moved, 0f, 0f, 4f, 20f, -30f)
        assertEquals(20.0, Math.toDegrees(q.yaw.toDouble()), 1e-3)
        assertTrue(q.pitch < 0f)
    }

    @Test fun stackIsTopDownAndFacingShapesIt() {
        val o = opts(2, "stack")
        assertTrue(o[0].pitch > o[1].pitch)
        assertEquals(o[0].yaw, o[1].yaw, 1e-6f)
        // looking steeply down puts them no lower than 20 degrees below level
        val low = GazeLayout.place(listOf(AskedOption(0, "a", null, null, null)), "row", 1f, rad(-60.0))
        assertEquals(-20.0, Math.toDegrees(low[0].pitch.toDouble()), 1e-3)
        assertEquals(1f, low[0].yaw, 1e-6f)
        // an option's own yaw and pitch move it
        val moved = GazeLayout.place(listOf(AskedOption(0, "a", null, 10.0, -5.0)), "row", 0f, 0f)
        assertEquals(10.0, Math.toDegrees(moved[0].yaw.toDouble()), 1e-3)
        assertEquals(-5.0, Math.toDegrees(moved[0].pitch.toDouble()), 1e-3)
    }

    @Test fun gridIsTwoAcrossAndTheGroupCanMoveAndShrink() {
        val g = opts(4, "grid")
        assertEquals(g[0].pitch, g[1].pitch, 1e-6f)
        assertTrue(g[0].pitch > g[2].pitch)
        assertEquals(g[0].yaw, g[2].yaw, 1e-6f)
        assertEquals(-27.0 / cos(g[0].pitch.toDouble()), Math.toDegrees((g[0].yaw - g[1].yaw).toDouble()), 1e-3)
        // three: the last one sits alone in the middle
        val three = opts(3, "grid")
        assertEquals(0.0, Math.toDegrees(three[2].yaw.toDouble()), 1e-3)
        // the whole group moved 30 degrees down, 10 right, and drawn smaller
        val opt = (0 until 4).map { AskedOption(it, "o$it", null, null, null) }
        val moved = GazeLayout.place(opt, "grid", 0f, 0f, 10f, -30f, 0.5f)
        assertEquals(-30.0 + 3.625, Math.toDegrees(moved[0].pitch.toDouble()), 1e-3)
        // below level a sideways step is stretched by 1 / cos(pitch), so panels side by side keep their gap on screen
        assertEquals(10.0 - 6.75 / cos(Math.toRadians(-26.375)), Math.toDegrees(moved[0].yaw.toDouble()), 1e-2)
        val lowGrid = GazeLayout.place(opt, "grid", 0f, 0f, 0f, -30f, 1f)
        val apart = Math.toDegrees((lowGrid[3].yaw - lowGrid[2].yaw).toDouble()) * cos(lowGrid[3].pitch.toDouble())
        assertTrue(apart >= 2 * Math.toDegrees(Math.atan(lowGrid[3].halfW.toDouble())))
        assertTrue(moved[0].halfW < g[0].halfW)
    }

    @Test fun panelsOfAGroupAreTurnedTheSameWay() {
        val opt = (0 until 4).map { AskedOption(it, "o$it", null, null, null) }
        val g = GazeLayout.place(opt, "grid", 0f, 0f, 0f, -30f, 1f)
        for (o in g) {
            for (k in 0..2) {
                assertEquals(g[0].right[k], o.right[k], 1e-6f)
                assertEquals(g[0].up[k], o.up[k], 1e-6f)
                assertEquals(g[0].normal[k], o.normal[k], 1e-6f)
            }
        }
        // each panel is still hit where it is drawn: looking at its centre
        for (o in g) {
            val gz = Gaze(1f, 0f)
            assertEquals(o.index, gz.update(1.1f, o.fwd, g))
        }
    }

    @Test fun lookingFillsTheRingAndPicks() {
        val o = opts(2)
        val g = Gaze(2f)
        val at = look(-13.5) // the left option's centre
        var picked = -1
        var t = 0f
        while (picked < 0 && t < 10f) { picked = g.update(0.1f, at, o); t += 0.1f }
        assertEquals(0, picked)
        // the 0.7 s lockout, then 2 s to fill
        assertEquals(2.7f, t, 0.15f)
        assertEquals(1f, g.progress, 1e-6f)
    }

    @Test fun nothingIsPickedInTheLockout() {
        val o = opts(1)
        val g = Gaze(0.2f)
        repeat(6) { assertEquals(-1, g.update(0.1f, look(0.0), o)) } // 0.6 s
        assertEquals(-1, g.focus)
        assertEquals(0, run { var p = -1; repeat(5) { if (p < 0) p = g.update(0.1f, look(0.0), o) }; p })
    }

    @Test fun lookingAwayDrainsFast() {
        val o = opts(1)
        val g = Gaze(2f, lockout = 0f)
        repeat(10) { g.update(0.1f, look(0.0), o) } // 1 s: half full
        assertEquals(0.5f, g.progress, 1e-4f)
        repeat(3) { g.update(0.1f, look(60.0), o) } // 0.3 s away drains 3 x as fast: 0.45
        assertEquals(0.05f, g.progress, 1e-3f)
        g.update(0.1f, look(60.0), o)
        assertEquals(0f, g.progress, 1e-6f)
        assertEquals(-1, g.focus)
    }

    @Test fun sweepingAcrossDoesNotPick() {
        val o = opts(3)
        val g = Gaze(2f)
        var picked = -1
        var yaw = -40.0
        while (yaw < 40.0) { picked = maxOf(picked, g.update(0.05f, look(yaw), o)); yaw += 1.0 } // 40 ms per degree: 2 s over 80 degrees
        assertEquals(-1, picked)
    }

    @Test fun theEdgeHasSlackForTheOptionAlreadyLookedAt() {
        val o = opts(1)
        val edge = Math.toDegrees(Math.atan(o[0].halfW.toDouble()))
        val g = Gaze(5f, lockout = 0f)
        g.update(0.1f, look(0.0), o)
        assertEquals(0, g.focus)
        g.update(0.1f, look(edge * 1.1), o) // just outside, but it is held on to
        assertEquals(0, g.focus)
        g.update(0.1f, look(edge * 1.5), o)
        assertTrue(g.progress < 0.04f)
        val fresh = Gaze(5f, lockout = 0f)
        fresh.update(0.1f, look(edge * 1.1), o) // not caught from outside
        assertEquals(-1, fresh.focus)
    }

    @Test fun behindOrFarAboveIsNotLookedAt() {
        val o = opts(1)
        val g = Gaze(1f, lockout = 0f)
        g.update(0.1f, look(180.0), o)
        g.update(0.1f, look(0.0, 40.0), o)
        assertEquals(-1, g.focus)
    }

    @Test fun aButtonPicksWhatIsLookedAtOrHighlighted() {
        val o = opts(3)
        val g = Gaze(2f, lockout = 0f)
        assertEquals(-1, g.confirm()) // too soon
        g.update(0.3f, look(0.0), o)
        assertEquals(1, g.focus)
        assertEquals(1, g.confirm())
        assertEquals(1, g.update(0.1f, look(-27.0), o)) // once picked, it stays picked

        val h = Gaze(2f, lockout = 0f)
        h.update(0.3f, look(0.0), o)
        h.move(1, 3) // the highlight goes to the right one while the look stays put
        h.update(0.1f, look(0.0), o)
        assertEquals(2, h.focus)
        assertEquals(0f, h.progress, 1e-6f)
        assertEquals(2, h.confirm())

        val w = Gaze(2f, lockout = 0f)
        w.move(-1, 3)
        assertEquals(2, w.focus) // nothing was highlighted: back goes to the last
        w.update(0.1f, look(90.0), o) // the look is on nothing, where it was when the highlight was put
        assertEquals(2, w.focus)
        w.update(0.1f, look(-27.0), o) // the look moves to an option: it takes over
        assertEquals(0, w.focus)
    }
}
