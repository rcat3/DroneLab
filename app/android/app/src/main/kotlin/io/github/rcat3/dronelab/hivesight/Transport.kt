package io.github.rcat3.dronelab.hivesight

import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.ViewGroup
import android.view.Window
import android.view.WindowManager
import android.widget.Button
import android.widget.LinearLayout
import android.widget.SeekBar
import android.widget.Switch
import android.widget.TextView

/**
 * The controls over a recording, brought up with a long press on the phone's screen (they are on the phone, not
 * in the headset's picture): play or pause, back 5 s, back to the start, forward 5 s, to the end, a draggable bar,
 * Exit and Loop. Before the recording starts, with its countdown showing, they are "Add 15 seconds" and "Start now"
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

    private fun button(text: String, weight: Float = 1f, onClick: () -> Unit) = Button(a).apply {
        this.text = text; isAllCaps = false; textSize = 15f; minWidth = 0; minimumWidth = 0
        setOnClickListener { onClick() }
        layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, weight).apply { setMargins(dp(3), dp(3), dp(3), dp(3)) }
    }

    /** A button with a symbol (a system media icon) and, if given, a few characters beside it (the 5 of "back 5 s"). */
    private fun iconButton(icon: Int, label: String, desc: String, weight: Float = 1f, onClick: () -> Unit) = button(label, weight, onClick).apply {
        setCompoundDrawablesWithIntrinsicBounds(icon, 0, 0, 0)
        compoundDrawablePadding = dp(2)
        contentDescription = desc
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
        var pauseButton: Button? = null
        var dragging = false

        if (h.counting) {
            box.addView(TextView(a).apply {
                text = "The recording hasn't started yet"; setTextColor(Color.LTGRAY); textSize = 15f; gravity = Gravity.CENTER
                setPadding(0, 0, 0, dp(8))
            })
            box.addView(LinearLayout(a).apply {
                orientation = LinearLayout.HORIZONTAL
                addView(button("+15 s") { h.addCountdown(); d.dismiss() }.apply { contentDescription = "Add 15 seconds"; textSize = 20f })
                addView(iconButton(android.R.drawable.ic_media_play, "", "Start now") { h.startNow(); d.dismiss() })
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
            }
            box.addView(timeLabel)
            box.addView(bar)
            fun pauseIcon() = if (h.paused) android.R.drawable.ic_media_play else android.R.drawable.ic_media_pause
            pauseButton = iconButton(pauseIcon(), "", "Play or pause") {
                h.togglePause()
                pauseButton?.setCompoundDrawablesWithIntrinsicBounds(pauseIcon(), 0, 0, 0)
            }
            box.addView(LinearLayout(a).apply {
                orientation = LinearLayout.HORIZONTAL
                addView(iconButton(android.R.drawable.ic_media_previous, "", "Back to the start") { h.seekTo(0.0) })
                addView(iconButton(android.R.drawable.ic_media_rew, "5", "Back 5 seconds") { h.seekTo(h.position - 5) })
                addView(pauseButton)
                addView(iconButton(android.R.drawable.ic_media_ff, "5", "Forward 5 seconds") { h.seekTo(h.position + 5) })
                addView(iconButton(android.R.drawable.ic_media_next, "", "Go to the end") { h.seekTo(h.duration) })
            })
            ticker = object : Runnable {
                override fun run() {
                    if (d.isShowing) {
                        if (!dragging) {
                            bar?.progress = (h.position * 10).toInt().coerceIn(0, bar?.max ?: 0)
                            timeLabel?.text = "${clock(h.position)} / ${clock(h.duration)}"
                        }
                        ui.postDelayed(this, 250)
                    }
                }
            }
        }
        // Loop and Exit, in both
        val loop = Switch(a).apply {
            text = if (h.authorLoops) "↻  (set by the recording)" else "↻"
            contentDescription = "Loop"
            setTextColor(Color.WHITE); textSize = 24f
            isChecked = h.authorLoops || h.loopOn()
            isEnabled = !h.authorLoops
            setOnCheckedChangeListener { _, on -> h.setLoop(on) }
            layoutParams = LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1.4f).apply { setMargins(dp(6), dp(3), dp(3), dp(3)) }
        }
        box.addView(LinearLayout(a).apply {
            orientation = LinearLayout.HORIZONTAL; gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, 0)
            addView(loop)
            addView(button("⚙", 0.7f) { d.dismiss(); h.displaySettings() }.apply { contentDescription = "Display settings"; textSize = 20f })
            addView(iconButton(android.R.drawable.ic_menu_close_clear_cancel, "", "Exit", 0.7f) { d.dismiss(); h.exit() })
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
        d.show()
        if (!h.counting) { timeLabel?.text = "${clock(h.position)} / ${clock(h.duration)}"; ui.post(ticker) }
    }

    fun dismiss() { dialog?.dismiss() }
}
