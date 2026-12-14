package io.github.rcat3.dronelab.hivesight

import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Variables in the Guide's words: `Hello {{name}}` shows the Vessel's own name.
 * They are filled in here, on the Vessel's phone, from what the phone knows, so
 * nothing about the Vessel's toys or battery goes to the Guide, and a recording
 * reads a little differently to each person who plays it. They are filled in again
 * about four times a second while a phrase shows, so a clock or a count keeps up.
 *
 * A story's own variables can be used the same way (`{{score}}`, `{{path|nowhere}}`, also with capitals in the name: `{{MyChoice}}`, matched exactly) and keep up as they change.
 *
 * `{{variable}}`, `{{variable|fallback}}`, `{{variable:format}}`, `{{toys[0]}}`,
 * `{{toys[1:3]}}`. A variable with nothing to say (no toys connected) shows its
 * fallback, or nothing. Names are lower case. The same grammar is in
 * hivesight_vars.dart, which the Guide's own preview uses.
 */
object Vars {
    /** What the phone knows, as one snapshot, so a phrase reads consistently. */
    class Facts(
        val name: String = "",
        val guide: String = "",
        val toys: List<String> = emptyList(),
        val toyLevel: Int = -1,
        /** Vibe toys and E-stim boxes (0 or 1) the Guide could drive now. */
        val vibeCount: Int = 0,
        val estimCount: Int = 0,
        val battery: Int = -1,
        val charging: Boolean = false,
        val title: String = "",
        val author: String = "",
        /** Seconds into the recording, or null when there is no recording. */
        val elapsed: Double? = null,
        /** Seconds the recording has left, or null when unknown. */
        val remaining: Double? = null,
        val sessionSeconds: Double = 0.0,
        /** A story's variables; one of these wins over a built-in of the same name. */
        val vars: Map<String, Any?> = emptyMap(),
        val now: ZonedDateTime = ZonedDateTime.now(),
        val locale: Locale = Locale.getDefault(),
    )

    @Volatile var name = ""
    @Volatile var guide = ""
    @Volatile var toys: List<String> = emptyList()
    @Volatile var toyLevel = -1
    @Volatile var vibeCount = 0
    @Volatile var estimCount = 0
    @Volatile var title = ""
    @Volatile var author = ""
    /** Where the recording has got to, and how long it is; null in a Guide's session. */
    @Volatile var elapsedOf: (() -> Double)? = null
    @Volatile var lengthSeconds = 0.0
    @Volatile var startedMs = System.currentTimeMillis()
    /** A story's own variables as they are now (a copy the player publishes whenever one may have changed); empty outside a story. */
    @Volatile var storyVars: Map<String, Any?> = emptyMap()
    @Volatile private var context: Context? = null
    private var batteryAt = 0L
    private var batteryPct = -1
    private var batteryCharging = false

    /** A new view: forgets what the last one set, except what the app said of the Vessel (name, toys), which it sends before opening. */
    fun begin(c: Context) {
        context = c.applicationContext
        guide = ""; title = ""; author = ""
        storyVars = emptyMap(); elapsedOf = null; lengthSeconds = 0.0; startedMs = System.currentTimeMillis(); batteryAt = 0
    }

    /** The app's facts about this phone, as JSON: name, toys (names), toy_level. */
    fun setFromApp(j: org.json.JSONObject) {
        name = j.optString("name").take(60)
        val a = j.optJSONArray("toys")
        toys = if (a == null) emptyList() else (0 until a.length()).map { a.optString(it).take(40) }.filter { it.isNotBlank() }.take(16)
        toyLevel = j.optInt("toy_level", -1)
        val types = j.optJSONObject("types")
        vibeCount = types?.optInt("vibe", 0)?.coerceAtLeast(0) ?: 0
        estimCount = types?.optInt("estim", 0)?.coerceIn(0, 1) ?: 0
    }

    private fun batteryNow() {
        val t = System.currentTimeMillis()
        if (t - batteryAt < 5000) return
        batteryAt = t
        val i: Intent? = context?.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        if (i == null) { batteryPct = -1; return }
        val level = i.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = i.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        batteryPct = if (level >= 0 && scale > 0) level * 100 / scale else -1
        val status = i.getIntExtra(BatteryManager.EXTRA_STATUS, -1)
        batteryCharging = status == BatteryManager.BATTERY_STATUS_CHARGING || status == BatteryManager.BATTERY_STATUS_FULL
    }

    fun snapshot(): Facts {
        batteryNow()
        val elapsed = elapsedOf?.invoke()
        return Facts(
            name = name, guide = guide, toys = toys, toyLevel = toyLevel, vibeCount = vibeCount, estimCount = estimCount, battery = batteryPct, charging = batteryCharging,
            title = title, author = author, elapsed = elapsed,
            remaining = if (elapsed != null && lengthSeconds > 0) (lengthSeconds - elapsed).coerceAtLeast(0.0) else null,
            sessionSeconds = (System.currentTimeMillis() - startedMs) / 1000.0,
            vars = storyVars,
        )
    }

    /** What an interactive recording's conditions see of the phone (the same names as `storyFacts` in the Guide's code). */
    fun storyFacts(f: Facts): Map<String, Any?> = mapOf(
        "name" to f.name.trim().ifEmpty { null },
        "toy_count" to f.toys.size,
        "toy_level" to if (f.toyLevel < 0) null else f.toyLevel,
        "vibe_count" to f.vibeCount,
        "estim_count" to f.estimCount,
        "has_vibe" to (f.vibeCount > 0),
        "has_estim" to (f.estimCount > 0),
        "battery" to if (f.battery < 0) null else f.battery,
        "charging" to f.charging,
        "hour" to f.now.hour,
        "minute" to f.now.minute,
        "weekday" to f.now.dayOfWeek.value, // 1 Monday .. 7 Sunday
        "session_s" to f.sessionSeconds.toLong().toInt(),
        "elapsed" to f.elapsed,
        "remaining" to f.remaining,
    )

    /** Whether [raw] has anything to fill in. */
    fun has(raw: String) = raw.contains("{{")

    private val tag = Regex("\\{\\{(.*?)\\}\\}", RegexOption.DOT_MATCHES_ALL)
    private val expr = Regex("^([A-Za-z_]+)\\s*(?:\\[([^\\]]*)\\])?\\s*(?::(.*))?$", RegexOption.DOT_MATCHES_ALL)

    /** A variable's name as written: its lower-case name and whether it was in capitals (null: neither, so not a variable). */
    private fun written(name: String): Pair<String, Boolean>? = when {
        name == name.lowercase() -> name to false
        name == name.uppercase() -> name.lowercase() to true
        else -> null
    }

    /** [raw] with its variables filled in. */
    fun render(raw: String, f: Facts? = null): String {
        if (!has(raw)) return raw
        val facts = f ?: snapshot()
        return tag.replace(raw) { m ->
            val body = m.groupValues[1]
            val bar = body.indexOf('|')
            val head = (if (bar < 0) body else body.substring(0, bar)).trim()
            val fallback = if (bar < 0) "" else body.substring(bar + 1).trim()
            val e = expr.matchEntire(head)
            // a story variable is found by its own name exactly, whatever its case (MyChoice)
            val own = e?.groupValues?.get(1)?.takeIf { facts.vars.containsKey(it) }
            if (own != null) return@replace varText(facts.vars[own])?.takeIf { it.isNotEmpty() } ?: fallback
            val w = e?.let { written(it.groupValues[1]) }
            val out = (if (e == null || w == null) null else value(w.first, e.groups[2]?.value, e.groups[3]?.value, facts))
                ?.takeIf { it.isNotEmpty() } ?: fallback
            if (w != null && w.second) out.uppercase() else out
        }
    }

    /** A story variable as words: a whole number without its ".0", true/false, or the text; nothing if it has no value. */
    fun varText(x: Any?): String? = when (x) {
        null -> null
        is Number -> { val d = x.toDouble(); if (d == Math.rint(d) && Math.abs(d) < 1e15) d.toLong().toString() else x.toString() }
        else -> x.toString()
    }

    private fun value(v: String, index: String?, format: String?, f: Facts): String? = if (f.vars.containsKey(v)) varText(f.vars[v]) else when (v) {
        "name" -> f.name.ifBlank { null }
        "guide" -> f.guide.ifBlank { null }
        "date" -> strftime(format ?: "%-d %B %Y", f.now, f.locale)
        "time" -> strftime(format ?: "%H:%M", f.now, f.locale)
        "now" -> strftime(format ?: "%-d %B %Y, %H:%M", f.now, f.locale)
        "weekday" -> strftime("%A", f.now, f.locale)
        "greeting" -> when (f.now.hour) {
            in 5..11 -> "morning"; in 12..16 -> "afternoon"; in 17..21 -> "evening"; else -> "night"
        }
        "session_time" -> span(f.sessionSeconds, format)
        "elapsed" -> f.elapsed?.let { span(it, format) }
        "remaining" -> f.remaining?.let { span(it, format) }
        "toys" -> pick(f.toys, index)
        "toy_count" -> f.toys.size.toString()
        "vibe_count" -> f.vibeCount.toString()
        "estim_count" -> f.estimCount.toString()
        "toy_level" -> if (f.toys.isEmpty() || f.toyLevel < 0) null else f.toyLevel.toString()
        "battery" -> if (f.battery < 0) null else f.battery.toString()
        "charging" -> if (f.charging) "charging" else null
        "recording_title" -> f.title.ifBlank { null }
        "author" -> f.author.ifBlank { null }
        else -> null
    }

    /** `toys` is all of them; `toys[1]` one (negative counts from the end); `toys[1:3]` a slice, either end optional. */
    fun pick(list: List<String>, index: String?): String? {
        if (list.isEmpty()) return null
        if (index == null) return list.joinToString(", ")
        val s = index.trim()
        val colon = s.indexOf(':')
        if (colon < 0) {
            val i = s.toIntOrNull() ?: return null
            return list.getOrNull(if (i < 0) list.size + i else i)
        }
        fun bound(t: String, d: Int): Int? {
            val x = t.trim()
            if (x.isEmpty()) return d
            val n = x.toIntOrNull() ?: return null
            return (if (n < 0) list.size + n else n).coerceIn(0, list.size)
        }
        val a = bound(s.substring(0, colon), 0) ?: return null
        val b = bound(s.substring(colon + 1), list.size) ?: return null
        return if (a >= b) null else list.subList(a, b).joinToString(", ")
    }

    /** A length of time: `m:ss` (or `h:mm:ss`), or with format `m` whole minutes, `s` whole seconds. */
    fun span(seconds: Double, format: String?): String {
        val t = seconds.coerceAtLeast(0.0).toLong()
        return when (format?.trim()) {
            "m" -> (t / 60).toString()
            "s" -> t.toString()
            else -> if (t >= 3600) "%d:%02d:%02d".format(t / 3600, t / 60 % 60, t % 60) else "%d:%02d".format(t / 60, t % 60)
        }
    }

    /**
     * The usual date and time tokens: %a %A %b %B %h %d %e %H %I %k %l %M %S %p %P %y %Y %C %m %j %u %w
     * %Z %z %s %F %T %R %D %n %t %%. A flag after the % changes the padding: `-` none, `_` spaces, `0` zeros,
     * `^` capitals (`%-d`, `%^a`). Anything else is left as typed.
     */
    fun strftime(fmt: String, t: ZonedDateTime, loc: Locale = Locale.getDefault()): String {
        val out = StringBuilder()
        var i = 0
        fun text(p: String) = t.format(DateTimeFormatter.ofPattern(p, loc))
        while (i < fmt.length) {
            val c = fmt[i]
            if (c != '%' || i + 1 >= fmt.length) { out.append(c); i++; continue }
            var j = i + 1
            var flag = ' '
            if (fmt[j] in "-_0^") { flag = fmt[j]; j++ }
            if (j >= fmt.length) { out.append(fmt, i, fmt.length); break }
            val k = fmt[j]
            fun num(v: Int, width: Int, pad: Char): String = when (flag) {
                '-' -> v.toString()
                '_' -> v.toString().padStart(width, ' ')
                '0' -> v.toString().padStart(width, '0')
                else -> v.toString().padStart(width, pad)
            }
            val h12 = (t.hour + 11) % 12 + 1
            var s: String? = when (k) {
                'a' -> text("EEE"); 'A' -> text("EEEE"); 'b', 'h' -> text("MMM"); 'B' -> text("MMMM")
                'd' -> num(t.dayOfMonth, 2, '0'); 'e' -> num(t.dayOfMonth, 2, ' ')
                'H' -> num(t.hour, 2, '0'); 'k' -> num(t.hour, 2, ' ')
                'I' -> num(h12, 2, '0'); 'l' -> num(h12, 2, ' ')
                'M' -> num(t.minute, 2, '0'); 'S' -> num(t.second, 2, '0')
                'p' -> text("a").uppercase(loc); 'P' -> text("a").lowercase(loc)
                'y' -> num(t.year % 100, 2, '0'); 'Y' -> t.year.toString(); 'C' -> num(t.year / 100, 2, '0')
                'm' -> num(t.monthValue, 2, '0'); 'j' -> num(t.dayOfYear, 3, '0')
                'u' -> t.dayOfWeek.value.toString(); 'w' -> (t.dayOfWeek.value % 7).toString()
                'Z' -> t.zone.getDisplayName(java.time.format.TextStyle.SHORT, loc)
                'z' -> text("xx"); 's' -> t.toEpochSecond().toString()
                'F' -> strftime("%Y-%m-%d", t, loc); 'T' -> strftime("%H:%M:%S", t, loc)
                'R' -> strftime("%H:%M", t, loc); 'D' -> strftime("%m/%d/%y", t, loc)
                'n' -> "\n"; 't' -> "\t"; '%' -> "%"
                else -> null
            }
            if (s == null) { out.append(fmt, i, j + 1) } else {
                if (flag == '^') s = s.uppercase(loc)
                out.append(s)
            }
            i = j + 1
        }
        return out.toString()
    }
}
