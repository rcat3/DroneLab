package io.github.rcat3.dronelab.hivesight

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/** The same cases as app/test/hivesight_story_test.dart: the Guide's story logic and this port must agree. */
class StoryTest {
    private fun words(t: Double) = """{"t": $t, "type": "words", "text": "x"}"""

    /** [scenes]: id to the scene's JSON, `{"events": [...], "next": {...}}` (events default to one words cue at 10 s). */
    private fun story(vararg scenes: Pair<String, String>, entry: String = "a", vars: String = "{}"): Story {
        val files = HashMap<String, String>()
        val g = JSONObject()
        for ((id, text) in scenes) {
            val m = JSONObject(text)
            val events = m.optJSONArray("events") ?: JSONArray("[${words(10.0)}]")
            files["$id.json"] = JSONObject().put("events", events).toString()
            val o = JSONObject().put("timeline", "$id.json")
            m.optJSONObject("next")?.let { o.put("next", it) }
            g.put(id, o)
        }
        val graph = JSONObject().put("format", 1).put("entry", entry).put("vars", JSONObject(vars)).put("scenes", g)
        return Story.parse(graph.toString()) { files.getValue(it) }
    }

    private fun holds(c: String, v: Map<String, Any?> = emptyMap()) = Cond.parse(c).holds(v)

    @Test fun conditionsNumbersTextLogic() {
        val v = mapOf("toy_count" to 2, "battery" to 15, "name" to "Alex", "charging" to false)
        assertTrue(holds("toy_count >= 2", v))
        assertFalse(holds("toy_count > 2", v))
        assertTrue(holds("toy_count == 2 and battery < 20", v))
        assertTrue(holds("toy_count == 3 or battery < 20", v))
        assertTrue(holds("not charging", v))
        assertFalse(holds("!charging && battery != 15", v))
        assertTrue(holds("name == \"alex\"", v))
        assertTrue(holds("name contains 'LE'", v))
        assertTrue(holds("(toy_count == 1 or toy_count == 2) and not (battery > 50)", v))
        assertTrue(holds("2 < 10"))
        assertTrue(holds("true"))
        assertTrue(holds("1.5 <= 1.5"))
    }

    @Test fun aMissingValueNeverTakesABranchByAccident() {
        assertFalse(holds("battery > 10"))
        assertFalse(holds("battery < 10"))
        assertFalse(holds("battery == 10"))
        assertTrue(holds("battery != 10"))
        assertFalse(holds("name contains \"a\""))
        assertTrue(holds("battery == null"))
    }

    @Test fun namesStartingWithAWordAreNames() {
        assertTrue(holds("order > 1 and notable == 2", mapOf("order" to 3, "notable" to 2)))
        assertTrue(holds("visits.intro-1 == 0", mapOf("visits.intro-1" to 0)))
        assertEquals(setOf("a", "visits.b"), Cond.parse("a > 1 and visits.b == 2").names)
    }

    @Test fun mistakesSayWhere() {
        for (bad in listOf("", "toy_count >=", "(a", "a b", "\"open", "a & b")) {
            try {
                Cond.parse(bad)
                fail("'$bad' should not parse")
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    @Test fun gotoCarriesOnByDefaultAndCutIsAskedFor() {
        val g = story(
            "a" to """{"next": {"do": "goto", "scene": "b", "at": "drop"}}""",
            "b" to """{"events": [{"t": 4, "type": "marker", "name": "drop"}, ${words(10.0)}],
                       "next": {"do": "goto", "scene": "a", "at": 2.5, "cut": true}}""",
        )
        val r = StoryRunner(g)
        assertEquals("Go(a, 0.0, cut)", r.begin().toString())
        assertEquals("Go(b, 4.0)", r.sceneEnded().toString())
        assertEquals("Go(a, 2.5, cut)", r.sceneEnded().toString())
        assertEquals(mapOf("a" to 2, "b" to 1), r.visits)
    }

    @Test fun aSceneWithNoExitStops() {
        val r = StoryRunner(story("a" to "{}"))
        r.begin()
        assertTrue(r.sceneEnded() is Stopped)
    }

    @Test fun endNamesSeveralEnds() {
        val g = story(
            "a" to """{"events": [{"t": 1, "type": "choice",
                "options": [{"when": "toy_count > 0", "do": {"do": "end", "name": "toys"}}],
                "default": {"do": "end", "name": "plain"}}]}""",
        )
        val cue = g.scenes.getValue("a").events[0]
        var r = StoryRunner(g, mapOf("toy_count" to 1))
        r.begin()
        assertEquals("toys", (r.cue(cue) as Ended).name)
        r = StoryRunner(g, mapOf("toy_count" to 0))
        r.begin()
        assertEquals("plain", (r.cue(cue) as Ended).name)
    }

    @Test fun variablesAndVisitsSteerAChoice() {
        val g = story(
            "a" to """{"events": [
                {"t": 1, "type": "set_var", "name": "score", "add": 2},
                {"t": 2, "type": "choice",
                 "options": [{"when": "score >= 4", "do": {"do": "goto", "scene": "win"}},
                             {"when": "visits.a > 1", "do": {"do": "goto", "scene": "again"}}],
                 "default": {"do": "goto", "scene": "a", "cut": true}}]}""",
            "win" to "{}",
            "again" to "{}",
            vars = """{"score": 0}""",
        )
        val ev = g.scenes.getValue("a").events
        val r = StoryRunner(g)
        r.begin()
        r.setVar(ev[0])
        assertEquals("Go(a, 0.0, cut)", r.cue(ev[1]).toString()) // score 2, first visit: the default
        r.setVar(ev[0])
        assertEquals("Go(win, 0.0)", r.cue(ev[1]).toString()) // score 4
    }

    @Test fun gosubComesBackToWhereItWasCalledOrToItsThen() {
        val g = story(
            "a" to """{"events": [{"t": 3, "type": "jump", "do": {"do": "gosub", "scene": "s"}}, ${words(10.0)}],
                       "next": {"do": "gosub", "scene": "s", "then": {"do": "end", "name": "done"}}}""",
            "s" to "{}",
        )
        val r = StoryRunner(g)
        r.begin()
        assertEquals("Go(s, 0.0)", r.cue(g.scenes.getValue("a").events[0]).toString())
        assertEquals(1, r.depth)
        assertEquals("Go(a, 3.0)", r.sceneEnded().toString()) // s has no exit: it returns
        assertEquals(0, r.depth)
        assertEquals("a", r.scene)
        r.sceneEnded() // a's exit: gosub s then end
        assertEquals("Ended(done)", r.sceneEnded().toString())
    }

    @Test fun callsCanNotNestForEver() {
        val g = story("a" to """{"next": {"do": "gosub", "scene": "a", "then": {"do": "stop"}}}""")
        val r = StoryRunner(g)
        r.begin()
        var step = r.sceneEnded()
        var n = 0
        while (step is Go && n++ < 100) step = r.sceneEnded()
        assertTrue(step is Stopped)
        assertEquals(STORY_MAX_DEPTH, n)
    }

    @Test fun loopNTimesThenCarryOn() {
        val g = story(
            "a" to """{"next": {"do": "loop", "count": 3, "then": {"do": "goto", "scene": "b"}}}""",
            "b" to "{}",
        )
        val r = StoryRunner(g)
        r.begin()
        assertEquals("Go(a, 0.0)", r.sceneEnded().toString()) // second play
        assertEquals("Go(a, 0.0)", r.sceneEnded().toString()) // third
        assertEquals("Go(b, 0.0)", r.sceneEnded().toString()) // done
        assertEquals(3, r.visits["a"])
    }

    @Test fun aLoopCountsAgainTheNextTimeRound() {
        val g = story(
            "a" to """{"next": {"do": "loop", "count": 2, "then": {"do": "goto", "scene": "b"}}}""",
            "b" to """{"next": {"do": "goto", "scene": "a"}}""",
        )
        val r = StoryRunner(g)
        r.begin()
        assertEquals("Go(a, 0.0)", r.sceneEnded().toString())
        assertEquals("Go(b, 0.0)", r.sceneEnded().toString())
        r.sceneEnded() // back to a
        assertEquals("Go(a, 0.0)", r.sceneEnded().toString())
    }

    @Test fun aLoopWithNoCountNeverEndsAndGoesBackToTheSceneItNames() {
        val g = story("a" to "{}", "b" to """{"next": {"do": "loop", "scene": "a"}}""", "c" to "{}", entry = "b")
        val r = StoryRunner(g)
        r.begin()
        repeat(50) {
            assertEquals("Go(a, 0.0)", r.sceneEnded().toString())
            r.scene = "b"
        }
    }

    @Test fun aRecordingWithNoGraphIsOneScene() {
        val g = Story.single("""{"events": [{"t": 2, "type": "words", "text": "x"}]}""")
        assertTrue(g.isSingle)
        val r = StoryRunner(g)
        assertEquals("Go(main, 0.0, cut)", r.begin().toString())
        assertTrue(r.sceneEnded() is Stopped)
        assertEquals(2.0, g.scenes.getValue("main").length, 0.0)
    }
}
