package io.github.rcat3.dronelab.hivesight

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ToyGlideTest {
    private fun set(mask: Int, vararg lv: Int) = ToyState.set(mask, IntArray(6).also { a -> var i = 0; for (c in 0 until 6) if (mask and (1 shl c) != 0) a[c] = lv[i++] }, byteArrayOf(100, 0, 0, 0))

    @Test fun stateFollowsCommands() {
        val s = ToyState()
        s.see(set(0b11, 4, 8))
        assertEquals(4, s.levels[0]); assertEquals(8, s.levels[1]); assertTrue(s.active)
        s.see(set(0b10, 2))
        assertEquals(4, s.levels[0]); assertEquals(2, s.levels[1])
        s.see(ToyState.stop())
        assertTrue(!s.active)
    }

    @Test fun glidesUpInSteps() {
        val s = ToyState()
        s.see(set(0b1, 2))
        val g = ToyGlide.to(s, set(0b1, 10), 4.0, 0)
        assertNull(g.next(100, s))
        val mid = g.next(2000, s)!!
        assertTrue(!mid.second)
        assertEquals(6, ToyState.parse(mid.first)!!.second[0])
        assertNull(g.next(2100, s)) // too soon, and the level hasn't moved
        val end = g.next(4000, s)!!
        assertTrue(end.second)
        assertArrayEquals(set(0b1, 10), end.first)
    }

    @Test fun glidesDownToStopWithItsPattern() {
        val s = ToyState()
        s.see(ToyState.set(0b1, intArrayOf(10, 0, 0, 0, 0, 0), byteArrayOf(50, 0, 3, 1, 'W'.code.toByte())))
        val g = ToyGlide.to(s, ToyState.stop(), 2.0, 0)
        val mid = g.next(1000, s)!!
        val (mask, lv, tail) = ToyState.parse(mid.first)!!
        assertEquals(1, mask); assertEquals(5, lv[0])
        assertArrayEquals(byteArrayOf(50, 0, 3, 1, 'W'.code.toByte()), tail)
        val end = g.next(2000, s)!!
        assertTrue(end.second); assertArrayEquals(ToyState.stop(), end.first)
    }
}
