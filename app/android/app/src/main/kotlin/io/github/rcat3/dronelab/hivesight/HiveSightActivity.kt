package io.github.rcat3.dronelab.hivesight

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.graphics.Color
import android.net.wifi.WifiManager
import android.opengl.GLSurfaceView
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import androidx.annotation.RequiresApi
import android.view.Gravity
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.Button
import android.widget.CheckBox
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import org.json.JSONObject

@RequiresApi(30)
class HiveSightActivity : Activity() {
    private lateinit var glView: GLSurfaceView
    private lateinit var renderer: StereoRenderer
    private lateinit var head: HeadTracker
    private lateinit var labels: List<TextView>
    private lateinit var divider: android.view.View
    private lateinit var control: ControlClient
    private lateinit var video: RtpVideoReceiver
    private lateinit var decoder: VideoDecoder
    private lateinit var audio: AudioEngine
    private var wifiLock: WifiManager.WifiLock? = null
    private val ui = Handler(Looper.getMainLooper())
    @Volatile private var status = "Starting…"
    @Volatile private var ended: String? = null
    private lateinit var session: Session
    /** Set once the view has what it needs (a session, or a recording): onCreate may finish before. */
    private var ready = false
    /** A recording, played here with no Guide and no network. */
    private var player: Player? = null
    /** What is playing: one timeline, or an interactive recording's scenes ([Story]). */
    private var story: Story? = null
    /** Where the story has got to; the same one across a pause or a seek, a new one when it begins again. */
    private var runner: StoryRunner? = null
    private var playTitle = ""
    private var pictures: Pictures? = null
    private var sounds: Sounds? = null
    private val playing get() = player != null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Only ever opened by the app, with a session it has checked
        val timeline = intent.getStringExtra("timeline")
        val s = if (timeline == null) sessionOf(intent) else null
        if (s == null && timeline == null) { finish(); return }
        Params.init(this); Controls.attach(this)
        Vars.begin(this)
        if (s != null) {
            session = s
            if (s.name.isNotBlank()) Vars.name = s.name
            Vars.guide = s.guide
            Params.lightPulse = s.lightPulse
        } else {
            // A story is staged as graph.json beside its scenes; anything else is the one timeline
            val parsed = runCatching {
                val file = java.io.File(timeline!!)
                val text = file.readText()
                if (intent.getBooleanExtra("story", false)) Story.parse(text) { java.io.File(file.parentFile, it).readText() } else Story.single(text)
            }.getOrNull()
            if (parsed == null) { finish(); return }
            playTitle = intent.getStringExtra("title") ?: ""
            Params.lightPulse = intent.getBooleanExtra("lightPulse", false)
            Params.resetForPlayback()
            story = parsed
            runner = newRunner()
            loopGap = intent.getIntExtra("loopGap", 0)
            player = newPlayer(intent.getDoubleExtra("from", 0.0))
            intent.getStringExtra("name")?.takeIf { it.isNotBlank() }?.let { Vars.name = it }
            Vars.title = playTitle
            Vars.author = intent.getStringExtra("author") ?: ""
            Vars.lengthSeconds = intent.getIntExtra("length", 0).toDouble()
            Vars.elapsedOf = { player?.position() ?: 0.0 }
        }
        ready = true
        applyOrientation()
        // The brightness it has now, held (the phone's automatic brightness would
        // otherwise keep adjusting it as the light sensor changes), until the Guide sets one
        phoneBrightness = (android.provider.Settings.System.getInt(
            contentResolver, android.provider.Settings.System.SCREEN_BRIGHTNESS, 128) / 255f).coerceIn(0.05f, 1f)
        Params.onChange = { k -> if (k == "fx.screen") ui.post { applyBrightness() } }
        val power = PowerOptions.read(this)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        window.attributes = window.attributes.apply {
            layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
            preferredDisplayModeId = refreshMode(power.refresh)
        }
        applyBrightness()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        if (power.sustained && pm.isSustainedPerformanceModeSupported) window.setSustainedPerformanceMode(true)

        val dm = resources.displayMetrics
        val pxPerMm = maxOf(dm.xdpi, dm.ydpi) / 25.4f

        decoder = VideoDecoder(
            onNeedKeyframe = { if (::control.isInitialized) control.requestKeyframe() },
            onVideoSize = { w, h -> renderer.videoW = w; renderer.videoH = h },
        )
        head = HeadTracker(this) { @Suppress("DEPRECATION") windowManager.defaultDisplay.rotation }
        renderer = StereoRenderer(pxPerMm, blank = playing, head = head,
            beatHz = { if (::audio.isInitialized) audio.currentBeatHz else 0f },
            onSurfaceReady = { decoder.surface = it },
            requestRender = { glView.requestRender() })
        // Picking an option by looking at it: a short buzz
        renderer.onMenuPick = { ui.post { glView.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY) } }
        if (playing) {
            val zip = intent.getStringExtra("file")
            val ranges = runCatching {
                val j = JSONObject(intent.getStringExtra("media") ?: "{}")
                j.keys().asSequence().associateWith { k -> j.getJSONArray(k).let { longArrayOf(it.getLong(0), it.getLong(1)) } }
            }.getOrDefault(emptyMap())
            // A recording with no media files still has pictures (colours, black): they are drawn by Pictures too
            if (zip != null) {
                pictures = Pictures(renderer, { renderer.surfaceOf(it) }, java.io.File(zip), ranges,
                    audio = { if (::audio.isInitialized) audio else null })
                sounds = Sounds({ if (::audio.isInitialized) audio else null }, java.io.File(zip), ranges)
            }
        }
        glView = GLSurfaceView(this).apply {
            setEGLContextClientVersion(2)
            setRenderer(renderer)
            renderMode = GLSurfaceView.RENDERMODE_CONTINUOUSLY // smooth fades; picks up frames at vsync
        }

        // Status text, drawn once per eye so it is readable inside the viewer.
        val root = FrameLayout(this)
        root.setBackgroundColor(Color.BLACK)
        root.addView(glView)
        val row = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        labels = List(2) {
            TextView(this).apply {
                setTextColor(Color.rgb(170, 170, 170)); textSize = 13f; gravity = Gravity.CENTER
                setShadowLayer(4f, 0f, 0f, Color.BLACK)
            }
        }
        for (l in labels) row.addView(l, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.MATCH_PARENT, 1f))
        root.addView(row, FrameLayout.LayoutParams(FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT))
        // While a recording waits to start: a line down the middle, where the two eyes meet, to line the phone up by
        divider = android.view.View(this).apply {
            setBackgroundColor(Color.argb(200, 255, 255, 255)); visibility = android.view.View.GONE
        }
        root.addView(divider, FrameLayout.LayoutParams(dp(2), FrameLayout.LayoutParams.MATCH_PARENT, Gravity.CENTER_HORIZONTAL))
        setContentView(root)

        // Long-press (outside the viewer) opens settings. Taps do nothing: they
        // happen too easily putting the phone in the viewer or taking it out.
        val gestures = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onLongPress(e: MotionEvent) = if (playing) showTransport() else showSettings()
            // A 360 picture: two quick taps take where the phone points as straight ahead
            override fun onDoubleTap(e: MotionEvent): Boolean { head.recenter(); return true }
        })
        glView.setOnTouchListener { _, e -> gestures.onTouchEvent(e); true }

        current = this
        video = RtpVideoReceiver(VIDEO_PORT, onAccessUnit = decoder::submit, onNeedKeyframe = { if (::control.isInitialized) control.requestKeyframe() })
        audio = AudioEngine(AUDIO_PORT, MEDIA_PORT)
        if (!playing) {
            control = newControl()
            // Guide preview: both taps send through whichever control client is current.
            renderer.preview = PreviewVideo { t, b -> control.sendBinary(t, b) }
            audio.monitor = PreviewAudio { t, b -> control.sendBinary(t, b) }
            requestLocalNetworkIfNeeded()
        }
    }

    private fun newControl() = ControlClient(session, VIDEO_PORT, AUDIO_PORT, onStatus = { status = it },
        onEnded = { ended = it; stopToys("ended") }, words = renderer.words,
        onToys = { v -> onToys?.invoke(v) }, onLink = { up -> if (!up) stopToys("link") })

    /** Everything the Guide has running on our toys stops, for whichever reason. */
    private fun stopToys(why: String) {
        onToysStop?.invoke(why)
    }

    override fun onResume() {
        super.onResume()
        if (!ready) return
        hideSystemUi()
        glView.onResume()
        val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        // Disables Wi-Fi power save while we're in the foreground: big jitter win.
        // A recording plays from the phone: nothing in the view uses Wi-Fi, so it holds no lock whatever the option says
        val wifiMode = if (playing) null else when (PowerOptions.now.wifi) {
            "none" -> null
            "high-perf" -> @Suppress("DEPRECATION") WifiManager.WIFI_MODE_FULL_HIGH_PERF
            else -> WifiManager.WIFI_MODE_FULL_LOW_LATENCY
        }
        wifiLock = wifiMode?.let {
            wm.createWifiLock(it, "hivesight").apply { setReferenceCounted(false); acquire() }
        }
        if (playing) audio.start(network = false) else { decoder.start(); video.start(); audio.start() }
        inFront = true
        Quiet.start(this)
        if (playing) beginPlayback()
        else {
            if (ended == null) control.start()
            ui.post(statsTick)
        }
    }

    override fun onPause() {
        if (!ready) { super.onPause(); return }
        ui.removeCallbacks(statsTick)
        inFront = false
        Quiet.restore(this)
        if (playing) {
            ui.removeCallbacks(countdownTick); ui.removeCallbacks(startPlayer); ui.removeCallbacks(restartRun); ui.removeCallbacks(endScreen); transport?.dismiss()
            // Leaving the view stops a recording for good: there is no one to carry on for
            saveResume()
            player?.stop()
            pictures?.release(); pictures = null
            sounds?.release(); sounds = null
            renderer.exiting = true
            stopToys("left")
            audio.stop()
            if (!isFinishing) finish()
        } else {
            control.stop(); video.stop(); audio.stop(); decoder.stop()
        }
        wifiLock?.release()
        head.stop()
        glView.onPause()
        super.onPause()
    }

    // The volume buttons are the phone's volume (the headset's controls use them for other things);
    // leaving is from the long-press menu: the view goes black at once, the Guide is told, and the
    // Activity closes. There's no confirmation, on purpose.
    private fun leaveSession() {
        if (!::renderer.isInitialized || isFinishing) return
        renderer.exiting = true
        stopToys("left")
        player?.stop()
        Params.set("fx.fade", 0.0)
        Params.set("photic.on", false)
        if (::control.isInitialized) control.sendLeft() // control.stop() closes after it's sent
        ui.postDelayed({ finish() }, 150)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) hideSystemUi()
    }

    // ------------------------------------------------------------------ stats
    private var lastBytes = 0L
    private var lastFrames = 0L
    private var lastTick = 0L

    private val statsTick = object : Runnable {
        override fun run() {
            val now = System.nanoTime()
            val dt = if (lastTick == 0L) 1.0 else (now - lastTick) / 1e9
            lastTick = now
            val fps = ((renderer.renderedFrames - lastFrames) / dt).toInt()
            val kbps = ((video.bytes - lastBytes) * 8 / 1000 / dt).toInt()
            lastFrames = renderer.renderedFrames; lastBytes = video.bytes
            val videoLive = now - video.lastPacketNs < 1_000_000_000L
            val bm = getSystemService(Context.BATTERY_SERVICE) as BatteryManager
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            val stats = JSONObject()
                .put("fps", fps).put("kbps", kbps).put("loss", video.lost)
                .put("res", decoder.resolution).put("rtt_ms", control.rttMs)
                .put("audio_ms", audio.bufferedMs).put("underruns", audio.underruns)
                .put("media_ms", audio.mediaBufferedMs)
                .put("out_latency_ms", audio.outLatencyMs)
                .put("battery", bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY))
                .put("thermal", pm.currentThermalStatus)
            control.sendStats(stats)

            val text = when {
                ended != null -> "$ended\nBack leaves the view"
                control.connectedHost == null -> status
                !videoLive -> "$status\nwaiting for video…"
                Params.b("view.stats") ->
                    "$fps fps  $kbps kb/s  loss ${video.lost}\nrtt ${control.rttMs} ms  " +
                        "voice buf ${audio.bufferedMs} ms  out ${audio.outLatencyMs} ms\n${decoder.resolution}"
                else -> ""
            }
            // What needs reading in the viewer (not connected, ended, waiting) is big and white; the stats stay small and quiet
            val notice = ended != null || control.connectedHost == null || !videoLive
            // A notice is drawn as words, through the lenses; the quiet stats stay as plain text
            renderer.words.notice(if (notice) text else null, 0.09f)
            for (l in labels) l.text = if (notice) "" else text
            ui.postDelayed(this, 1000)
        }
    }

    // --------------------------------------------------------------- settings
    private fun showSettings() {
        val prefs = Params.prefs() ?: return
        val pad = (16 * resources.displayMetrics.density).toInt()
        val reverse = CheckBox(this).apply {
            text = "Flip screen (reverse landscape)"
            isChecked = prefs.getBoolean("reverse", false)
        }
        var dlg: AlertDialog? = null
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(pad, pad, pad, 0)
            addView(TextView(context).apply { text = if (playing) "Playing $playTitle" else "Guided by ${session.guide}" })
            addView(reverse)
            addView(CheckBox(context).apply {
                text = "Show the stats"
                isChecked = Params.b("view.stats")
                setOnCheckedChangeListener { _, on -> Params.set("view.stats", on) }
            })
            addView(TextView(context).apply {
                text = "\nVolume"
            })
            addView(volumeBar(this@HiveSightActivity))
            addView(Button(context).apply {
                text = "Controller buttons…"
                setOnClickListener {
                    prefs.edit().putBoolean("reverse", reverse.isChecked).apply(); applyOrientation()
                    dlg?.dismiss()
                    ControlsDialog.show(this@HiveSightActivity) { hideSystemUi() }
                }
            })
            addView(TextView(context).apply {
                text = "\nLens calibration is adjusted from the Guide page and saved on this phone."
            })
        }
        dlg = AlertDialog.Builder(this).setTitle("HiveSight").setView(box)
            .setPositiveButton("Save") { _, _ ->
                prefs.edit().putBoolean("reverse", reverse.isChecked).apply()
                applyOrientation()
            }
            .setNegativeButton("Cancel", null)
            .setNeutralButton("Leave HiveSight") { _, _ -> leaveSession() }
            .setOnDismissListener { hideSystemUi() }
            .create().also { Controls.drive(it); it.show() }
    }

    // ------------------------------------------------------------ controllers
    /** A mapped controller button does what it means; anything else is left to the phone. */
    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        Controls.stopKey(e)?.let { return it }
        val intent = Controls.intentFor(e.keyCode) ?: return super.dispatchKeyEvent(e)
        if (e.action == KeyEvent.ACTION_DOWN && Controls.accept(intent, e)) when (intent) {
            ButtonIntent.STOP -> {}
            ButtonIntent.CONFIRM -> renderer.menu.confirm()
            ButtonIntent.RIGHT, ButtonIntent.DOWN -> renderer.menu.moveFocus(1)
            ButtonIntent.LEFT, ButtonIntent.UP -> renderer.menu.moveFocus(-1)
            ButtonIntent.RECENTER -> head.recenter()
            ButtonIntent.MENU, ButtonIntent.BACK -> if (playing) toggleViewerMenu() else showSettings()
        }
        return true
    }

    // ------------------------------------------------------------------ misc
    private fun applyOrientation() {
        requestedOrientation = if (Params.prefs()?.getBoolean("reverse", false) == true)
            ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE else ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
    }

    // ------------------------------------------------------- recording start
    // A recording waits before it starts, with what it is and a countdown on both
    // eyes' halves (time to get the headset on); then the text fades and the
    // recording begins a few seconds later.
    private var countdownEnd = 0L
    private var counting = false
    private var started = false
    private val startPlayer = Runnable { started = true; player?.start() }

    private val countdownTick = object : Runnable {
        override fun run() {
            val left = ((countdownEnd - android.os.SystemClock.elapsedRealtime() + 999) / 1000).toInt()
            if (left > 0) {
                renderer.words.notice(infoText(left), 0.055f)
                ui.postDelayed(this, 250)
                return
            }
            renderer.words.notice(null); divider.visibility = android.view.View.GONE
            ui.postDelayed(startPlayer, INFO_FADE_MS + START_AFTER_FADE_MS)
        }
    }

    private fun infoText(left: Int): String {
        val title = playTitle.ifEmpty { "A recording" }
        val by = intent.getStringExtra("author")?.takeIf { it.isNotEmpty() }?.let { "\nby $it" } ?: ""
        val about = intent.getStringExtra("description")?.takeIf { it.isNotEmpty() }
            ?.let { "\n\n" + if (it.length > 260) it.take(257) + "…" else it } ?: ""
        val len = intent.getIntExtra("length", 0).let { if (it > 0) "  ·  ${it / 60}:${"%02d".format(it % 60)}" else "" }
        return "$title$by$len$about\n\nStarts in ${left / 60}:${"%02d".format(left % 60)}\nLong press for the controls"
    }

    private fun beginPlayback() {
        if (counting) return
        counting = true
        val delay = intent.getIntExtra("delay", 0)
        if (delay <= 0) { started = true; player?.start(); return }
        divider.visibility = android.view.View.VISIBLE
        countdownEnd = android.os.SystemClock.elapsedRealtime() + delay * 1000L
        ui.post(countdownTick)
    }

    private fun dp(v: Int) = (v * resources.displayMetrics.density).toInt()

    /** The recording is over: fade to black, stop the toys and the light pulse and beats, and
     *  stay in the view with a message until you leave from the long-press menu. */
    /** Where a recording was left, for "Carry on from": kept until it's played to its end. */
    private fun saveResume() {
        val id = intent.getStringExtra("id") ?: return
        val p = player ?: return
        if (story?.isSingle != true) return // a story has no one place to come back to
        val edit = Params.prefs()?.edit() ?: return
        if (p.ended) edit.remove("resume.$id") else edit.putFloat("resume.$id", p.position().toFloat())
        edit.apply()
    }

    private fun newRunner() = StoryRunner(story!!).also { it.begin() }

    /** A `cut` jump in a story: what the last scene had showing, saying and playing is stopped, as a seek does. */
    private fun cutScene(stopSound: Boolean, stopToys: Boolean, keepAudio: Boolean) {
        if (stopSound) sounds?.release()
        if (stopToys) stopToys("cut")
        pictures?.take(JSONObject().put("kind", "black"), null)
        renderer.words.clear(null, 0f)
        Params.resetForPlayback(keepAudio)
    }

    private fun newPlayer(startAt: Double, held: Boolean = false, fresh: Boolean = false): Player {
        if (fresh) runner = newRunner()
        val r = runner!!
        if (!story!!.isSingle) Vars.lengthSeconds = r.current.length
        return Player(r, wordsOf = { renderer.words }, picturesOf = { pictures }, soundsOf = { sounds },
            toysOn = intent.getBooleanExtra("toys", false), startAt = startAt, onEnd = { ui.post { endPlayback() } }, startHeld = held,
            onCut = ::cutScene, factsOf = { Vars.storyFacts(Vars.snapshot()) },
            onScene = { sc -> if (!story!!.isSingle) Vars.lengthSeconds = sc.length },
            menuOf = { renderer.menu })
    }

    /** Begins the recording again from the start: what it had showing, saying and playing is cleared first. */
    private val restartRun = Runnable {
        if (isFinishing) return@Runnable
        player?.stop()
        sounds?.release()
        pictures?.take(JSONObject().put("kind", "black"), null)
        renderer.words.clear(null, 0f)
        Params.resetForPlayback()
        val p = newPlayer(0.0, fresh = true)
        player = p
        p.start()
    }

    /** What shows once it has faded out at the end, unless something (a seek) comes first. */
    private val endScreen = Runnable {
        if (isFinishing) return@Runnable
        renderer.words.notice("End of Recording\n\nLong press for the controls, where you can leave HiveSight", 0.06f)
    }

    private fun endPlayback() {
        if (isFinishing) return
        // Made to loop: round again at once, the author has made the join
        if (player?.loops == true) { ui.post(restartRun); return }
        val gap = loopGap
        stopToys("ended")
        // the voice and music go as the picture does (a story can end with them still playing)
        sounds?.fadeOutAll(Params.f("fx.fade_s").toFloat())
        Params.set("photic.on", false)
        Params.set("beats.on", false)
        renderer.words.clear(null, 1f)
        Params.set("fx.fade", 0.0)
        // The phone is set to loop: fade out, wait the gap, and begin again
        if (gap > 0) { ui.postDelayed(restartRun, (Params.f("fx.fade_s") * 1000).toLong() + gap * 1000L); return }
        ui.postDelayed(endScreen, (Params.f("fx.fade_s") * 1000).toLong() + 400)
    }

    // ------------------------------------------------------------- transport
    // The controls a long press brings up (Transport.kt). Pausing stops the player and keeps where it was; carrying on, or
    // going to another place, starts a new one there, which brings up the state at that point the way "Carry on from" does.
    private var paused = false
    private var pausedAt = 0.0
    /** The gap before a recording that stops starts again (0: it waits); the phone's setting, which Loop here changes. */
    private var loopGap = 0
    private var transport: Transport? = null

    private fun flutterPrefs() = getSharedPreferences("FlutterSharedPreferences", MODE_PRIVATE)

    private fun playPosition(): Double = (if (paused) pausedAt else player?.position() ?: 0.0).coerceIn(0.0, player?.duration ?: 0.0)

    // ------------------------------------------------------- the controls, in the viewer
    // A controller's menu button puts the controls up in the headset, as options on panels (drawn the way a story's choices are);
    // a long press on the screen still brings up the phone's own. The controller moves the highlight and confirms (looking does nothing).
    private var viewerActions: List<() -> Unit> = emptyList()
    private var viewerStays: List<Boolean> = emptyList()
    private var viewerMenuOpen = false

    private val viewerMenuTick = object : Runnable {
        override fun run() {
            if (!viewerMenuOpen) return
            val menu = renderer.menu
            val picked = menu.takePicked()
            if (picked in viewerActions.indices && viewerStays[picked]) {
                viewerActions[picked]()
            } else if (picked in viewerActions.indices) {
                viewerMenuOpen = false
                menu.close()
                viewerActions[picked]()
                return
            }
            if (menu.idle) { viewerMenuOpen = false; return } // faded out (or taken by something else)
            ui.postDelayed(this, 100)
        }
    }

    private fun toggleViewerMenu() {
        val menu = renderer.menu
        if (viewerMenuOpen) { viewerMenuOpen = false; menu.close(); return }
        val p = player ?: return showTransport()
        // Nothing to look with, or a choice from the recording is up: the phone's controls instead
        if (!menu.available() || !menu.idle) return showTransport()
        val items = ArrayList<Pair<AskedOption, () -> Unit>>()
        fun add(label: String, icon: String?, stays: Boolean = false, act: () -> Unit) {
            items.add(AskedOption(items.size, label, icon, null, null, stays) to act)
        }
        // side by side in the grid: they follow an even number of options
        fun addVolume() {
            add("Volume \u2212", "down", stays = true) { stepVolume(-1) }
            add("Volume +", "up", stays = true) { stepVolume(1) }
        }
        if (counting && !started) {
            add("Start now", "play") { startNow() }
            add("+15 s", null) { addCountdown() }
            addVolume()
        } else {
            add("Back 5 s", "left") { jumpTo(playPosition() - 5) }
            add("Forward 5 s", "right") { jumpTo(playPosition() + 5) }
            add(if (paused) "Play" else "Pause", if (paused) "play" else "stop") { togglePlayback() }
            add("Restart", null) { restartAll() }
            addVolume()
        }
        if (!p.loops) {
            val on = flutterPrefs().getBoolean("flutter.hiveSightLoop", false)
            add(if (on) "Loop: on" else "Loop: off", null) {
                flutterPrefs().edit().putBoolean("flutter.hiveSightLoop", !on).apply()
                loopGap = if (!on) flutterPrefs().getLong("flutter.hiveSightLoopGap", 5).toInt() else 0
            }
        }
        add("Exit", "door") { leaveSession() }
        add("Close", "no") {}
        viewerActions = items.map { it.second }
        viewerStays = items.map { it.first.stays }
        viewerMenuOpen = true
        menu.open(Asking(0.0, Double.MAX_VALUE, ASK_DWELL_DEFAULT, "grid", items.map { it.first },
            JSONObject().put("ask", JSONObject().put("question", volumeText())), manual = true))
        ui.postDelayed(viewerMenuTick, 100)
    }

    // The phone's media volume, which the controls in the viewer step and show
    private fun phoneAudio() = getSystemService(Context.AUDIO_SERVICE) as android.media.AudioManager

    private fun volumeText(): String {
        val am = phoneAudio()
        val max = am.getStreamMaxVolume(android.media.AudioManager.STREAM_MUSIC)
        return "Volume ${am.getStreamVolume(android.media.AudioManager.STREAM_MUSIC) * 100 / max.coerceAtLeast(1)}%"
    }

    private fun stepVolume(by: Int) {
        val way = if (by > 0) android.media.AudioManager.ADJUST_RAISE else android.media.AudioManager.ADJUST_LOWER
        phoneAudio().adjustStreamVolume(android.media.AudioManager.STREAM_MUSIC, way, 0)
        renderer.menu.retitle(volumeText())
    }

    private fun showTransport() {
        val p = player ?: return
        val host = object : Transport.Host {
            override val counting get() = this@HiveSightActivity.counting && started.not()
            override val paused get() = this@HiveSightActivity.paused
            override val position get() = playPosition()
            override val duration get() = player?.duration ?: 0.0
            override val authorLoops get() = p.loops
            override fun togglePause() = togglePlayback()
            override fun seekTo(seconds: Double) = jumpTo(seconds)
            override fun restart() = restartAll()
            override fun addCountdown() = this@HiveSightActivity.addCountdown()
            override fun startNow() = this@HiveSightActivity.startNow()
            override fun loopOn() = flutterPrefs().getBoolean("flutter.hiveSightLoop", false)
            override fun setLoop(on: Boolean) {
                flutterPrefs().edit().putBoolean("flutter.hiveSightLoop", on).apply()
                loopGap = if (on) flutterPrefs().getLong("flutter.hiveSightLoopGap", 5).toInt() else 0
            }
            override fun exit() = leaveSession()
            override fun displaySettings() = showSettings()
            override fun closed() { hideSystemUi() }
        }
        transport = Transport(this, host).also { it.show() }
    }

    private fun addCountdown() {
        ui.removeCallbacks(startPlayer); ui.removeCallbacks(countdownTick)
        divider.visibility = android.view.View.VISIBLE
        countdownEnd = maxOf(countdownEnd, android.os.SystemClock.elapsedRealtime()) + 15_000L
        ui.post(countdownTick)
    }

    private fun startNow() {
        ui.removeCallbacks(startPlayer); ui.removeCallbacks(countdownTick)
        renderer.words.notice(null); divider.visibility = android.view.View.GONE
        ui.post(startPlayer)
    }

    private fun togglePlayback() {
        val p = player ?: return
        if (!started || p.ended) return
        if (!paused) {
            pausedAt = playPosition()
            paused = true
            p.stop()
            ui.removeCallbacks(restartRun)
            sounds?.release()
            stopToys("paused")
            Params.set("beats.on", false)
            pictures?.video(JSONObject().put("paused", true))
        } else {
            paused = false
            player = newPlayer(pausedAt).also { it.start() }
        }
    }

    /** Back to the entry point of the whole recording (a story's first scene), playing, from wherever it is or has ended. */
    private fun restartAll() {
        if (!started) return
        ui.removeCallbacks(restartRun); ui.removeCallbacks(endScreen)
        stopToys("restart")
        paused = false
        renderer.words.notice(null)
        restartRun.run()
    }

    /** Carries on from [seconds] (a new player there), paused or playing as it was. */
    private fun jumpTo(seconds: Double) {
        val old = player ?: return
        if (!started) return
        val at = seconds.coerceIn(0.0, old.duration)
        ui.removeCallbacks(restartRun); ui.removeCallbacks(endScreen)
        old.stop()
        sounds?.release()
        stopToys("seek")
        pictures?.take(JSONObject().put("kind", "black"), null)
        renderer.words.clear(null, 0f)
        Params.resetForPlayback()
        renderer.words.notice(null)
        val p = newPlayer(at, held = paused)
        player = p
        if (paused) pausedAt = at
        p.start()
        if (paused) ui.postDelayed({ if (paused) pictures?.video(JSONObject().put("paused", true)) }, 700)
    }

    private fun hideSystemUi() {
        window.insetsController?.let {
            it.hide(WindowInsets.Type.systemBars())
            it.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        @Suppress("DEPRECATION")
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
            View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_FULLSCREEN
    }

    /** The screen's mode at its highest refresh rate ([which] "highest"), or the nearest to 60 or 30 Hz. */
    private fun refreshMode(which: String): Int {
        @Suppress("DEPRECATION")
        val d = windowManager.defaultDisplay
        val cur = d.mode
        val modes = d.supportedModes
            .filter { it.physicalWidth == cur.physicalWidth && it.physicalHeight == cur.physicalHeight }
        val want = which.toFloatOrNull() ?: return modes.maxByOrNull { it.refreshRate }?.modeId ?: 0
        // The nearest rate, a higher one before a lower one at the same distance
        return modes.minWithOrNull(compareBy({ kotlin.math.abs(it.refreshRate - want) }, { -it.refreshRate }))?.modeId ?: 0
    }

    /** Newer Android versions gate LAN access behind a runtime permission. */
    private fun requestLocalNetworkIfNeeded() {
        val perm = LOCAL_NETWORK_PERMISSION
        val exists = runCatching { packageManager.getPermissionInfo(perm, 0) }.isSuccess
        if (exists && checkSelfPermission(perm) != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(perm), 1)
        }
    }

    private var phoneBrightness = 0.5f

    /** The Guide's screen brightness (fx.screen), or the phone's own level when it's 0. */
    private fun applyBrightness() {
        val v = Params.f("fx.screen")
        window.attributes = window.attributes.apply {
            screenBrightness = if (v <= 0.001f) phoneBrightness else v.coerceIn(0.02f, 1f)
        }
    }

    override fun onDestroy() {
        Params.onChange = null
        stopToys("closed")
        Quiet.restore(this)
        current = null
        super.onDestroy()
        if (ready) onClosed?.invoke()
    }

    companion object {
        /** Called when the view closes: MainActivity tells the app, which holds HiveMind voice while it's open. */
        @Volatile var onClosed: (() -> Unit)? = null

        /** The view's in front: other apps' notifications are held back (Quiet). */
        @Volatile var inFront = false

        /** The Guide's toy commands (base64 others.h bytes), for the app to give the unit. */
        @Volatile var onToys: ((String) -> Unit)? = null

        /** Toys must stop: [why] is left, ended, link or closed. The app stops them on the unit. */
        @Volatile var onToysStop: ((String) -> Unit)? = null

        /** What the app says the Guide may do with toys (JSON): kept, and sent whenever we connect. */
        @Volatile var toysState: String? = null
        @Volatile private var current: HiveSightActivity? = null

        /** Pauses the recording that is playing, if one is (the wearer pressed STOP). */
        fun pauseNow() {
            current?.let { a -> a.runOnUiThread { if (!a.paused) a.togglePlayback() } }
        }

        fun sendToysState(json: String) {
            toysState = json
            current?.takeIf { it::control.isInitialized }?.control?.sendToysState(json)
        }


        /** A recording's info text fades over this, and it begins this long after. */
        private const val INFO_FADE_MS = 1500L
        private const val START_AFTER_FADE_MS = 3000L

        /** The session, from the intent MainActivity starts this with; null if it isn't one. */
        fun sessionOf(i: android.content.Intent): Session? {
            val hosts = i.getStringArrayListExtra("hosts")?.filter { it.isNotBlank() } ?: return null
            val fp = i.getStringExtra("fingerprint") ?: return null
            val token = i.getStringExtra("token") ?: return null
            if (hosts.isEmpty() || fp.length != 64) return null
            return Session(
                hosts = hosts, port = i.getIntExtra("port", 0), fingerprint = fp, token = token,
                expiresMs = i.getLongExtra("expires", 0), guide = i.getStringExtra("guide") ?: "your Guide",
                key = i.getStringExtra("key") ?: "", sig = i.getStringExtra("sig") ?: "",
                lightPulse = i.getBooleanExtra("lightPulse", false), name = i.getStringExtra("name") ?: "",
            )
        }

        const val VIDEO_PORT = 5004
        const val AUDIO_PORT = 5006
        const val MEDIA_PORT = 5008
        private const val LOCAL_NETWORK_PERMISSION = "android.permission.ACCESS_LOCAL_NETWORK"
    }
}
