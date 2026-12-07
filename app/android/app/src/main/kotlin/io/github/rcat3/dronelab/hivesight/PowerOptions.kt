package io.github.rcat3.dronelab.hivesight

import android.content.Context

/**
 * The Vessel view's power saving experiments (Setup > Developer options). The app saves them; they are read when
 * the view opens, and the defaults are how the view has always worked.
 */
class PowerOptions(
    /** The screen's refresh rate: "highest", "60" or "30" (the nearest mode the screen has). */
    val refresh: String = "highest",
    /** Draws about 10 times a second while nothing on the screen moves. */
    val slowWhenStill: Boolean = false,
    /** Android's sustained performance mode (a clock the phone can hold for ever). */
    val sustained: Boolean = true,
    /** How often the head sensor reports: "fastest", "100" or "50" Hz. */
    val head: String = "fastest",
    /** The live stream's video decoder: "realtime" (as fast as it will go) or "relaxed". */
    val decoder: String = "realtime",
    /** The Wi-Fi lock held while the view is in front: "low-latency", "high-perf" or "none". */
    val wifi: String = "low-latency",
) {
    companion object {
        /** What the view in front is using; [read] sets it as the view opens. */
        @Volatile var now = PowerOptions()

        fun read(c: Context): PowerOptions {
            val p = c.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            fun s(k: String, d: String) = p.getString("flutter.$k", null) ?: d
            val o = PowerOptions(
                refresh = s("powerHsRefresh", "highest"),
                slowWhenStill = p.getBoolean("flutter.powerHsStill", false),
                sustained = p.getBoolean("flutter.powerHsSustained", true),
                head = s("powerHsHead", "fastest"),
                decoder = s("powerHsDecoder", "realtime"),
                wifi = s("powerHsWifi", "low-latency"),
            )
            now = o
            return o
        }
    }

    /** The head sensor's period in microseconds (0: as fast as it goes). */
    val headPeriodUs get() = when (head) { "100" -> 10_000; "50" -> 20_000; else -> 0 }
}
