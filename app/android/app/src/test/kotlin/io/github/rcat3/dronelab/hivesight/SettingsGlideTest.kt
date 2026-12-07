package io.github.rcat3.dronelab.hivesight

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SettingsGlideTest {
    private val off = mapOf<String, Any>("beats.on" to false, "beats.source" to "tone", "beats.beat_hz" to 6.0, "mix.beats_vol" to 0.25, "mix.master" to 1.0, "mix.jitter_ms" to 40)

    @Test fun beatsFadeOutAndSwitchOffAtTheEnd() {
        val old = off + mapOf("beats.on" to true, "beats.beat_hz" to 10.0)
        val (g, start) = SettingsGlide.between(old, off, 0, 4.0)
        assertEquals(true, start["beats.on"]) // still on while they go down
        val (mid, done) = g.at(2000)
        assertFalse(done)
        assertEquals(0.125, mid["mix.beats_vol"]!!, 1e-9)
        assertEquals(8.0, mid["beats.beat_hz"]!!, 1e-9)
        val (end, over) = g.at(4000)
        assertTrue(over)
        assertEquals(0.0, end["mix.beats_vol"]!!, 1e-9)
        assertEquals(false, g.finishFor()["beats.on"])
        assertEquals(0.25, g.finishFor()["mix.beats_vol"])
    }

    @Test fun beatsComeInFromNothing() {
        val target = off + mapOf("beats.on" to true)
        val (g, start) = SettingsGlide.between(off, target, 0, 2.0)
        assertEquals(true, start["beats.on"])
        assertEquals(0.0, g.at(0).first["mix.beats_vol"]!!, 1e-9)
        assertEquals(0.25, g.at(2000).first["mix.beats_vol"]!!, 1e-9)
        assertEquals(true, g.finishFor()["beats.on"])
    }

    @Test fun aCueTakesASettingOutOfTheGlide() {
        val (g, _) = SettingsGlide.between(off + mapOf("mix.master" to 0.5), off, 0, 2.0)
        g.drop("mix.master")
        assertFalse(g.at(1000).first.containsKey("mix.master"))
    }
}
