package io.github.rcat3.dronelab

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.wifi.WifiNetworkSuggestion
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.Settings
import android.view.KeyEvent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Headset buttons, for talking: the play/pause button on Bluetooth
 * headphones goes to the app with the active, playing media session. While
 * the comm channel's on, the app's playing (silence between voices, at
 * least), so it holds one, and passes each press to Dart on
 * "dronelab/media_buttons" as "press". The iPhone's equivalent would be
 * MPRemoteCommandCenter's togglePlayPauseCommand.
 */
class MainActivity : FlutterActivity() {
    /**
     * A controller's mapped buttons (the HiveSight setup) work the app's own screens too: they reach Flutter as the arrow
     * and select keys it already moves focus and presses with. Keys that type (letters, space) are left alone.
     */
    override fun onPostResume() {
        super.onPostResume()
        noFrame()
    }

    /** Android outlines whatever view takes focus from a controller (the whole screen, in yellow); the app draws its own. */
    private fun noFrame() {
        fun walk(v: android.view.View) {
            v.defaultFocusHighlightEnabled = false
            if (v is android.view.ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
        }
        walk(window.decorView)
    }

    private var backDown = false

    override fun dispatchKeyEvent(e: KeyEvent): Boolean {
        io.github.rcat3.dronelab.hivesight.Controls.stopKey(e)?.let { return it }
        val intent = io.github.rcat3.dronelab.hivesight.Controls.intentFor(e.keyCode)
        val to = when (intent) {
            null, io.github.rcat3.dronelab.hivesight.ButtonIntent.MENU, io.github.rcat3.dronelab.hivesight.ButtonIntent.RECENTER -> 0
            else -> io.github.rcat3.dronelab.hivesight.Controls.menuKey(intent)
        }
        if (to == 0 || e.isPrintingKey) return super.dispatchKeyEvent(e)
        if (e.action == KeyEvent.ACTION_DOWN) noFrame()
        if (e.action == KeyEvent.ACTION_DOWN && !io.github.rcat3.dronelab.hivesight.Controls.accept(intent!!, e)) return true
        if (intent == io.github.rcat3.dronelab.hivesight.ButtonIntent.BACK && to != e.keyCode) {
            // A real Back key the system handles itself; a mapped button goes the same way directly.
            if (e.action == KeyEvent.ACTION_DOWN) backDown = true
            else if (e.action == KeyEvent.ACTION_UP && backDown) { backDown = false; @Suppress("DEPRECATION") onBackPressed() }
            return true
        }
        if (to == e.keyCode) return super.dispatchKeyEvent(e)
        return super.dispatchKeyEvent(KeyEvent(e.downTime, e.eventTime, e.action, to, e.repeatCount))
    }

    private var session: MediaSession? = null
    private var channel: MethodChannel? = null
    private var dev: BroadcastReceiver? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        io.github.rcat3.dronelab.hivesight.Controls.attach(this)
        super.onCreate(savedInstanceState)
        requestLocalNetworkIfNeeded()
        receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    // A file sent to the app (the share panel, an attachment): copied to the cache in pieces, then handed to Dart
    // on "dronelab/incoming" once it's listening. The iPhone's equivalent would be a document type and
    // application(_:open:options:).
    private var incoming: MethodChannel? = null
    private var incomingReady = false
    private val incomingQueue = mutableListOf<Pair<String, Boolean>>()

    private fun receive(intent: Intent?) {
        val uri: android.net.Uri = when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, android.net.Uri::class.java)
            } else {
                @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
            }
            else -> null
        } ?: return
        intent?.action = null  // not again after a rotation
        Thread {
            val item = try {
                val name = contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                    ?.use { if (it.moveToFirst()) it.getString(0) else null }
                    ?.substringAfterLast('/')?.replace("..", "_")?.ifBlank { null } ?: "received.hivesight"
                val dir = java.io.File(cacheDir, "picked/${java.util.UUID.randomUUID()}").apply { mkdirs() }
                val out = java.io.File(dir, name)
                (contentResolver.openInputStream(uri) ?: throw java.io.IOException("The file can't be opened")).use { i ->
                    out.outputStream().use { o -> i.copyTo(o, 1 shl 20) }
                }
                Pair(out.path, true)
            } catch (e: Exception) {
                Pair(e.message ?: "unknown error", false)
            }
            runOnUiThread {
                if (incomingReady) deliver(item) else incomingQueue.add(item)
            }
        }.start()
    }

    private fun deliver(item: Pair<String, Boolean>) {
        incoming?.invokeMethod(if (item.second) "file" else "problem", item.first)
    }

    /**
     * Newer Android versions gate LAN access behind a runtime permission and
     * silently drop connections without it (the server on the home network
     * sat at "Connecting..." forever). A fresh install starts without it.
     */
    private fun requestLocalNetworkIfNeeded() {
        val perm = "android.permission.ACCESS_LOCAL_NETWORK"
        val exists = runCatching { packageManager.getPermissionInfo(perm, 0) }.isSuccess
        if (exists && checkSelfPermission(perm) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            requestPermissions(arrayOf(perm), 1)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Do Not Disturb left changed by a view the system killed
        if (Build.VERSION.SDK_INT >= 30 && !io.github.rcat3.dronelab.hivesight.HiveSightActivity.inFront) {
            io.github.rcat3.dronelab.hivesight.Quiet.restore(this)
        }
        // The wearer's STOP button for E-stim (Setup → E-stim), any key they've picked: tells Dart
        val controls = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/controls")
        io.github.rcat3.dronelab.hivesight.Controls.onStop = { down -> runOnUiThread { controls.invokeMethod("estimStop", down) } }
        val c = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/media_buttons")
        c.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> { startSession(); result.success(null) }
                "stop" -> { stopSession(); result.success(null) }
                else -> result.notImplemented()
            }
        }
        channel = c
        // Android's own settings for one of the app's notification channels:
        // its sound, pop-up, status bar and so on
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/notifications").setMethodCallHandler { call, result ->
            if (call.method == "channelSettings") {
                val id = call.argument<String>("id")
                val intent = if (id != null && Build.VERSION.SDK_INT >= 26) {
                    Intent(android.provider.Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                        .putExtra(android.provider.Settings.EXTRA_CHANNEL_ID, id)
                } else {
                    Intent(android.provider.Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                }
                intent.putExtra(android.provider.Settings.EXTRA_APP_PACKAGE, packageName)
                startActivity(intent)
                result.success(null)
            } else {
                result.notImplemented()
            }
        }
        // The developer options over adb (text_responder.dart's DevRemote):
        // only the shell can send it, as it needs DUMP, which apps can't have
        val devChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/dev")
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val pending = goAsync()
                devChannel.invokeMethod("command", intent.getStringExtra("c") ?: "", object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        pending.resultData = result as? String
                        pending.finish()
                    }
                    override fun error(code: String, message: String?, details: Any?) {
                        pending.resultData = "error: $message"
                        pending.finish()
                    }
                    override fun notImplemented() {
                        pending.resultData = "not ready"
                        pending.finish()
                    }
                })
            }
        }
        val filter = IntentFilter("io.github.rcat3.dronelab.DEV")
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(receiver, filter, android.Manifest.permission.DUMP, null, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(receiver, filter, android.Manifest.permission.DUMP, null)
        }
        dev = receiver
        // A Bluetooth headset's mic, for talking without a unit (phone_mic.dart):
        // "find" names the headset there is, "start" puts it in call mode,
        // as the place for the call's voice both ways, "stop" back to media.
        // Each answers the headset's name, or null for none.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/headset").setMethodCallHandler { call, result ->
            when (call.method) {
                "find" -> result.success(headset()?.let { it.productName?.toString() ?: "Headset" })
                "start" -> result.success(startHeadset())
                "stop" -> { stopHeadset(); result.success(null) }
                else -> result.notImplemented()
            }
        }
        // HiveSight: "open" starts the Vessel's full-screen view on a session
        // the app has checked (hivesight_button.dart), "supported" says
        // whether this Android can (it needs 11)
        val hiveChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/hivesight")
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onClosed = {
            runOnUiThread { hiveChannel.invokeMethod("closed", null) }
        }
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onToys = { v ->
            runOnUiThread { hiveChannel.invokeMethod("toys", v) }
        }
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onToysStop = { why ->
            runOnUiThread { hiveChannel.invokeMethod("toysStop", why) }
        }
        hiveChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                // Which controller buttons mean what (the view's own dialogs, shown from here)
                "controllerSetup" -> {
                    io.github.rcat3.dronelab.hivesight.ControlsDialog.show(this) {}
                    result.success(null)
                }
                "quietAccess" -> result.success(
                    Build.VERSION.SDK_INT >= 30 && io.github.rcat3.dronelab.hivesight.Quiet.hasAccess(this))
                "quietSettings" -> if (Build.VERSION.SDK_INT >= 30) {
                    startActivity(io.github.rcat3.dronelab.hivesight.Quiet.settingsIntent())
                    result.success(null)
                } else result.success(null)
                // The app's own page in Android's settings: to give the camera back after refusing it
                "appSettings" -> {
                    startActivity(
                        Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            android.net.Uri.parse("package:$packageName")))
                    result.success(null)
                }
                // What the app knows of the Vessel, for the {{variables}} in words: name, toys, toy_level
                "vars" -> {
                    runCatching { io.github.rcat3.dronelab.hivesight.Vars.setFromApp(org.json.JSONObject(call.arguments as? String ?: "{}")) }
                    result.success(null)
                }
                "toysState" -> {
                    io.github.rcat3.dronelab.hivesight.HiveSightActivity.sendToysState(call.arguments as? String ?: "{}")
                    result.success(null)
                }
                // Where a recording was left, in seconds (0: not part way), and forgetting it
                "resumePosition" -> result.success(
                    getSharedPreferences("hivesight", MODE_PRIVATE).getFloat("resume.${call.argument<String>("id")}", 0f).toDouble())
                "clearResume" -> {
                    getSharedPreferences("hivesight", MODE_PRIVATE).edit().remove("resume.${call.argument<String>("id")}").apply()
                    result.success(null)
                }
                // A recording, played in the view by itself (the timeline's file, staged by the app)
                "play" -> if (Build.VERSION.SDK_INT >= 30) {
                    val i = Intent(this, io.github.rcat3.dronelab.hivesight.HiveSightActivity::class.java)
                    i.putExtra("timeline", call.argument<String>("timeline"))
                    i.putExtra("story", call.argument<Boolean>("story") ?: false)
                    i.putExtra("title", call.argument<String>("title") ?: "")
                    i.putExtra("lightPulse", call.argument<Boolean>("lightPulse") ?: false)
                    i.putExtra("author", call.argument<String>("author") ?: "")
                    i.putExtra("name", call.argument<String>("name") ?: "")
                    i.putExtra("toys", call.argument<Boolean>("toys") ?: false)
                    i.putExtra("id", call.argument<String>("id") ?: "")
                    i.putExtra("from", call.argument<Double>("from") ?: 0.0)
                    i.putExtra("file", call.argument<String>("file"))
                    i.putExtra("media", call.argument<String>("media") ?: "{}")
                    i.putExtra("description", call.argument<String>("description") ?: "")
                    i.putExtra("length", call.argument<Int>("length") ?: 0)
                    i.putExtra("delay", call.argument<Int>("delay") ?: 0)
                    i.putExtra("loopGap", call.argument<Int>("loopGap") ?: 0)
                    startActivity(i)
                    result.success(null)
                } else {
                    result.error("unsupported", "HiveSight needs Android 11 or newer", null)
                }
                // The wearer's STOP: the recording that's playing pauses (the toys have been stopped by the app)
                "pauseNow" -> {
                    io.github.rcat3.dronelab.hivesight.HiveSightActivity.pauseNow()
                    result.success(null)
                }
                "supported" -> result.success(Build.VERSION.SDK_INT >= 30)
                "open" -> if (Build.VERSION.SDK_INT >= 30) {
                    val i = Intent(this, io.github.rcat3.dronelab.hivesight.HiveSightActivity::class.java)
                    i.putStringArrayListExtra("hosts", ArrayList(call.argument<List<String>>("hosts") ?: emptyList()))
                    i.putExtra("port", call.argument<Int>("port") ?: 0)
                    i.putExtra("expires", (call.argument<Number>("expires") ?: 0).toLong())
                    i.putExtra("lightPulse", call.argument<Boolean>("lightPulse") ?: false)
                    for (k in listOf("fingerprint", "token", "guide", "key", "sig", "name")) {
                        i.putExtra(k, call.argument<String>(k))
                    }
                    startActivity(i)
                    result.success(null)
                } else {
                    result.error("unsupported", "HiveSight needs Android 11 or newer", null)
                }
                else -> result.notImplemented()
            }
        }
        incoming = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/incoming").also { ch ->
            ch.setMethodCallHandler { call, result ->
                if (call.method == "ready") {
                    incomingReady = true
                    incomingQueue.forEach { deliver(it) }
                    incomingQueue.clear()
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        }
        // The phone, for the About page
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/device").setMethodCallHandler { call, result ->
            if (call.method == "info") {
                result.success(mapOf(
                    "release" to Build.VERSION.RELEASE,
                    "sdk" to Build.VERSION.SDK_INT,
                    "manufacturer" to Build.MANUFACTURER,
                    "model" to Build.MODEL,
                ))
            } else if (call.method == "saveDownload") {
                // A file into the Downloads folder, where the owner can find it. Android 10 and later; before that, null
                if (Build.VERSION.SDK_INT < 29) {
                    result.success(null)
                } else {
                    try {
                        val name = call.argument<String>("name")!!
                        val bytes = call.argument<ByteArray>("bytes")!!
                        val values = ContentValues().apply {
                            put(MediaStore.Downloads.DISPLAY_NAME, name)
                            put(MediaStore.Downloads.MIME_TYPE, call.argument<String>("mime") ?: "application/octet-stream")
                            put(MediaStore.Downloads.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS)
                        }
                        val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                        if (uri == null) {
                            result.error("save", "Couldn't make the file", null)
                        } else {
                            contentResolver.openOutputStream(uri)?.use { it.write(bytes) }
                            result.success("Downloads/$name")
                        }
                    } catch (e: Exception) {
                        result.error("save", e.message, null)
                    }
                }
            } else {
                result.notImplemented()
            }
        }
        // Files to import, copied to the cache in pieces: the file_selector plugin reads the whole file into
        // memory, which fails for recordings of a few hundred MB
        pickChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/pick")
        pickChannel!!.setMethodCallHandler { call, result ->
            if (call.method == "files") {
                if (pickResult != null) {
                    result.error("busy", "Already picking a file", null)
                } else {
                    pickResult = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                        .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, call.argument<Boolean>("multiple") == true)
                    @Suppress("DEPRECATION")
                    startActivityForResult(intent, PICK_FILE)
                }
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dronelab/wifi").setMethodCallHandler { call, result ->
            if (call.method == "join") {
                try {
                    joinWifi(call.argument<String>("ssid") ?: "", call.argument<String>("password") ?: "")
                    result.success(true)
                } catch (e: Exception) {
                    result.error("join", e.message, null)
                }
            } else {
                result.notImplemented()
            }
        }
    }

    /**
     * Join the unit's WiFi hotspot remote on this phone. From Android 11, the
     * system's own "save this network?" dialog, then its WiFi panel, where
     * the phone connects to it; before that, WiFi settings, with the
     * password on the clipboard to paste. The iPhone's equivalent would be
     * NEHotspotConfiguration.
     */
    private fun joinWifi(ssid: String, password: String) {
        if (Build.VERSION.SDK_INT >= 30) {
            val network = WifiNetworkSuggestion.Builder().setSsid(ssid).setWpa2Passphrase(password).build()
            val intent = Intent(Settings.ACTION_WIFI_ADD_NETWORKS)
                .putParcelableArrayListExtra(Settings.EXTRA_WIFI_NETWORK_LIST, arrayListOf(network))
            @Suppress("DEPRECATION")
            startActivityForResult(intent, ADD_WIFI)
        } else {
            val clipboard = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            clipboard.setPrimaryClip(ClipData.newPlainText("WiFi password", password))
            startActivity(Intent(Settings.ACTION_WIFI_SETTINGS))
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == PICK_FILE) {
            val done = pickResult ?: return
            pickResult = null
            val uris = data?.clipData?.let { c -> (0 until c.itemCount).map { c.getItemAt(it).uri } }
                ?: listOfNotNull(data?.data)
            if (resultCode != RESULT_OK || uris.isEmpty()) {
                done.success(emptyList<String>())
                return
            }
            Thread {
                try {
                    val paths = uris.map { uri ->
                        val name = contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.DISPLAY_NAME), null, null, null)
                            ?.use { if (it.moveToFirst()) it.getString(0) else null }
                            ?.substringAfterLast('/')?.replace("..", "_")?.ifBlank { null } ?: "picked"
                        val total = contentResolver.query(uri, arrayOf(android.provider.OpenableColumns.SIZE), null, null, null)
                            ?.use { if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else -1L } ?: -1L
                        val dir = java.io.File(cacheDir, "picked/${java.util.UUID.randomUUID()}").apply { mkdirs() }
                        val out = java.io.File(dir, name)
                        // Tell Dart how far the copy has got (it can be gigabytes), about every 100 ms
                        var done = 0L
                        var told = 0L
                        fun tell(force: Boolean) {
                            val now = System.currentTimeMillis()
                            if (!force && now - told < 100) return
                            told = now
                            runOnUiThread { pickChannel?.invokeMethod("progress", mapOf("name" to name, "done" to done, "total" to total)) }
                        }
                        tell(true)
                        (contentResolver.openInputStream(uri) ?: throw java.io.IOException("The file can't be opened")).use { i ->
                            out.outputStream().use { o ->
                                val buf = ByteArray(1 shl 20)
                                while (true) {
                                    val n = i.read(buf)
                                    if (n < 0) break
                                    o.write(buf, 0, n)
                                    done += n
                                    tell(false)
                                }
                            }
                        }
                        out.path
                    }
                    runOnUiThread { done.success(paths) }
                } catch (e: Exception) {
                    runOnUiThread { done.error("pick", e.message, null) }
                }
            }.start()
            return
        }
        // Saved: the WiFi panel, to connect to it now
        if (requestCode == ADD_WIFI && resultCode == RESULT_OK && Build.VERSION.SDK_INT >= 29) {
            startActivity(Intent(Settings.Panel.ACTION_WIFI))
        }
    }

    private var pickResult: MethodChannel.Result? = null
    private var pickChannel: MethodChannel? = null

    private fun press(keyCode: Int) {
        channel?.invokeMethod("press", keyCode)
    }

    private val audio by lazy { getSystemService(Context.AUDIO_SERVICE) as AudioManager }
    private var headsetOn = false

    private fun isHeadset(d: AudioDeviceInfo) =
        d.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            (Build.VERSION.SDK_INT >= 31 && d.type == AudioDeviceInfo.TYPE_BLE_HEADSET)

    /** The Bluetooth headset to talk through, if there's one. */
    private fun headset(): AudioDeviceInfo? =
        if (Build.VERSION.SDK_INT >= 31) {
            audio.availableCommunicationDevices.firstOrNull { isHeadset(it) }
        } else {
            audio.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull { isHeadset(it) }
        }

    private fun startHeadset(): String? {
        val d = headset() ?: return null
        audio.mode = AudioManager.MODE_IN_COMMUNICATION
        if (Build.VERSION.SDK_INT >= 31) {
            if (!audio.setCommunicationDevice(d)) {
                audio.mode = AudioManager.MODE_NORMAL
                return null
            }
        } else {
            @Suppress("DEPRECATION")
            audio.startBluetoothSco()
            @Suppress("DEPRECATION")
            audio.isBluetoothScoOn = true
        }
        headsetOn = true
        return d.productName?.toString() ?: "Headset"
    }

    private fun stopHeadset() {
        if (!headsetOn) return
        headsetOn = false
        if (Build.VERSION.SDK_INT >= 31) {
            audio.clearCommunicationDevice()
        } else {
            @Suppress("DEPRECATION")
            audio.isBluetoothScoOn = false
            @Suppress("DEPRECATION")
            audio.stopBluetoothSco()
        }
        audio.mode = AudioManager.MODE_NORMAL
    }

    private fun startSession() {
        if (session != null) return
        val s = MediaSession(this, "DroneLab comm channel")
        s.setCallback(object : MediaSession.Callback() {
            override fun onMediaButtonEvent(intent: Intent): Boolean {
                val event: KeyEvent? = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT, KeyEvent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT)
                }
                when (event?.keyCode) {
                    KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK,
                    KeyEvent.KEYCODE_MEDIA_PLAY, KeyEvent.KEYCODE_MEDIA_PAUSE -> {
                        // Once per press: headphones send the press and the
                        // release together, so there's no holding
                        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                            press(event.keyCode)
                        }
                        return true
                    }
                }
                return super.onMediaButtonEvent(intent)
            }

            // Some phones skip the key event and go straight to these
            override fun onPlay() = press(KeyEvent.KEYCODE_MEDIA_PLAY)
            override fun onPause() = press(KeyEvent.KEYCODE_MEDIA_PAUSE)
        })
        s.setPlaybackState(
            PlaybackState.Builder()
                .setActions(PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE)
                .setState(PlaybackState.STATE_PLAYING, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 1f)
                .build()
        )
        s.isActive = true
        session = s
    }

    private fun stopSession() {
        session?.isActive = false
        session?.release()
        session = null
    }

    override fun onDestroy() {
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onClosed = null
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onToys = null
        io.github.rcat3.dronelab.hivesight.HiveSightActivity.onToysStop = null
        stopHeadset()
        stopSession()
        dev?.let { unregisterReceiver(it) }
        dev = null
        super.onDestroy()
    }

    companion object {
        private const val ADD_WIFI = 4711
        private const val PICK_FILE = 4712
    }
}
