package io.github.rcat3.dronelab.hivesight

import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.Locale

class VarsTest {
    // Monday 2026-11-30 15:04:09
    private val now = java.time.ZonedDateTime.of(2026, 11, 30, 15, 4, 9, 0, java.time.ZoneId.of("UTC"))

    private fun facts(toys: List<String> = listOf("Lush", "Hush", "Nora")) = Vars.Facts(
        name = "Alex", guide = "Sam", toys = toys, toyLevel = 40, battery = 18,
        elapsed = 125.0, remaining = 3475.0, sessionSeconds = 61.0, now = now, locale = Locale.ENGLISH,
    )

    private fun fill(t: String, f: Vars.Facts = facts()) = Vars.render(t, f)

    @Test fun namesAndFallbacks() {
        assertEquals("Hello Alex.", fill("Hello {{name}}."))
        assertEquals("Hello Alex", fill("Hello {{ name }}"))
        assertEquals("Hi friend", fill("Hi {{name|friend}}", Vars.Facts(now = now)))
        assertEquals("|x", fill("{{nonsense}}|{{nonsense|x}}"))
        assertEquals("plain", fill("plain"))
    }

    @Test fun capitals() {
        assertEquals("Hello ALEX.", fill("Hello {{NAME}}."))
        assertEquals("Hello ALEX", fill("Hello {{ NAME }}"))
        assertEquals("Hi FRIEND", fill("Hi {{NAME|friend}}", Vars.Facts(now = now)))
        assertEquals("MONDAY 30 NOVEMBER", fill("{{DATE:%A %-d %B}}"))
        assertEquals("LUSH and Hush", fill("{{TOYS[0]}} and {{toys[1]}}"))
        assertEquals("2 AFTERNOON", fill("{{ELAPSED:m}} {{GREETING}}"))
        assertEquals("[][x]", fill("[{{Name}}][{{nAME|x}}]"))
    }

    @Test fun dateAndTime() {
        assertEquals("30 November 2026", fill("{{date}}"))
        assertEquals("15:04", fill("{{time}}"))
        assertEquals("Monday 30 November", fill("{{date:%A %-d %B}}"))
        assertEquals("3:04 PM", fill("{{time:%-I:%M %p}}"))
        assertEquals("2026-11-30 15:04:09", fill("{{now:%F %T}}"))
        assertEquals("MON 30 26 334 1", fill("{{date:%^a %e %y %j %u}}"))
        assertEquals("Good afternoon", fill("Good {{greeting}}"))
        assertEquals("100%", fill("{{date:100%%}}"))
    }

    @Test fun toys() {
        assertEquals("Lush, Hush, Nora", fill("{{toys}}"))
        assertEquals("Lush, Hush, Nora", fill("{{toys[0:]}}"))
        assertEquals("Lush", fill("{{toys[0]}}"))
        assertEquals("Hush and Nora", fill("{{toys[1]}} and {{toys[2]}}"))
        assertEquals("Nora", fill("{{toys[-1]}}"))
        assertEquals("Hush, Nora", fill("{{toys[1:3]}}"))
        assertEquals("Lush, Hush", fill("{{toys[:2]}}"))
        assertEquals("no toy", fill("{{toys[5]|no toy}}"))
        assertEquals("none", fill("{{toys[2:1]|none}}"))
        assertEquals("3", fill("{{toy_count}}"))
        assertEquals("40%", fill("{{toy_level}}%"))
        assertEquals("nothing connected", fill("{{toys|nothing connected}}", facts(emptyList())))
        assertEquals("0 -", fill("{{toy_count}} {{toy_level|-}}", facts(emptyList())))
    }

    @Test fun timesAndBattery() {
        assertEquals("1:01 2:05 57:55", fill("{{session_time}} {{elapsed}} {{remaining}}"))
        assertEquals("57 min 125 s", fill("{{remaining:m}} min {{elapsed:s}} s"))
        assertEquals("18% on battery", fill("{{battery}}% {{charging|on battery}}"))
        assertEquals("-", fill("{{elapsed|-}}", Vars.Facts(now = now)))
    }

    @Test fun factsAreTheSameNamesTheGuideUses() {
        val f = Vars.storyFacts(Vars.Facts(name = " ", toys = listOf("a", "b"), toyLevel = -1, battery = 40, sessionSeconds = 61.9))
        assertEquals(null, f["name"])
        assertEquals(2, f["toy_count"])
        assertEquals(null, f["toy_level"])
        assertEquals(40, f["battery"])
        val t = Vars.storyFacts(Vars.Facts(vibeCount = 2, estimCount = 1))
        assertEquals(2, t["vibe_count"]); assertEquals(1, t["estim_count"])
        assertEquals(true, t["has_vibe"]); assertEquals(true, t["has_estim"])
        assertEquals(false, f["has_estim"])
        assertEquals("2/1", fill("{{vibe_count}}/{{estim_count}}", Vars.Facts(vibeCount = 2, estimCount = 1)))
        assertEquals(61, f["session_s"])
    }
}
