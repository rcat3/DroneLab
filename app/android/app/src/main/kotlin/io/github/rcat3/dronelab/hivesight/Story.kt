package io.github.rcat3.dronelab.hivesight

import org.json.JSONObject
import java.util.regex.Pattern

/**
 * An interactive recording: a graph of scenes, each an ordinary timeline ([Player] plays them), with
 * graph.json saying which one starts and how each is left. This is a port of app/lib/comm/hivesight_story.dart
 * and hivesight_condition.dart (the Guide's preview and checks); StoryTest.kt runs the same cases as
 * test/hivesight_story_test.dart. The format is in docs/development/hivesight-interactive.md.
 *
 * What the runner decides is a [Step]; the Player does it: [Go] swaps the scene (carrying on, or `cut`), [Ended]
 * and [Stopped] finish the recording.
 */

// ---------------------------------------------------------------------------------------------- conditions

/** `toy_count >= 2 and battery > 20`: a small fixed grammar with no scripting. Throws [IllegalArgumentException] if [parse] can't read it. */
sealed class Cond {
    abstract fun eval(v: Map<String, Any?>): Any?
    abstract val names: Set<String>
    fun holds(v: Map<String, Any?>) = truthy(eval(v))

    private class Lit(val value: Any?) : Cond() {
        override fun eval(v: Map<String, Any?>) = value
        override val names get() = emptySet<String>()
    }

    private class Name(val name: String) : Cond() {
        override fun eval(v: Map<String, Any?>) = v[name]
        override val names get() = setOf(name)
    }

    private class Not(val a: Cond) : Cond() {
        override fun eval(v: Map<String, Any?>) = !truthy(a.eval(v))
        override val names get() = a.names
    }

    private class Logic(val isAnd: Boolean, val a: Cond, val b: Cond) : Cond() {
        override fun eval(v: Map<String, Any?>): Any? {
            val l = truthy(a.eval(v))
            return if (isAnd) l && truthy(b.eval(v)) else l || truthy(b.eval(v))
        }
        override val names get() = a.names + b.names
    }

    private class Cmp(val op: String, val a: Cond, val b: Cond) : Cond() {
        override val names get() = a.names + b.names
        override fun eval(v: Map<String, Any?>): Any? {
            val l = a.eval(v)
            val r = b.eval(v)
            when (op) {
                "==" -> return same(l, r)
                "!=" -> return !same(l, r)
                "contains" -> return if (l == null || r == null) false else text(l).lowercase().contains(text(r).lowercase())
            }
            if (l == null || r == null) return false
            val n = num(l)
            val m = num(r)
            val c = if (n != null && m != null) n.compareTo(m) else text(l).lowercase().compareTo(text(r).lowercase())
            return when (op) { "<" -> c < 0; "<=" -> c <= 0; ">" -> c > 0; else -> c >= 0 }
        }
    }

    companion object {
        fun parse(text: String): Cond = Parser(text).parseAll()

        fun truthy(v: Any?): Boolean = when (v) {
            null -> false
            is Boolean -> v
            is Number -> v.toDouble() != 0.0
            is String -> v.isNotEmpty()
            else -> true
        }

        /** A value as text, the way the Guide's preview writes it (a whole number has no decimals). */
        fun text(v: Any?): String = when (v) {
            is Double -> if (v == Math.floor(v) && !v.isInfinite() && Math.abs(v) < 1e15) v.toLong().toString() else v.toString()
            is Float -> text(v.toDouble())
            else -> v.toString()
        }

        private fun num(v: Any?): Double? = when (v) {
            is Boolean -> null
            is Number -> v.toDouble()
            is String -> v.toDoubleOrNull()
            else -> null
        }

        private fun same(l: Any?, r: Any?): Boolean {
            if (l == null || r == null) return l == r
            val n = num(l)
            val m = num(r)
            if (n != null && m != null) return n == m
            return text(l).lowercase() == text(r).lowercase()
        }
    }

    private class Parser(val s: String) {
        var i = 0

        fun fail(why: String): Nothing = throw IllegalArgumentException("$why (at character ${i + 1} of '$s')")

        fun ws() { while (i < s.length && s[i].isWhitespace()) i++ }

        private val wordChar = Regex("[A-Za-z0-9_.]")

        fun eat(tok: String): Boolean {
            ws()
            if (!s.startsWith(tok, i)) return false
            val isWord = tok.all { it in 'a'..'z' }
            if (isWord && i + tok.length < s.length && wordChar.matches(s[i + tok.length].toString())) return false
            i += tok.length
            return true
        }

        fun parseAll(): Cond {
            val c = or()
            ws()
            if (i < s.length) fail("Unexpected \"${s[i]}\"")
            return c
        }

        fun or(): Cond {
            var c = and()
            while (eat("or") || eat("||")) c = Logic(false, c, and())
            return c
        }

        fun and(): Cond {
            var c = not()
            while (eat("and") || eat("&&")) c = Logic(true, c, not())
            return c
        }

        fun not(): Cond {
            ws()
            if (eat("not") || (i < s.length && s[i] == '!' && !s.startsWith("!=", i) && eat("!"))) return Not(not())
            return cmp()
        }

        fun cmp(): Cond {
            val a = atom()
            for (op in listOf("==", "!=", "<=", ">=", "<", ">", "contains")) {
                if (eat(op)) return Cmp(op, a, atom())
            }
            return a
        }

        private val number = Pattern.compile("-?\\d+(\\.\\d+)?")
        private val name = Pattern.compile("[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z0-9_\\-]+)*")

        /** What matches [p] right at [i], or null. */
        fun look(p: Pattern): String? {
            val m = p.matcher(s)
            m.region(i, s.length)
            return if (m.lookingAt()) m.group() else null
        }

        fun atom(): Cond {
            ws()
            if (i >= s.length) fail("A condition ends too soon")
            if (eat("(")) {
                val c = or()
                if (!eat(")")) fail("Missing )")
                return c
            }
            val ch = s[i]
            if (ch == '"' || ch == '\'') {
                val end = s.indexOf(ch, i + 1)
                if (end < 0) fail("Text with no closing quote")
                val t = s.substring(i + 1, end)
                i = end + 1
                return Lit(t)
            }
            look(number)?.let { i += it.length; return Lit(it.toDouble()) }
            val n = look(name) ?: fail("Unexpected \"$ch\"")
            i += n.length
            return when (n) {
                "true" -> Lit(true)
                "false" -> Lit(false)
                "null" -> Lit(null)
                else -> Name(n)
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------- the graph

/** A story can't call itself deeper than this. */
const val STORY_MAX_DEPTH = 16

/**
 * How a jump arrives in a scene: the shape of a picture cue's `transition`, with how long the sound ([sound]) and the
 * toys ([toys]) take to change over, in seconds (0: the scene's own cues say). [effect] `scene` leaves the picture to
 * the scene's own cue.
 */
class StoryTransition(val effect: String, val s: Double, val sound: Double = 0.0, val toys: Double = 0.0) {
    /** A picture cue's `transition` object, as [Pictures.take] reads it. */
    fun toJson(): JSONObject = JSONObject().put("effect", effect).put("s", s)

    /** Whether the picture is told how to arrive (rather than left to the scene's own cue). */
    val hasPicture get() = effect != "scene"

    override fun toString(): String {
        val parts = listOfNotNull(
            if (effect != "cut" && effect != "scene") "$effect ${Cond.text(s)} s" else null,
            if (sound > 0) "sound ${Cond.text(sound)} s" else null,
            if (toys > 0) "toys ${Cond.text(toys)} s" else null,
        )
        return if (parts.isEmpty()) "cut" else parts.joinToString(", ")
    }

    companion object {
        val effects = listOf("cut", "fade", "dissolve", "scene")
        const val MAX_SECONDS = 60.0

        fun parse(o: Any?): StoryTransition {
            require(o is JSONObject) { "A transition is an object" }
            val effect = o.optString("effect", "cut")
            require(effect in effects) { "Unknown transition \"$effect\"" }
            val s = o.opt("s") ?: 0
            require(s is Number && s.toDouble() in 0.0..MAX_SECONDS) { "A transition's \"s\" is seconds, 0 to 60" }
            val sound = o.opt("sound_s") ?: 0
            require(sound is Number && sound.toDouble() in 0.0..MAX_SECONDS) { "A transition's \"sound_s\" is seconds, 0 to 60" }
            val toys = o.opt("toys_s") ?: 0
            require(toys is Number && toys.toDouble() in 0.0..MAX_SECONDS) { "A transition's \"toys_s\" is seconds, 0 to 60" }
            return StoryTransition(effect, s.toDouble(), sound.toDouble(), toys.toDouble())
        }
    }
}

/** A way out of a scene: goto, gosub, return, loop, end or stop. */
class StoryAction(
    val kind: String,
    val scene: String? = null,
    /** Seconds (a Double) or a marker's name (a String); null: the start. */
    val at: Any? = null,
    val cut: Boolean = false,
    /** How the picture changes on arrival (goto, gosub, loop); null: the arriving picture cue's own. */
    val transition: StoryTransition? = null,
    val name: String? = null,
    val count: Int? = null,
    val then: StoryAction? = null,
) {
    companion object {
        val kinds = listOf("goto", "gosub", "return", "loop", "end", "stop", "continue")

        fun parse(j: JSONObject): StoryAction {
            val kind = j.optString("do")
            require(kind in kinds) { "Unknown action \"$kind\"" }
            val at = j.opt("at").takeIf { it != null && it != JSONObject.NULL }
            require(at == null || at is Number || at is String) { "\"at\" is seconds or a marker name" }
            val count = if (j.has("count") && !j.isNull("count")) j.opt("count") else null
            require(count == null || (count is Int && count >= 1)) { "\"count\" is a whole number from 1" }
            require((kind != "goto" && kind != "gosub") || j.opt("scene") is String) { "$kind needs a scene" }
            val tr = j.opt("transition").takeIf { it != null && it != JSONObject.NULL }
            require(tr == null || kind == "goto" || kind == "gosub" || kind == "loop") { "$kind has no transition: only a jump to a scene has one" }
            return StoryAction(
                kind,
                scene = j.opt("scene") as? String,
                at = if (at is Number) at.toDouble() else at,
                cut = j.optBoolean("cut", false),
                transition = tr?.let { StoryTransition.parse(it) },
                name = j.opt("name") as? String,
                count = count as? Int,
                then = j.optJSONObject("then")?.let { parse(it) },
            )
        }
    }
}

/** A scene: its timeline (the Player plays it), the places in it and how it's left. */
class Scene(val id: String, val timeline: JSONObject, val next: StoryAction?) {
    val start: JSONObject = timeline.optJSONObject("start") ?: JSONObject()
    val events: List<JSONObject> = timeline.optJSONArray("events").let { a ->
        if (a == null) emptyList() else (0 until a.length()).mapNotNull { a.optJSONObject(it) }
    }

    /** The author made it to loop (`on_end: loop`). */
    val loops = timeline.optString("on_end") == "loop"

    /** Marker name to seconds. */
    val markers: Map<String, Double> = events.filter { it.optString("type") == "marker" && it.opt("name") is String }
        .associate { it.getString("name") to it.optDouble("t", 0.0) }

    /**
     * The picture a jump to [at] shows on arrival: the last `picture` cue at or before [at], its source as the player
     * takes it (a video that doesn't loop starts as far in as the jump is past its cue). Null: no picture cue by then.
     */
    fun arrivalPicture(at: Double): JSONObject? {
        val p = events.lastOrNull { it.optString("type") == "picture" && it.optDouble("t", 0.0) <= at } ?: return null
        val src = p.optJSONObject("source") ?: return null
        val out = JSONObject(src.toString())
        if (out.optString("kind") == "file" && !out.optBoolean("loop"))
            out.put("from_s", out.optDouble("from_s", 0.0) + (at - p.optDouble("t", 0.0)))
        return out
    }

    /** When the last cue (or the last ramp) ends. */
    val length: Double = events.maxOfOrNull { it.optDouble("t", 0.0) + (if (it.optString("type") == "ramp") it.optDouble("s", 0.0) else 0.0) } ?: 0.0
}

class Story(val entry: String, val vars: Map<String, Any?>, val scenes: Map<String, Scene>) {
    /** One scene, played as it is: a recording that isn't a story. */
    val isSingle get() = scenes.size == 1 && scenes.containsKey(SINGLE)

    companion object {
        const val SINGLE = "main"

        fun single(timelineText: String) = Story(SINGLE, emptyMap(), mapOf(SINGLE to Scene(SINGLE, JSONObject(timelineText), null)))

        /** Reads graph.json's [graph]; [read] gives the text of a scene's timeline file. Throws if it isn't a story. */
        fun parse(graph: String, read: (String) -> String): Story {
            val m = JSONObject(graph)
            val s = m.getJSONObject("scenes")
            val scenes = LinkedHashMap<String, Scene>()
            for (id in s.keys()) {
                val o = s.getJSONObject(id)
                scenes[id] = Scene(id, JSONObject(read(o.getString("timeline"))), o.optJSONObject("next")?.let { StoryAction.parse(it) })
            }
            val entry = m.getString("entry")
            require(scenes.containsKey(entry)) { "The entry scene \"$entry\" doesn't exist" }
            val v = m.optJSONObject("vars")
            val vars = HashMap<String, Any?>()
            if (v != null) for (k in v.keys()) vars[k] = v.opt(k).takeIf { it != JSONObject.NULL }
            return Story(entry, vars, scenes)
        }
    }
}

// ---------------------------------------------------------------------------------------------- the runner

/** Where the player goes next. */
sealed class Step

/** Play [scene] from [at] seconds. [cut]: stop what's playing and set it up as if from the start; otherwise carry on. */
class Go(val scene: String, val at: Double, val cut: Boolean, val transition: StoryTransition? = null) : Step() {
    override fun toString() = "Go($scene, $at${if (cut) ", cut" else ""}${if (transition == null) "" else ", $transition"})"
}

/** The story is over, at an End called [name]. */
class Ended(val name: String) : Step() {
    override fun toString() = "Ended($name)"
}

/** Nothing more to do: wait where it is. */
/** A `choice` or `jump` said to keep playing: the scene goes on as it was, with nothing swapped. */
object Stay : Step() {
    override fun toString() = "Stay"
}

object Stopped : Step() {
    override fun toString() = "Stopped"
}

/** The icons an asked choice's options can show (the order is how the phone's drawing code numbers them). */
val STORY_ICONS = listOf("yes", "no", "left", "right", "up", "down", "door", "heart", "star", "stop", "play", "question")

/** How an asked choice's options are arranged in front of the viewer. */
val ASK_LAYOUTS = listOf("row", "stack", "grid")
const val ASK_WINDOW_DEFAULT = 8.0
const val ASK_DWELL_DEFAULT = 2.0

private fun fmt(x: Double) = if (x == Math.rint(x)) x.toLong().toString() else x.toString()

/** An option of an asked choice that is on offer: [index] is its place in the cue's `options`. [yaw], [pitch]: degrees off the layout's place (null: none). */
class AskedOption(
    val index: Int, val label: String, val icon: String?, val yaw: Double?, val pitch: Double?,
    /** Picking it leaves the choice up, to be picked again (the volume, in the controls the viewer brings up). */
    val stays: Boolean = false,
) {
    override fun toString() = "$index:${label.ifEmpty { "-" }}${if (icon == null) "" else ":$icon"}"
}

/**
 * A choice put to the viewer: [options] are on offer from the cue's time [t] until [closes] (scene seconds: the window's
 * end, or the scene's if that comes first). The player shows them, and calls [StoryRunner.answer] with the one picked,
 * or [StoryRunner.timeout] when nothing is by [closes] or the scene ends.
 */
class Asking(
    val t: Double, val closes: Double, val dwell: Double, val layout: String, val options: List<AskedOption>, val cue: JSONObject,
    /** The whole group moved [yaw] degrees right and [pitch] up from where the layout puts it, and drawn [size] times as big. */
    val yaw: Double = 0.0, val pitch: Double = 0.0, val size: Double = 1.0,
    /** Picked with a controller only: looking at an option does nothing (the controls the viewer brings up themselves). */
    val manual: Boolean = false,
) : Step() {
    val window get() = closes - t

    /** What is asked, shown above the options (empty: only the options are shown). */
    val question: String get() = cue.optJSONObject("ask")?.optString("question").orEmpty().trim()
    override fun toString() = "ask ${fmt(closes)} dwell=${fmt(dwell)} $layout ${options.joinToString(" ")}"
}

/**
 * Follows a story: which scene is playing, the calls waiting to return, the story's variables, how many
 * times each scene has been entered and each loop gone round. The player tells it what happened (a scene
 * ended, a cue was reached) and plays what it says.
 */
class StoryRunner(val story: Story, @Volatile var facts: Map<String, Any?> = emptyMap()) {
    private class Frame(val scene: String, val at: Double, val then: StoryAction?)

    val vars: MutableMap<String, Any?> = HashMap(story.vars)
    /** Told a copy of the variables whenever one is set, so words that show them can keep up (from another thread, so a copy). */
    @Volatile var onVars: ((Map<String, Any?>) -> Unit)? = null
    val visits = HashMap<String, Int>()
    private val loopPasses = HashMap<String, Int>()
    private val stack = ArrayList<Frame>()

    /** The scene playing. */
    @Volatile var scene: String = story.entry

    val depth get() = stack.size
    val current get() = story.scenes.getValue(scene)

    /** What conditions see. */
    fun values(): Map<String, Any?> {
        val m = HashMap<String, Any?>(vars)
        m.putAll(facts)
        for (id in story.scenes.keys) m["visits.$id"] = visits[id] ?: 0
        return m
    }

    /** Starts the story: the entry scene, from the start. */
    fun begin(): Go = enter(story.entry, 0.0, true, null)

    private fun enter(id: String, at: Double, cut: Boolean, transition: StoryTransition?): Go {
        scene = id
        visits[id] = (visits[id] ?: 0) + 1
        return Go(id, at, cut, transition)
    }

    /** The scene played to its end. */
    fun sceneEnded(): Step {
        val a = current.next ?: return if (stack.isNotEmpty()) act(StoryAction("return"), 0.0) else Stopped
        return over(act(a, current.length))
    }

    /** Where nothing is left playing, "keep playing" has nothing to keep: the story waits. */
    private fun over(s: Step): Step = if (s is Stay) Stopped else s

    /** A `set_var` cue. */
    fun setVar(cue: JSONObject) {
        val n = cue.getString("name")
        val add = cue.opt("add")
        if (add is Number) {
            val cur = vars[n]
            vars[n] = (if (cur is Number) cur.toDouble() else 0.0) + add.toDouble()
        } else {
            vars[n] = cue.opt("value").takeIf { it != JSONObject.NULL }
        }
        onVars?.invoke(HashMap(vars))
    }

    /** A `jump` or `choice` cue. */
    fun cue(cue: JSONObject): Step {
        val t = cue.optDouble("t", 0.0)
        if (cue.optString("type") == "jump") return act(StoryAction.parse(cue.getJSONObject("do")), t)
        val v = values()
        val options = cue.optJSONArray("options")
        val ask = cue.optJSONObject("ask")
        if (ask != null) {
            val shown = ArrayList<AskedOption>()
            if (options != null) {
                for (k in 0 until options.length()) {
                    val o = options.getJSONObject(k)
                    if (Cond.parse(o.optString("when")).holds(v)) {
                        shown.add(AskedOption(k, o.optString("label"), o.optString("icon").ifEmpty { null },
                            if (o.has("yaw")) o.getDouble("yaw") else null, if (o.has("pitch")) o.getDouble("pitch") else null))
                    }
                }
            }
            if (shown.isNotEmpty()) {
                val window = if (ask.has("window")) ask.getDouble("window") else ASK_WINDOW_DEFAULT
                val end = current.length
                val closes = if (t + window < end) t + window else maxOf(end, t)
                return Asking(t, closes, if (ask.has("dwell")) ask.getDouble("dwell") else ASK_DWELL_DEFAULT,
                    ask.optString("layout").ifEmpty { ASK_LAYOUTS.first() }, shown, cue,
                    ask.optDouble("yaw", 0.0), ask.optDouble("pitch", 0.0), ask.optDouble("size", 1.0))
            }
            return act(StoryAction.parse(cue.getJSONObject("default")), t)
        }
        if (options != null) {
            for (k in 0 until options.length()) {
                val o = options.getJSONObject(k)
                if (Cond.parse(o.optString("when")).holds(v)) return take(o, t)
            }
        }
        return act(StoryAction.parse(cue.getJSONObject("default")), t)
    }

    /** Takes the option [o]: its `set` (a variable, as a `set_var` cue has it) is done, then its action. */
    private fun take(o: JSONObject, t: Double): Step {
        o.optJSONObject("set")?.let { setVar(it) }
        return act(StoryAction.parse(o.getJSONObject("do")), t)
    }

    /** The viewer picked [option] (its `index` in the cue's options) of the [asking] choice; [t] is how far into the scene playing it is. */
    fun answer(asking: Asking, option: Int, t: Double = asking.t): Step {
        require(asking.options.any { it.index == option }) { "Option $option was not on offer" }
        val o = asking.cue.getJSONArray("options").getJSONObject(option)
        return take(o, t)
    }

    /**
     * Nothing was picked by [Asking.closes], or the scene ended first ([atEnd]): the default is taken. If the default is to
     * keep playing and the scene has ended, its exit is taken after all.
     */
    fun timeout(asking: Asking, t: Double? = null, atEnd: Boolean = false): Step {
        val at = t ?: if (atEnd) current.length else asking.t
        val step = act(StoryAction.parse(asking.cue.getJSONObject("default")), at)
        return if (atEnd && step === Stay) sceneEnded() else step
    }

    /** Does [a]; [t] is how far into the scene playing it is (where a call comes back to). */
    fun act(a: StoryAction, t: Double): Step {
        when (a.kind) {
            "stop" -> return Stopped
            "continue" -> return Stay
            "end" -> { stack.clear(); return Ended(a.name ?: "end") }
            "goto" -> return enter(a.scene!!, at(a), a.cut, a.transition)
            "gosub" -> {
                if (stack.size >= STORY_MAX_DEPTH) return Stopped
                stack.add(Frame(scene, t, a.then))
                return enter(a.scene!!, at(a), a.cut, a.transition)
            }
            "return" -> {
                if (stack.isEmpty()) return Stopped
                val f = stack.removeAt(stack.size - 1)
                scene = f.scene
                return if (f.then != null) over(act(f.then, f.at)) else Go(f.scene, f.at, false)
            }
            "loop" -> {
                val key = scene
                val passes = (loopPasses[key] ?: 0) + 1
                if (a.count == null || passes < a.count) {
                    loopPasses[key] = passes
                    return enter(a.scene ?: scene, at(a), a.cut, a.transition)
                }
                loopPasses.remove(key)
                return if (a.then == null) Stopped else over(act(a.then, t))
            }
        }
        return Stopped
    }

    /**
     * Where the scene played to its end would go, worked out without doing anything (no visit counted, no call pushed,
     * no loop gone round): null when it wouldn't change scene. The player uses it to get the next scene's first picture
     * ready; if the story then goes elsewhere the guess is dropped.
     */
    fun peekEnd(): Go? {
        val a = current.next ?: return if (stack.isNotEmpty()) peek(StoryAction("return"), 0.0) else null
        return peek(a, current.length)
    }

    /** Where a `jump` or `choice` cue would go now, without doing it (see [peekEnd]). */
    fun peekCue(cue: JSONObject): Go? {
        val t = cue.optDouble("t", 0.0)
        if (cue.optString("type") == "jump") return peek(StoryAction.parse(cue.getJSONObject("do")), t)
        val v = values()
        // An asked choice can't know what the viewer will pick: the guess is what silence does
        val options = if (cue.has("ask")) null else cue.optJSONArray("options")
        if (options != null) {
            for (k in 0 until options.length()) {
                val o = options.getJSONObject(k)
                if (Cond.parse(o.optString("when")).holds(v)) return peek(StoryAction.parse(o.getJSONObject("do")), t)
            }
        }
        return peek(StoryAction.parse(cue.getJSONObject("default")), t)
    }

    private fun peek(a: StoryAction, t: Double): Go? = when (a.kind) {
        "goto" -> Go(a.scene!!, at(a), a.cut, a.transition)
        "gosub" -> if (stack.size >= STORY_MAX_DEPTH) null else Go(a.scene!!, at(a), a.cut, a.transition)
        "return" -> stack.lastOrNull()?.let { f -> if (f.then != null) peek(f.then, f.at) else Go(f.scene, f.at, false) }
        "loop" -> {
            val passes = (loopPasses[scene] ?: 0) + 1
            if (a.count == null || passes < a.count) Go(a.scene ?: scene, at(a), a.cut, a.transition) else a.then?.let { peek(it, t) }
        }
        else -> null
    }

    private fun at(a: StoryAction): Double {
        val s = story.scenes.getValue(a.scene ?: scene)
        return when (val at = a.at) {
            is Number -> at.toDouble()
            is String -> s.markers[at] ?: 0.0
            else -> 0.0
        }
    }
}
