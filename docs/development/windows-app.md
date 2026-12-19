# The Windows app

What's been learned building the app for Windows (the `windows-app` branch), and what's still open.  The app is the same Flutter code as the Linux one; `app/windows/` is the runner, with the audio and voice-effect libraries built as DLLs (`dronelab_audio.dll`, `dronelab_fx.dll`).  `.github/workflows/windows.yml` builds a zip.

## What works

- It builds on a GitHub runner (Visual Studio 2022) and in a Windows 10 guest.  A guest needs the *Desktop development with C++* workload **and the ATL component** (the secure storage and notifications plugins include `atlstr.h`), Developer Mode (symbolic links for the plugins), Git and Flutter.
- Virtual units use loopback TCP, with the port and a token in `unit-N.ep` in `%LOCALAPPDATA%\DroneLab\units` (or `$XDG_RUNTIME_DIR/dronelab-units`).  There's no Windows build of the virtual unit yet.
- Pairing: Windows doesn't pair when the app first reads something encrypted, as Android does.  The unit asks for security the moment a phone connects, and Windows answers with its own pairing: a notification ("Add a device") to tap, then the code to type.  `windows_pairing.dart` only waits for that to finish (`isPaired`).  `UniversalBle.pair` was tried first and fails on Windows 10: it starts a second pairing that collides with the system's, which fails (status 19, "Failed") before the plugin's PIN window is ever asked for, and the link drops after about 2 s, over and over.  The unit has to be allowing it (Settings, Paired Phones, Pair a phone).  Windows 11 does the same: `UniversalBle.pair` returns "Failed" there too, while the system's own notification pairs it.
- Direct comms, voice and the Remote tab work over Bluetooth, slowly (below).

## Windows and the unit's Bluetooth

Both of these were in `hal_ble.c`, and Android never hit them.  NimBLE tells the unit a phone has connected only after the controller has read the phone's features, and by then Windows has already done things Android does later.

- **Feature read refused.**  Windows answers the controller's read of its features with 0x1A (unsupported remote feature), and NimBLE reports that as the connection's status.  The unit took it for a failed connection, so it never knew the phone was there, and the pairing code was made but not shown, as the screen only shows one while a phone is connected.  A connection with that status is now accepted if the handle is live.
- **MTU reset.**  Windows asks for its MTU at once, so it's agreed before the connect event, which put it back to 23.  Answers went out 17 bytes at a time.  The connect event now reads the current MTU.

## The link's speed: the adapter

In the Windows 10 guest the Remote screen took 20 s or more a piece and the link dropped.  The unit answers at once (the first piece at about 75 ms) and then the rest arrive about one notification every 43 ms, a steady 6 KB/s: the link, not the unit or the request.  The guest's adapter was a Broadcom BCM20702, Bluetooth 4.0, which has no longer link-layer packets and no 2M PHY, so each 249-byte notification goes as about ten small packets.  On a Windows 11 laptop with its own Intel adapter the Remote screen updates in about 4 s, as on Linux with a Bluetooth 5.4 adapter.  So use a 5.x adapter for any speed test.

The unit's `rcat_hal_ble_peer_responsive()` (15 ms interval, none skipped, while the app asks for things) came from the slow runs and is still in.  The app logs a board request that takes over a second, with when the first piece came, how many pieces and bytes (`board_link.dart`).

Open: after the first pairing the app showed the board as connected, but its requests never reached the unit (a stuck loading spinner, nothing in the unit's log) until the app was restarted.  The app now connects again when a Windows link has said nothing for 30 s (`_checkSilence` in `board_link.dart`); the failure hasn't come back since, so that's untested.

## Testing in a VirtualBox guest

- The guest has no D3D11, so Flutter can't make a surface.  Start the app with `FLUTTER_ENGINE_SWITCHES=1` and `FLUTTER_ENGINE_SWITCH_1=enable-software-rendering=true`.
- A USB Bluetooth adapter passed to the guest needs its Windows driver from Windows Update; the guest's Update API only works from a SYSTEM task, not over SSH.
- A GUI program started over SSH runs in session 0 and isn't seen: start it from a scheduled task that runs as the user, with *run only when logged on*.
- A Linux host's BlueZ reconnects to a unit it's bonded with, which then isn't there for the guest: `bluetoothctl remove` the unit after trying the Linux app.
- A unit's log is on its USB serial port, and shows only what happens while it's being read (`pyserial`, DTR on): `cat` shows nothing.

## HiveSight on Windows

Far more people have Windows than Linux, so the HiveSight side is worth getting there.  Three parts, of very different sizes:

1. **Playing and editing recordings and stories** (the editor, timeline, story map, Recordings manager, preview through `fvp`) is Dart and builds for Windows already.  What's left is small: the media helpers (`hivesight_media_probe.dart`, `hivesight_trim.dart`, `hivesight_export.dart`, `hivesight_recording_writer.dart`) run `python`, `ffmpeg`, `df` and `chmod`, so the zip needs an ffmpeg (and the trim and export scripts need a Python, or a port to Dart or C), and the free-space check and the key file's permissions need Windows versions.  *Show in folder* uses `explorer` there, and the QR scan entries are hidden (`mobile_scanner` has no desktop plugin; a recording or invitation can still be opened from a link or file).
2. **Live Guide sessions** (`HiveSightGuide.supported` is Linux-only on purpose) need the sender (`tools/hivesight-sender`, Python on GStreamer through PyGObject) on Windows.  Capture, the stereo rig, encoding, the switcher, the audio mix and the voice effects are all in it, and the sources are Linux's (`v4l2src`, `pulsesrc`).  Options: port it to Windows GStreamer with a bundled Python (one code base, much packaging; camera and microphone become `ksvideosrc` and `wasapi2src`, encoders differ, `libdronelab_fx` becomes a DLL, and the installer's `pkexec` goes); or move capture and encoding into the app or a native helper (more work, but nothing to install).  Expect antivirus and firewall prompts for the Vessel port (8443).
3. **The authoring MCP server and local agent** are developer tools and can stay Linux-only.

Order: finish the app (Bluetooth first), then editing and export with ffmpeg bundled, then the live Guide as a project of its own.

## Not done

The virtual unit for Windows (X11 to SDL, Winsock, no `eventfd`), pairing without a typed code, Wi-Fi join (`nmcli`), `--profile`, and a `tools/dl` target.  The zip carries the Visual C++ runtime DLLs, and `firmware.yml` builds the Windows app for each release (both untested until the next release).
