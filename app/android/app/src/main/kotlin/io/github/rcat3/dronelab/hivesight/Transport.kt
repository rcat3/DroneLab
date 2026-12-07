package io.github.rcat3.dronelab.hivesight

import android.app.Activity
import android.app.Dialog
import android.content.res.ColorStateList
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.RippleDrawable
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView

/**
 * The controls over a recording, brought up with a long press on the phone's screen (they are on the phone, not
 * in the headset's picture): play or pause (the round one), back 5 s, back to the start, forward 5 s, to the end, a
 * draggable bar, Exit and Loop. Before the recording starts, with its countdown showing, they are "+15 s" and Start now
 * instead of the transport, with Exit and Loop as ever. The activity does what they ask ([Host]).
 */
class Transport(private val a: Activity, private val h: Host) {
    interface Host {
        /** The countdown before the recording is showing (the recording hasn't started). */
        val counting: Boolean
        val paused: Boolean
        /** Where the recording is, and how long it is, in seconds. */
        val position: Double
        val duration: Double
        /** The author made it loop: the Loop switch can't change that. */
        val authorLoops: Boolean
        fun togglePause()
        fun seekTo(seconds: Double)
        /** Begins the whole recording again, from its entry point (a story goes back to its first scene). */
        fun restart()
        fun addCountdown()
        fun startNow()
        fun loopOn(): Boolean
        fun setLoop(on: Boolean)
        fun exit()
        fun displaySettings()
        fun closed()
    }

    private val ui = Handler(Looper.getMainLooper())
    private var dialog: Dialog? = null

    private fun dp(v: Int) = (v * a.resources.displayMetrics.density).toInt()

    /** A shape to press: [oval] for the round button, otherwise a rounded rectangle, with a ripple. */
    private fun pressable(fill: Int, oval: Boolean): android.graphics.drawable.Drawable {
        val shape = GradientDrawable().apply {
            setColor(fill)
            if (oval) this.shape = GradientDrawable.OVAL else cornerRadius = dp(12).toFloat()
        }
        return RippleDrawable(ColorStateList.valueOf(Color.argb(70, 255, 255, 255)), shape, null)
    }

    private fun icon(res: Int, sizeDp: Int) = ImageView(a).apply {
        setImageResource(res)
        scaleType = ImageView.ScaleType.FIT_CENTER
        layoutParams = LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp))
    }

    private fun label(text: String, sizeSp: Float = 16f) = TextView(a).apply {
        this.text = text; textSize = sizeSp; setTextColor(Color.WHITE); gravity = Gravity.CENTER
        includeFontPadding = false
    }

    /**
     * A button whose [content] (a symbol, a few characters or both) is centred in it. Rounded; [weight] shares the row,
     * or a fixed [sizeDp] square if given (the round one is also [oval]).
     */
    private fun button(
        vararg content: View, desc: String, weight: Float = 1f, sizeDp: Int = 0, oval: Boolean = false,
        fill: Int = Color.rgb(52, 56, 66), onClick: () -> Unit,
    ): LinearLayout {
        val b = LinearLayout(a)
        b.orientation = LinearLayout.HORIZONTAL
        b.gravity = Gravity.CENTER
        b.background = pressable(fill, oval)
        b.isClickable = true
        b.isFocusable = true
        b.contentDescription = desc
        b.setOnClickListener { onClick() }
        for ((i, v) in content.withIndex()) {
            if (i > 0 && v is TextView) (v.layoutParams as? LinearLayout.LayoutParams)?.leftMargin = dp(2)
            b.addView(v)
        }
        b.layoutParams = if (sizeDp > 0) LinearLayout.LayoutParams(dp(sizeDp), dp(sizeDp)).apply { setMargins(dp(6), dp(3), dp(6), dp(3)); gravity = Gravity.CENTER_VERTICAL }
        else LinearLayout.LayoutParams(0, dp(52), weight).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }
        return b
    }

    private fun clock(s: Double): String { val n = s.toInt().coerceAtLeast(0); return "${n / 60}:${"%02d".format(n % 60)}" }

    fun show() {
        if (dialog?.isShowing == true) return
        val d = Dialog(a)
        d.requestWindowFeature(Window.FEATURE_NO_TITLE)
        val box = LinearLayout(a).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(12), dp(16), dp(12))
            background = GradientDrawable().apply { setColor(Color.argb(235, 18, 18, 24)); cornerRadius = dp(14).toFloat() }
        }
        var ticker = Runnable {}   // set below when there's a bar to keep up to date
        var bar: SeekBar? = null
        var timeLabel: TextView? = null
        var dragging = false

        if (h.counting) {
            box.addView(TextView(a).apply {
                text = "The recording hasn't started yet"; setTextColor(Color.LTGRAY); textSize = 15f; gravity = Gravity.CENTER
                setPadding(0, 0, 0, dp(8))
            })
            box.addView(LinearLayout(a).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER
                addView(button(label("+15 s", 20f), desc = "Add 15 seconds") { h.addCountdown(); d.dismiss() })
                addView(button(icon(android.R.drawable.ic_media_play, 30), desc = "Start now") { h.startNow(); d.dismiss() })
            })
        } else {
            timeLabel = TextView(a).apply { setTextColor(Color.WHITE); textSize = 14f; gravity = Gravity.CENTER }
            bar = SeekBar(a).apply {
                max = (h.duration * 10).toInt().coerceAtLeast(1)
                progress = (h.position * 10).toInt().coerceIn(0, max)
                setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                    override fun onProgressChanged(s: SeekBar, p: Int, fromUser: Boolean) {
                        if (fromUser) timeLabel?.text = "${clock(p / 10.0)} / ${clock(h.duration)}"
                    }
                    override fun onStartTrackingTouch(s: SeekBar) { dragging = true }
                    override fun onStopTrackingTouch(s: SeekBar) { dragging = false; h.seekTo(s.progress / 10.0) }
                })
                // A controller: Select picks it up, Left and Right move it in steps of 2 %, Select seeks there
                keyProgressIncrement = (max / 50).coerceAtLeast(1)
                tag = Controls.SliderEdit({ dragging = true }, { dragging = false; h.seekTo(progress / 10.0) })
            }
            box.addView(timeLabel)
            box.addView(bar)
            fun pauseIcon() = if (h.paused) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause
            val playIcon = icon(pauseIcon(), 36)
            val play = button(playIcon, desc = "Play or pause", sizeDp = 64, oval = true, fill = Color.rgb(194, 24, 91)) {
                h.togglePause()
                playIcon.setImageResource(pauseIcon())
            }
            box.addView(LinearLayout(a).apply {
                orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
                addView(button(icon(android.R.drawable.ic_media_previous, 26), desc = "Back to the start") { h.seekTo(0.0) })
                addView(button(icon(android.R.drawable.ic_media_rew, 26), label("5"), desc = "Back 5 seconds") { h.seekTo(h.position - 5) })
                addView(play)
                addView(button(icon(android.R.drawable.ic_media_ff, 26), label("5"), desc = "Forward 5 seconds") { h.seekTo(h.position + 5) })
                addView(button(icon(android.R.drawable.ic_media_next, 26), desc = "Go to the end") { h.seekTo(h.duration) })
            })
            ticker = object : Runnable {
                override fun run() {
                    if (d.isShowing) {
                        if (!dragging) {
                            // a story's scenes have their own lengths, and the one playing changes at a jump
                            bar?.let { b ->
                                val m = (h.duration * 10).toInt().coerceAtLeast(1)
                                if (b.max != m) b.max = m
                                b.progress = (h.position * 10).toInt().coerceIn(0, m)
                            }
                            timeLabel?.text = "${clock(h.position)} / ${clock(h.duration)}"
                        }
                        ui.postDelayed(this, 250)
                    }
                }
            }
        }
        box.addView(LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), dp(6), dp(8), 0)
            addView(label("🔊", 20f).apply { contentDescription = "Volume" })
            addView(volumeBar(a), LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        })
        // Loop (its symbol with the switch right beside it), the display settings and Exit, in both
        val loopGroup = LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), 0, dp(8), 0)
            addView(label("↻", 26f).apply { contentDescription = "Loop" })
            addView(Switch(a).apply {
                isChecked = h.authorLoops || h.loopOn()
                isEnabled = !h.authorLoops
                contentDescription = if (h.authorLoops) "Loop (the recording loops)" else "Loop"
                setOnCheckedChangeListener { _, on -> h.setLoop(on) }
                layoutParams = LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply { leftMargin = dp(6) }
            })
            if (h.authorLoops) addView(label("(set by the recording)", 12f).apply {
                setTextColor(Color.LTGRAY)
                (layoutParams as? LinearLayout.LayoutParams)?.leftMargin = dp(6)
            })
        }
        box.addView(LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, 0)
            addView(loopGroup)
            addView(View(a), LinearLayout.LayoutParams(0, 1, 1f))   // pushes the others to the right
            if (!h.counting) addView(button(label("Restart", 14f), desc = "Restart the recording from its beginning", weight = 0f) { d.dismiss(); h.restart() }.apply {
                layoutParams = LinearLayout.LayoutParams(dp(84), dp(48)).apply { setMargins(dp(3), 0, dp(3), 0) }
            })
            addView(button(label("⚙", 22f), desc = "Display settings", weight = 0f) { d.dismiss(); h.displaySettings() }.apply {
                layoutParams = LinearLayout.LayoutParams(dp(56), dp(48)).apply { setMargins(dp(3), 0, dp(3), 0) }
            })
            addView(button(icon(android.R.drawable.ic_menu_close_clear_cancel, 24), desc = "Exit", weight = 0f) { d.dismiss(); h.exit() }.apply {
                layoutParams = LinearLayout.LayoutParams(dp(56), dp(48)).apply { setMargins(dp(3), 0, dp(3), 0) }
            })
        })

        // A controller is connected: say how it works here
        val pad = android.view.InputDevice.getDeviceIds().any { id ->
            android.view.InputDevice.getDevice(id)?.let { it.isExternal && !it.isVirtual } == true
        }
        if (pad) box.addView(label("Controller: arrows move, Select presses, Back closes", 11f).apply {
            setTextColor(Color.GRAY); setPadding(0, dp(6), 0, 0)
        })

        d.setContentView(box)
        d.setCanceledOnTouchOutside(true)
        d.setOnDismissListener { ui.removeCallbacks(ticker); dialog = null; h.closed() }
        d.window?.let { w ->
            w.setBackgroundDrawableResource(android.R.color.transparent)
            w.setGravity(Gravity.BOTTOM)
            w.setLayout((a.resources.displayMetrics.widthPixels * 0.92).toInt().coerceAtMost(dp(640)), WindowManager.LayoutParams.WRAP_CONTENT)
            w.clearFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND)
        }
        dialog = d
        Controls.drive(d)
        d.show()
        if (!h.counting) { timeLabel?.text = "${clock(h.position)} / ${clock(h.duration)}"; ui.post(ticker) }
    }

    fun dismiss() { dialog?.dismiss() }
}

/** A slider for the phone's media volume (what the session's sound plays on), kept level with the volume buttons. */
fun volumeBar(c: android.content.Context): SeekBar {
    val am = c.getSystemService(android.content.Context.AUDIO_SERVICE) as android.media.AudioManager
    return SeekBar(c).apply {
        max = am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)
        progress = am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC)
        contentDescription = "Volume"
        setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onProgressChanged(s: SeekBar, p: Int, fromUser: Boolean) {
                if (fromUser) am.setStreamVolume(android.media.AudioManager.STREAM_MUSIC, p, 0)
            }
            override fun onStartTrackingTouch(s: SeekBar) {}
            override fun onStopTrackingTouch(s: SeekBar) {}
        })
    }
}
