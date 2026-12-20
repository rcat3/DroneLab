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

1. **Playing and editing recordings and stories** (the editor, timeline, story map, Recordings manager, preview through `fvp`) is Dart and builds for Windows.  Done on branch `windows-app-hivesight`: the zip carries ffmpeg and ffprobe in an `ffmpeg` folder (`app/windows/CMakeLists.txt` downloads a pinned BtbN GPL build, checked by hash; GPL because the export scripts use libx264, and running it as a separate program leaves the app's license alone; `ffmpeg-notice.txt` and its `LICENSE.txt` ride along), and `lib/comm/media_tools.dart` finds them (else the `Path`).  Trim is now Dart (`hivesight_trim.dart`, no Python: the span and shift rules are ported from `trim.py`, checked against cases made by running it, `tools/hivesight-sender/tests/trim_cases.json`, `app/test/hivesight_trim_test.dart`; regenerate the cases if `trim.py`'s rules change).  The free-space check uses `GetDiskFreeSpaceExW`; the Guide's key-file `chmod` is skipped on Windows (the Guide isn't there, and the identity seed is in the secure store).  The way in is the status sheet (tap the top bar): a *HiveSight Recordings* button under *Open Setup* opens the Recordings manager and the editors, which only need `HiveSightGuide.of(comm)`, not a running sender.  File dialogs: `file_selector_windows`'s dialog froze the whole app for good on Windows 11 (no dialog ever showed, even on a fresh start with nothing played; cause not found), so `pickBigFiles` runs the system Open dialog in its own PowerShell (`windows_file_dialog.dart`).  The sound sheet, the sound save on a unit card, the screenshots save and the seal-test save go through the same helper (`openFileSafe`, `saveLocationSafe`); the Guide's own dialogs (choose files, folders, export) still use the plugin and are Linux-only. Trim was tried on the laptop from the manager (a 120 s video used from 60 s: 1.9 MB down to 217 KB, the cue moved, the cut starts at the keyframe).  **Not done: video export.**  `export.py` and `composite.py` need numpy, Pillow and torch (the compositing runs on the GPU), so the export button stays hidden on Windows until that is ported or a Python is bundled.  *Show in folder* uses `explorer` there, and the QR scan entries are hidden (`mobile_scanner` has no desktop plugin; a recording or invitation can still be opened from a link or file).
2. **Live Guide sessions** (`HiveSightGuide.supported`; Linux runs the Python sender, Windows the Dart one).  The Linux sender (`tools/hivesight-sender`, Python on GStreamer) stays as it is.  For Windows the sender is being rebuilt in the app, in Dart, in steps; nothing of Python or GStreamer is shipped.  Probe on the Dell laptop (2026-12-19): ffmpeg's `dshow` lists and opens the cameras, including the stereo UVC camera at 2560x720 MJPEG at a steady 30 fps; through a raw I420 pipe into libx264 (about 10x real time at that size) or Quick Sync (about 6x) it keeps up with the camera; `h264_mf` works with its default options only, nvenc and amf weren't there to try.  A camera that is dim can deliver 10 fps; the rawvideo muxer pads that to 30 by duplicating, so timing must come from capture times.  ffmpeg can't be told to make a keyframe on demand, so a joining Vessel waits for the next one (a 30-frame GOP: at most 1 s), unless the encoder is linked in later.
   - **Step 2, done** (`app/lib/comm/sender/`): `dart_sender.dart` serves the same two WebSocket protocols the Python sender does (the Guide page on 127.0.0.1 with the guide token; the Vessels on 8443 over TLS with the certificate made from the Guide's identity, the session token in their hello, the Vessel's signed identity passed on for the Guide page to check), so `hivesight_guide.dart` and the Vessels' phones don't know the difference.  It does settings, `set`/`set_many`/`ramp`, words, toys relay, sessions (open, end, expiry, kick, a restart that keeps the session), scenes and the Vessels' reports; any other command gets a notice (`The sender here can't do 'take' yet`) instead of silence.  The Guide's voice is the studio chain (`libdronelab_fx`, now built for Windows too, with RNNoise) fed by the `record` package's microphone, the display unit's microphone from the Guide page, or a test tone (`@tone`), out as L16 stereo RTP, 5 ms packets, payload type 97, to each Vessel's audio port (`rtp.dart`, `voice_out.dart`, `studio.dart`).  The settings tree and the voice presets are not copied by hand: `tools/hivesight-sender/export_defaults.py` writes `app/assets/hivesight/sender_defaults.json` from the Python's, and `tests/defaults_test.py` fails when it's out of date (run the script after changing `DEFAULT_STATE`, `VOICE_MIC_KEYS`, `SCENE_SECTIONS` or `presets.json`).  `app/test/hivesight_sender_test.dart` runs the sender on loopback with real Guide and Vessel clients (TLS with the pinned certificate, the hellos, state, settings, words, toys, kick, session end) and checks the RTP (needs `build_fx.sh` for the voice test).  It all runs in the main isolate: if the voice glitches while the screen is busy, move `VoiceOut` and the studio chain into an isolate.  Packets aren't DSCP-marked yet (Dart can't set it; `setsockopt` through FFI would).
   - **Picture, done** (`video_out.dart`, `h264_rtp.dart`, `video_mix.dart`, `camera.dart`, `stereo_calibration.dart`).  One 30 Hz clock on the main isolate picks the frame of the source on air and feeds one long-lived encoder (ffmpeg child: `h264_qsv` where the graphics chip has it, else libx264; `pickEncoder`), whose H.264 comes back as RTP to each Vessel's video port.  Sources are frame producers (`FrameSource`): the test pattern, colours, black, the built-in logo videos (`builtin\` beside the app), still images (`ImageFrames`: one ffmpeg decode held as the frame; zoom, x, y and fit aren't applied yet), video files (`media_player.dart`) and the stereo camera through ffmpeg's `dshow` (`CaptureAdapter`, one reader at a time, so `exclusive` sources release first; 2560x720 at 60 fps has about 1/4 s of delay, 30 fps about 2 s; `rtbufsize` 4M).  Cut, fade through black and dissolve are made by a small C mixer (`native/video_mix.c`, `dl_mix_blend`, in `dronelab_fx` on Windows only: without the library every change is a cut).  The camera's calibration is the Python sender's JSON in `<support dir>/hivesight/camera-calibration`, found by the USB id in the dshow name.  The encoder's rate buffer is a quarter second: a keyframe burst of 500 KB went out as hundreds of packets at once and the network held the picture up while the sound went on.  Packet pacing was tried and reverted (a 2 ms retry timer is not 2 ms on Windows).  The cue preview (`SourcePreview`, JPEG on binary 0x02) is redone only when what's next changes, after a quarter second's quiet.
   - **Video sound, music and the mixer, done** (`media_player.dart`, `media_mixer.dart`, `music_player.dart`).  A video is one ffmpeg: the picture on stdout, the sound 48 kHz stereo to a loopback TCP socket (a Dart child has only the one pipe); pausing and seeking respawn it at the new place and hold the picture meanwhile.  The video's sound and the music are mixed by `MediaMixer` (10 ms blocks, paced by a `Stopwatch` with catch-up: Windows timers are about 15 ms coarse) into the one L16 stream on the media port (payload type 98), with the level meter in the summary.  Each music track is an ffmpeg writing to its stdout with back-pressure; crossfades are the mixer's.  The music folder is listed in an isolate by a top-level function (a method's closure captured the sender's timers and failed as `unsendable`).  **media_dir**: the Guide chooses the media folder (default the user's Videos) and it is used for the pictures list and for file names; `capture` sets it.  Lessons: the main isolate runs the picture clock, so keep folder scans, decoding and big file work in ffmpeg or an isolate; check `_stopped` or a run counter after every `await Process.start`.
   - **Recording, done** (`recorder.dart`, `voice_recorder.dart`, `recording_session.dart`).  `Recorder` is `recorder.py` in Dart and writes the same timeline JSON (so the manager, the editors and the phones play a recording from either sender).  It hears the Guide's commands where `dart_sender.dart` dispatches them (`set`, `set_many`, `ramp`, words, toys, `media_seek`, music pause and seek), the picture changes (`_pictureOf`, the on-air source as a recording says it), the music player's plays and stops (`onEvent`) and the voice's first block.  Nothing is copied or re-encoded while recording: pictures, films and music are named by where they lie; only the Guide's processed voice becomes a file (`voice.opus`, one ffmpeg, 48 kbps).  When it stops, the files are hashed (`EditedMedia.fromFile`: off the main isolate), the videos are trimmed (`trimVideos`, ffmpeg) and the timeline goes to the Guide page, which names and signs it; `record_save` then writes the stored zip with `writeStoredZip`, streaming the media from where it lies.  **Not kept yet:** the camera and the test pattern come out as black (Linux writes a clip of the frames; here the idea is to re-mux the encoder's H.264 into an MP4 with `-c copy` while the camera is on air).
   - **Not yet:** the Guide API (tokens, scopes, limits, HTTP and WebSocket, drop and resume, the preview), camera controls, the firewall button.  Expect antivirus and firewall prompts for the Vessel port (8443): the zip has no installer to add a rule, and answering the prompt needs administrator rights.  If the phone drops with nothing in the sender log, check Windows didn't reclassify the network (a file dialog's network-discovery prompt can switch Wi-Fi to Private and change the firewall rules).
3. **The authoring MCP server and local agent** are developer tools and can stay Linux-only.

Order: finish the app (Bluetooth first), then editing and export with ffmpeg bundled, then the live Guide as a project of its own.

## Driving a Windows PC from Linux

Flutter can't build for Windows from Linux, so `tools/dl build win` copies the working tree to a
Windows PC over ssh and builds there; `tools/dl install win` restarts the app there. It is for the
edit-and-try loop on a real PC. Anyone building only for Windows should follow
[the build steps](../../app/windows/README.md) on the PC instead.

What it assumes, and the one-time setup on the PC:

- Windows 10 or 11 with the build tools from the README (Git, Visual Studio C++ workload, Flutter),
  a checkout at `C:\src\DroneLab` with `git submodule update --init third_party/miniaudio` run
  once, and Developer Mode on. `tar` is in Windows already.
- OpenSSH server running, with your Linux key in `C:\ProgramData\ssh\administrators_authorized_keys`
  (administrator account) or `%USERPROFILE%\.ssh\authorized_keys`. The remote shell is PowerShell.
  Log in with the plain `user@address` form: `PCNAME\user` is refused.
- A folder `C:\setup` for the copied tarball and the app's output, and a scheduled task, run as
  your user *only when logged on*, that starts the app. Windows doesn't show a GUI program started
  over ssh (it lands in session 0), so the restart goes through the task:

      C:\setup\run-app.cmd:
        @echo off
        cd /d C:\src\DroneLab\app\build\windows\x64\runner\Release
        dronelab.exe > C:\setup\app.out 2>&1

      schtasks /create /tn dl-run /tr C:\setup\run-app.cmd /sc once /st 00:00 /it

  Someone has to be signed in at the PC for the app to appear.
- Sleep off while on AC (`powercfg /change standby-timeout-ac 0`), or the PC drops the ssh session.

On Linux, set `DL_WIN_HOST=user@address` and `DL_WIN_KEY=~/.ssh/key`; `DL_WIN_DIR`,
`DL_WIN_FLUTTER`, `DL_WIN_TASK` and `DL_WIN_LOG` override the paths above. What the commands do:

- `build win` tars the tracked and new files of `app/` and `core/` (files deleted on Linux stay on
  the PC), copies and unpacks them, stops a running `dronelab.exe` (the build can't replace a
  running one), and runs `flutter build windows --release`. A rebuild takes about 80 s, a first one
  about 7 minutes. It isn't part of `build all`.
- `install win` stops the app if it's running, starts the `dl-run` task, and reports whether it's
  running; if not, it prints the end of `app.out`.
- `clean win` isn't supported: run `flutter clean` on the PC.

## Not done

The virtual unit for Windows (X11 to SDL, Winsock, no `eventfd`), pairing without a typed code, Wi-Fi join (`nmcli`), `--profile`.  The zip carries the Visual C++ runtime DLLs (the CI step found them and passed), and `firmware.yml` builds the Windows app for each release (untested until the next release).
