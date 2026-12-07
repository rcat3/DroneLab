package io.github.rcat3.dronelab.hivesight

import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Test

/**
 * Runs app/test/story_cases.json, the cases the Guide's Dart logic and the authoring tools' story.py run too: the
 * three must agree. (STORY_CASES overrides the path, for a build that isn't run from app/android/app.)
 */
class StoryCasesTest {
    private val cases = JSONObject(File(System.getenv("STORY_CASES") ?: "../../test/story_cases.json").readText())

    private fun g(x: Double) = if (x == Math.rint(x)) x.toLong().toString() else x.toString()

    private fun say(s: Step?): String = when (s) {
        null -> "none"
        is Go -> "go ${s.scene} ${g(s.at)}${if (s.cut) " cut" else ""}" +
            (s.transition?.let { " tr=${it.effect}:${g(it.s)}" + (if (it.sound > 0) " snd:${g(it.sound)}" else "") + (if (it.toys > 0) " toys:${g(it.toys)}" else "") } ?: "")
        is Ended -> "end ${s.name}"
        Stay -> "stay"
        Stopped -> "stop"
        is Asking -> s.toString()
    }

    private fun graphOf(c: JSONObject): Story {
        val files = HashMap<String, String>()
        val scenes = JSONObject()
        val sc = c.getJSONObject("scenes")
        for (id in sc.keys()) {
            val m = sc.getJSONObject(id)
            val events = m.optJSONArray("events") ?: JSONArray("""[{"t": 10, "type": "words", "text": "x"}]""")
            files["$id.json"] = JSONObject().put("events", events).toString()
            val o = JSONObject().put("timeline", "$id.json")
            m.optJSONObject("next")?.let { o.put("next", it) }
            scenes.put(id, o)
        }
        val graph = JSONObject().put("format", 1).put("entry", c.getString("entry"))
            .put("vars", c.optJSONObject("vars") ?: JSONObject()).put("scenes", scenes)
        return Story.parse(graph.toString()) { files.getValue(it) }
    }

    private fun plain(o: JSONObject): Map<String, Any?> = o.keys().asSequence().associateWith { o.opt(it).takeIf { v -> v != JSONObject.NULL } }

    @Test fun conditions() {
        val cs = cases.getJSONArray("conditions")
        for (i in 0 until cs.length()) {
            val c = cs.getJSONObject(i)
            assertEquals(c.getString("cond"), c.getBoolean("holds"), Cond.parse(c.getString("cond")).holds(plain(c.getJSONObject("values"))))
        }
        val bad = cases.getJSONArray("bad_conditions")
        for (i in 0 until bad.length()) {
            try {
                Cond.parse(bad.getString(i))
                fail("accepted: ${bad.getString(i)}")
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    @Test fun icons() {
        val a = cases.getJSONArray("icons")
        assertEquals((0 until a.length()).map { a.getString(it) }, STORY_ICONS)
    }

    @Test fun validAsksAreOfferedAsWritten() {
        // the phone has no validator (the Guide and the authoring tools refuse the bad ones), so it is only held to
        // putting each valid choice to the viewer with one entry per option
        val checks = cases.getJSONArray("ask_checks")
        for (k in 0 until checks.length()) {
            val c = checks.getJSONObject(k)
            if (!c.getBoolean("valid")) continue
            val options = JSONArray()
            val given = c.getJSONArray("options")
            for (n in 0 until given.length()) {
                val o = JSONObject(given.getJSONObject(n).toString()).put("when", "true").put("do", JSONObject().put("do", "end"))
                options.put(o)
            }
            val cue = JSONObject().put("t", 1).put("type", "choice").put("ask", c.getJSONObject("ask"))
                .put("options", options).put("default", JSONObject().put("do", "end"))
            val story = JSONObject().put("entry", "a").put("scenes", JSONObject().put("a", JSONObject()))
            val r = StoryRunner(graphOf(story), emptyMap())
            r.begin()
            val got = r.cue(cue)
            assertEquals(c.getString("name"), true, got is Asking)
            assertEquals(c.getString("name"), options.length(), (got as Asking).options.size)
        }
    }

    @Test fun runs() {
        val runs = cases.getJSONArray("runs")
        for (k in 0 until runs.length()) {
            val c = runs.getJSONObject(k)
            val name = c.getString("name")
            val r = StoryRunner(graphOf(c), plain(c.optJSONObject("facts") ?: JSONObject()))
            val ops = c.getJSONArray("ops")
            var asked: Asking? = null
            for (n in 0 until ops.length()) {
                val op = ops.getJSONObject(n)
                repeat(op.optInt("repeat", 1)) {
                    val cue = op.optJSONObject("cue")
                    val got: Step? = when (op.getString("op")) {
                        "setVar" -> { r.setVar(cue!!); return@repeat }
                        "begin" -> r.begin()
                        "sceneEnded" -> r.sceneEnded()
                        "cue" -> r.cue(cue!!).also { if (it is Asking) asked = it }
                        "answer" -> r.answer(asked!!, op.getInt("option"))
                        "timeout" -> r.timeout(asked!!, atEnd = op.optBoolean("atEnd"))
                        "peekEnd" -> r.peekEnd()
                        else -> r.peekCue(cue!!)
                    }
                    assertEquals("$name: op $n (${op.getString("op")})", op.getString("expect"), say(got))
                }
            }
            val after = c.optJSONObject("after") ?: continue
            after.optJSONObject("vars")?.let { v ->
                for (key in v.keys()) {
                    val want = v.get(key)
                    val have = r.vars[key]
                    val same = if (want is Number && have is Number) want.toDouble() == have.toDouble() else want == have
                    assertEquals("$name: var $key", true, same)
                }
            }
            after.optJSONObject("visits")?.let { v ->
                assertEquals("$name: visits", v.keys().asSequence().associateWith { v.getInt(it) }, r.visits.toMap())
            }
        }
    }
}
