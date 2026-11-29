package io.github.rcat3.dronelab.hivesight

import org.junit.Assert.assertEquals
import org.junit.Test

class PictureFlowTest {
    /** Records what happens, in order, with a ramp that finishes at once. */
    private class Rig {
        val log = ArrayList<String>()
        var mix = 1f
        var ready: (() -> Unit)? = null

        fun take(cut: Boolean, secs: Double = 2.0) = PictureFlow.take(
            cut, secs, { mix }, { mix = it; log.add("mix $it") },
            { from, to, s, done -> log.add("ramp $from->$to ${s}s"); mix = to; done() },
            { r -> log.add("swap"); ready = r },
        )
    }

    @Test fun cutSwapsThenShows() {
        val r = Rig()
        r.take(cut = true)
        assertEquals(listOf("swap", "mix 1.0"), r.log)
    }

    @Test fun fadeGoesOutThenSwapsAndWaitsForThePicture() {
        val r = Rig()
        r.take(cut = false, secs = 2.0)
        // out through black, swapped, and the new picture not yet coming in
        assertEquals(listOf("ramp 1.0->0.0 1.0s", "swap"), r.log)
        r.ready!!.invoke()
        assertEquals(listOf("ramp 1.0->0.0 1.0s", "swap", "ramp 0.0->1.0 1.0s"), r.log)
        assertEquals(1f, r.mix, 0f)
    }

    @Test fun dissolveWaitsForThePictureThenMixesAcrossWithoutAnyDip() {
        val log = ArrayList<String>()
        var ready: (() -> Unit)? = null
        PictureFlow.dissolve(3.0, { r -> log.add("prepare"); ready = r },
            { from, to, s, done -> log.add("ramp $from->$to ${s}s"); done() }, { log.add("finish") })
        // the old picture stays on while the new one isn't there: nothing mixes yet
        assertEquals(listOf("prepare"), log)
        ready!!.invoke()
        // the whole time is the mix (a fade would be two halves through black), then the new one takes over
        assertEquals(listOf("prepare", "ramp 0.0->1.0 3.0s", "finish"), log)
    }

    @Test fun awaitFindsAtOnce() {
        var got: String? = null
        PictureFlow.await({ "s" }, { error("no need to wait") }, { got = it }, { error("no") })
        assertEquals("s", got)
    }

    @Test fun awaitWaitsForTheSurface() {
        var surface: String? = null
        val queued = ArrayList<() -> Unit>()
        var got: String? = null
        PictureFlow.await({ surface }, { queued.add(it) }, { got = it }, { error("gave up") })
        repeat(5) { queued.removeAt(0)() }       // still none after five tries
        assertEquals(null, got)
        surface = "s"
        queued.removeAt(0)()
        assertEquals("s", got)
        assertEquals(0, queued.size)
    }

    @Test fun awaitGivesUpAfterTheTries() {
        val queued = ArrayList<() -> Unit>()
        var gaveUp = 0
        PictureFlow.await<String>({ null }, { queued.add(it) }, { error("found") }, { gaveUp++ })
        var tries = 0
        while (queued.isNotEmpty()) { queued.removeAt(0)(); tries++ }
        assertEquals(PictureFlow.TRIES, tries)
        assertEquals(1, gaveUp)
    }
}
