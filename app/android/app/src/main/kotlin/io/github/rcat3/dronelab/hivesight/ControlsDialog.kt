package io.github.rcat3.dronelab.hivesight

import android.app.Activity
import android.app.AlertDialog
import android.view.KeyEvent
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** The screens for setting up a controller: which buttons mean what, and a place to see what a controller sends. */
object ControlsDialog {
    /** How far the list was scrolled, to come back to after a change. */
    private var scrolled = 0

    private fun dp(a: Activity, v: Int) = (v * a.resources.displayMetrics.density).toInt()

    private fun names(codes: Set<Int>) = if (codes.isEmpty()) "no button" else codes.sorted().joinToString(", ") { Controls.keyName(it) }

    /** The list of intents, each with its buttons and a way to change them. [done] runs when it closes. */
    fun show(a: Activity, keepScroll: Boolean = false, done: () -> Unit) {
        if (!keepScroll) scrolled = 0
        val pad = dp(a, 16)
        val box = LinearLayout(a).apply { orientation = LinearLayout.VERTICAL; setPadding(pad, pad, pad, 0) }
        var dlg: AlertDialog? = null
        fun again(after: () -> Unit) { dlg?.dismiss(); after() }
        box.addView(TextView(a).apply {
            text = "Pair the controller first (its Bluetooth settings), then tap Set and press a button on it. " +
                "A button does one thing; setting one that is used elsewhere moves it."
        })
        for ((intent, codes) in Controls.current()) {
            box.addView(TextView(a).apply { text = "\n${intent.label}: ${names(codes)}"; textSize = 16f })
            box.addView(TextView(a).apply { text = intent.about; textSize = 12f })
            box.addView(LinearLayout(a).apply {
                addView(Button(a).apply { text = "Set"; setOnClickListener { again { learn(a, intent, done) } } })
                addView(Button(a).apply { text = "Clear"; setOnClickListener { Controls.clear(intent); again { show(a, true, done) } } })
            })
        }
        dlg = AlertDialog.Builder(a).setTitle("Controller buttons")
            .setView(android.widget.ScrollView(a).apply {
                addView(box)
                // Setting or clearing a button shows the list again: at the same place
                setOnScrollChangeListener { _, _, y, _, _ -> scrolled = y }
                post { scrollTo(0, scrolled) }
            })
            .setPositiveButton("Done", null)
            .setNeutralButton("Test") { _, _ -> test(a, done) }
            .setNegativeButton("Reset") { _, _ -> Controls.reset(); show(a, true, done) }
            .setOnCancelListener { done() }
            .create()
        Controls.drive(dlg)
        dlg.show()
        dlg.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener { dlg.dismiss(); done() }
    }

    /** Waits for one button press and gives it to [intent]. */
    private fun learn(a: Activity, intent: ButtonIntent, done: () -> Unit) {
        var dlg: AlertDialog? = null
        dlg = AlertDialog.Builder(a).setTitle(intent.label)
            .setMessage("Press the button on your controller that should ${intent.about}.")
            .setNegativeButton("Cancel") { _, _ -> show(a, true, done) }
            .setOnKeyListener { d, code, ev ->
                if (code == KeyEvent.KEYCODE_BACK || Controls.reserved(code)) false
                else {
                    if (ev.action == KeyEvent.ACTION_DOWN && ev.repeatCount == 0) {
                        Controls.assign(intent, code)
                        d.dismiss(); show(a, true, done)
                    }
                    true
                }
            }
            .setOnCancelListener { show(a, true, done) }
            .show()
    }

    /** Shows each button press as it arrives, and what it means. */
    private fun test(a: Activity, done: () -> Unit) {
        val seen = TextView(a).apply { text = "Press buttons on the controller.\n\n(Nothing yet)"; textSize = 16f; setPadding(dp(a, 16), dp(a, 16), dp(a, 16), 0) }
        AlertDialog.Builder(a).setTitle("Test controller").setView(seen)
            .setPositiveButton("Done") { _, _ -> show(a, true, done) }
            .setOnKeyListener { _, code, ev ->
                if (code == KeyEvent.KEYCODE_BACK) false
                else {
                    if (ev.action == KeyEvent.ACTION_DOWN && ev.repeatCount == 0) {
                        val means = Controls.intentFor(code)?.label ?: if (Controls.reserved(code)) "kept by the phone" else "not set"
                        val from = ev.device?.name?.let { " from $it (device ${ev.deviceId})" } ?: ""
                        seen.text = "Press buttons on the controller.\n\n${Controls.keyName(code)} ($code)$from\nMeans: $means"
                    }
                    true
                }
            }
            .setOnCancelListener { show(a, true, done) }
            .show()
    }
}
