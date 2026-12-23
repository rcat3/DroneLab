# HiveSight recordings (.hivesight)

A recording is a HiveSight experience the Vessel plays by itself: no Guide,
no network. This page is the format and where the code is.

## The file

A zip with nothing compressed (media is compressed already, and a stored
file can be played where it lies; zip64 for big ones):

| entry | what |
|---|---|
| `manifest.json` | format, id, title, description, author (`key` hex, `name`), created, `origin` (hand, live, script), `length_s`, `features`, and `files`: size, SHA-256 and kind of every other entry |
| `manifest.sig` | the author's Ed25519 signature, hex, over `"dronelab-hivesight-recording-v1\0"` + the exact bytes of `manifest.json` |
| `timeline.json` | `{"format": 1, "start": {...}, "events": [...]}` |
| `media/...` | the videos and pictures the timeline points at, stored as they were (a video plays from where it lies in the zip) |

The signature covers the manifest's bytes as stored, so nothing is
canonicalized; the hashes in it tie every other file to it. The Vessel checks
the signature and the timeline's hash each time it opens one, and every
file's hash once, at import.

`features` is what the Vessel lists before playing: `words`, `light_pulse`
(and later `toys`, `estim`, `voice`, `video`).  `estim` is a feature of its own: an E-stim cue adds `estim` and not `toys`, so the player can ask about the box separately. A recording that sets `photic.on` has
`light_pulse`.

`requires` (optional, absent means nothing) lists what a player must be able to do to play the
recording as its author meant, as opposed to `features`, which is what the person is told it uses. A player
skips cue types it doesn't know, so a recording whose cues change how it plays (branching on inputs, say)
names that here, and an app that doesn't list it in `Recording.supportedRequires` refuses to open it with
"update the app". The writers set `["variables"]` when a `words` or `words_append` text has `{{`.

Variables in words (`{{name}}`, `{{toys[0]}}`, `{{date:%A}}`; a name in capitals, `{{NAME}}`, gives the result, and its fallback, in capitals) are filled in by the player, on the Vessel's phone,
and again about four times a second while the phrase shows: hivesight/Vars.kt (`Cue.raw` is the Guide's text,
`Cue.text` what it says now; an append joins raws). The app tells the view what it knows with the `vars`
channel call (name, connected toy names, toy level: `VesselFacts`), and the intent has the title, author and
length. hivesight_vars.dart is the same grammar for the Guide's preview, with made-up values; keep the two,
and their tests, in step.

`description` is the creator's note (up to 2000 characters). The Vessel shows
it in the consent dialog and, in the headset, with a countdown before it
plays. How long that wait is, is a setting on the phone (HiveSight →
Settings, 30 seconds to begin with): the info shows on both eyes' halves, then
fades, and the recording starts a few seconds later.

## The timeline

`start` is a `{"section": {"key": value}}` state applied before the first
event. `events` are sorted by `t` (seconds):

- `set {path, value}`: a setting, at once.
- `ramp {path, to, s}`: a number glides to `to` over `s` seconds.
- `words`, `words_append`, `words_clear`: the Guide's wire messages, as the
  Guide page sends them (`layer`, `text`, `fade`...), plus `t`.
- `picture {source, transition}`: what's on the picture, the way the sender's switcher
  has it. `source` is `{kind: black}`, `{kind: color, rgb}`, `{kind: image, file, layout}`
  or `{kind: file, file, layout, from_s, loop}`, where `file` is a `media/...` entry and
  `layout` is mono, sbs, hsbs, tb or htb. `transition` is `{effect: cut|fade|dissolve, s}`:
  a fade goes out through black and in again, in `s` seconds in all; a dissolve shows the new
  picture over the old one in `s` seconds, with no dip (see "Dissolve" below). A recording starts on black until its first `picture`.
- `audio {track, file, from_s, gain, fade_s}`: starts a sound file from `media/` (Ogg Opus, or
  anything Android decodes). `track` is `voice` (the Guide's processed voice, kept as one file
  from when the first of it came; it follows `mix.voice_vol` and the pan) or `music` (one at a
  time: a new one fades in over `fade_s` as the last fades out; `gain` is its own level, and it
  follows `mix.media_vol`). `audio_stop {track: music, fade_s}` fades the music out.
  A video's own sound plays with the video, from its file.
- `video {paused | seek}`: the video on the picture is held or let go (`paused`), or moved to
  a place in it (`seek`, seconds). `audio_ctl {track: music, paused | seek}` does the same
  for the music. A recording that starts with the video already playing has its `from_s` set
  to where it had got to.
- `toys {v}`: an others.h Vibe command (set, pattern part or stop), base64, exactly as
  the Guide sent it. The Vessel gives it to its app, which plays it on the unit as its own
  under its Vibe permissions, with the unit's lease (the same as in a live session). A
  recording is for one Vessel: the toys of the first Vessel driven while recording are kept.
  The player asks first ("Use my toys", off to begin with), needs Vibe not off and "Ignore
  toys" off, and checking it allows the author on Vibe. Whatever's playing stops at the end
  and when the viewer is left.
- `toys {v}` with `v` starting 0x51 (set: levelA, levelB, MK-312 preset, effect; 5 bytes, levels 0 to 100) or 0x50
  (stop, 1 byte) drives the wearer's E-stim box. The sender validates the lengths and levels
  (`recording.is_estim_cue`), `authoring.estim_command` makes them from `estim {a,b,preset,effect}` and
  `estim_stop: true`, and `toys_left_on` warns if one is left running at the end. Dart has `isEstimCue`,
  `ToyKind.estim`, and the same checks. A Vibe stop (0x40) stops only the vibrating toys; 0x50 stops only the box.
  The player's "Use my toys" grants Vibe only if the recording uses Vibe, and never the E-stim list: the play dialog
  has its own E-stim line (`joinEstimLine`), and `VesselToys(estim: true)` applies the same permission as a live
  Guide. Kotlin `Player` keeps the box's 6 s phone-side lease up by re-sending the playing 0x51 every 2 s
  (`estimHold`, `estimTick`), `catchUp` skips 0x5x so a seek, resume or jump never restarts the box, and a cut jump
  sends a zero set first. While the wearer's STOP stands (`viewStopped`) no cue plays, and the STOP pauses the
  player (`CommController.wearerStops` -> `pauseNow`). The fixture is `estim.hivesight` in `make_test_recordings.py`.
- `end`: the recording is over: the view fades to black and shows "End of Recording".

A still picture's cue can carry `motion: {"from": {zoom, x, y}, "to": {zoom, x, y}}`: how it is framed when it appears and when
it goes (zoom 0.2 to 4, x and y -1 to 1; a missing value is at rest: 1, 0, 0). The Vessel doesn't read it. The writers make it
into `set` and `ramp` cues of `image.zoom`, `image.x` and `image.y` right after the picture's cue, tagged `"mg": true`, lasting as long
as the picture shows, and the Guide's editor drops the tagged cues when it opens a file and makes them again from `motion`
(hivesight_clips.dart `_motion`, tools/hivesight-sender/effects.py `motion_cues`). Effects on the editor's Effects track are
written the same way: `set` and `ramp` cues tagged `fxg`, the first carrying the whole clip as `fxclip`. Both are only for the
editor; any player just follows the `set` and `ramp` cues.

`on_end` (beside `start` and `events`, optional) is what the player does when it gets there: `stop`
(the default: the above) or `loop`, which begins again at once, with no fade and no "End of Recording",
so the author makes the join (end on the look and picture it starts with). Each time round, the settings
go back to their defaults and the `start` state is applied again, the picture goes to black, the words
and the voice and music are cleared, and the cues run from 0 (hivesight/HiveSightActivity.kt, `restartRun`;
`Player.loops`). Toys aren't stopped by the restart: end the recording with its own `toys {stop}` if they
shouldn't run into the next round. A player that doesn't know `on_end` just stops, so it isn't in `requires`.
The Guide's editor writes it from the save box ("When it ends") and the recordings manager's
"Title, description and ending"; the authoring server's `new_draft` and `set_info` take `on_end`.

A recording that stops can also be looped by the person playing it, from HiveSight → Settings → *When a
recording ends* → Loop, with a gap (2 to 60 s, 5 to begin with): at the end it fades out as it does for a
stop, waits the gap and begins again, with the same restart as above. The phone's choice reaches the view as
the `loopGap` extra (0: wait); a recording that loops by its author ignores it.

A recording can only set the sections `mix`, `beats`, `fx`, `spiral`, `photic`,
`image` (the still's `zoom`, `x`, `y` and `fit`: placed in the eye's frame the way the
Guide's sender does) and `color` (`rgb`, for a color on the picture). The lens calibration (`view.*`), the stream and the preview are
the Vessel's own, and are ignored. Playback starts from the defaults for
those sections. The light pulse needs the Vessel's consent (a dialog before
playing, and "Ignore light pulses" off in Permissions) and keeps the same
limits as in a live session.

## Where the code is

- Writing and checking: `tools/hivesight-sender/recording.py`; test
  recordings: `make_test_recordings.py OUT_DIR` (signed by a fixed "Test
  Author" key).
- The app: `app/lib/comm/hivesight_recording.dart` (zip reader, signature,
  import), `app/lib/ui/hivesight_recordings_page.dart` (list, import, the
  consent dialog). Imports are copied to the app's documents folder.
- The view: `Player.kt` is the clock; `HiveSightActivity` runs in a player
  mode when started with a timeline (no sockets, no decoder), and
  `StereoRenderer` has a `blank` mode that draws everything on black.
  Leaving (from the long-press menu, or the app going to the background) ends the
  recording for good.

## Recording from a live session

The Record button in the Guide's top bar starts the sender's recorder
(`tools/hivesight-sender/recorder.py`), a tap on the cue dispatcher: it keeps
the settings and words that were set, with their times, thinned to about ten
values a second per setting (the last always kept), and starts with what was
set and showing at that moment. On Stop the sender hands the timeline to the
Guide page, which asks for a title and description, signs with the Guide's
key (`hivesight_recording_writer.dart`) and writes the file, by default in
`~/Documents/HiveSight`. Ending the session stops a recording too.

Whatever is put on the picture is recorded as a `picture` cue, taking the
switcher's effect and time as they were then, and the file it came from
(a video, a still, a built-in logo video) is copied into `media/` when the
recording is kept: the sender writes the zip, streaming the files, once the
Guide page has signed a manifest that lists their hashes. A color or black
is just a cue. The camera (and the test pattern) is kept while it's on the
picture, as an MP4 of what the Vessels see (`clipwriter.py`, both eyes side by side,
x264 at 6 Mbit/s), a new clip each time it's taken, and the picture cue points at it.

A video is copied whole, so a few seconds of a long video would cost all of it. When Record stops,
the sender also makes a copy of each video cut down to the part the cues use (`trim.py`: `spans` works the
used part out from the picture cues, pauses, seeks and the time a fade or dissolve keeps the old one on, plus
a margin; `ffmpeg -c copy` cuts from the keyframe before it, so nothing is re-encoded; `shift` moves
`from_s` and seeks back by where the copy starts). A looping video, one the sound cues also use, and one
that's mostly used are left whole. `recorded` then carries `trimmed {timeline, media}` beside the whole
`media`, and the save dialog offers both ("Keep only the part used" is the default); `record_save` takes
`trim` to say which, and the Guide page signs whichever it chose. A trimmed video can't be made longer in
the editor afterwards: that is the choice made when it's saved. The copies are made in a temporary folder
that goes at the next recording.

While it does that the sender sends `recording_prep {text, done, of}` (checking the files by bytes, cutting
videos by count) and the Guide page shows "Getting the recording ready" with a bar until `recorded` comes.

A recording already made can be trimmed the same way: `trim.py JOB.json` is also a command (the job is the
timeline and each video's `[path, offset, size]`; a video inside another recording's zip is read in place
through ffmpeg's `subfile` protocol), run by `comm/hivesight_trim.dart`, which hashes the cut copies. The
editor's save and the manager's Trim both use it, and both ask whether to save as a new file or over the
original (over only for the Guide's own recordings: saving signs with its key).

Sound is recorded too: the music player's tracks (with the crossfade and
level they had) are copied in as files, and the Guide's processed voice is
encoded to Ogg Opus (about 20 MB an hour, `voicerec.py`) from the first of it
heard after Record. A video's own sound is in its file and plays with it.
The Guide's voice is recorded as it goes to the Vessels, so mute and the
effects are in it. If a
script or API client did any of it, the manifest's `origin` is `script`.

## Carrying on

Leaving a recording part way keeps where it was (in the app, until it's played to its end).
The next time it's played the app offers "Start again" or "Carry on from m:ss". Carrying on
brings the state up to date first: the settings (a ramp part way through carries on),
the words showing, the picture (a video from the right place in it), the music and the voice
(from the right place in their files) and the toys' last command, then runs on from there.

## Sharing by a QR code

A code is just a link to the `.hivesight` file (`comm/hivesight_share.dart`): https to anywhere, or
plain http to an address on the local network. Two ways to make one:

- **From this phone**: Recordings → Share with a code. `RecordingShare` serves that one file over the
  Wi-Fi (a random port and a random 128-bit token in the path, GET and HEAD, single `Range` requests)
  for as long as the dialog is open. Nothing else is reachable.
- **From a link**: Recordings → Make a code from a link. The file is hosted anywhere that sends a
  link straight to it and answers range requests.

The scanning side (HiveSight → Get a recording from a code) looks before it downloads: a zip keeps its
list of files at the end, so `Recording.fromSource` reads the end of the file, the manifest, its
signature and the timeline over range requests (`HttpBytes`, about six small requests, none of the
media) and checks the signature and the timeline's hash. The person sees who made it, how long, how big
and what it uses, and says Download or not. A server that can't answer ranges can still be downloaded
from after a warning. The share streams with `addStream` (no flush of every chunk, nothing piled up in memory) and the download
writes the same way, telling the dialog a few times a second; the check of every hash comes after it and the
dialog says so. The download streams into a `.part` file in the recordings folder, then
`Recording.importDownloaded` checks every hash and moves it in (or deletes it). So a link can't make
anything play: playing is still the usual consent. `test/hivesight_share_test.dart` runs a share and a
download in-process, including ranges, altered files and servers with no ranges.

## The recordings manager

The pencil menu's "My recordings…" (`ui/guide/recordings_manager.dart`) lists the `.hivesight` files in the
recordings folder (title, length, size, date, who made it, what it uses; one that can't be read says why).
Each has: open in the editor, share with a code, title and description, trim videos, show in the folder,
delete. Changing the title or description writes the recording again (`writeEditedRecording`, keeping its
media, origin and creation time) and signs it with the Guide's key, so it's only for the Guide's own
recordings; the id in the manifest follows the title, so the Vessels see a changed recording as a new one.

## The timeline editor

In the desktop Guide, the pencil button in the top bar opens a recording (`lib/ui/guide/timeline_editor.dart`).
It is laid out like a video editor: the media panel (files, and cue templates to drag) at the upper left, the preview
with its transport (play, skip, frame step, start and end) at the upper right, the inspector for the selected clip
beside them, and the timeline across the bottom with a ruler, a playhead and labeled tracks. Entering the Guide grows
the window to fit (`lib/ui/desktop_window.dart`, a method channel on Linux's `my_application.cc`) and leaving puts it back.

**Clips, not cues.** The file still holds only the cue list; the editor works on a clip model
(`lib/comm/hivesight_clips.dart`, tested in `test/hivesight_clips_test.dart`) made from the cues when a recording is
opened (`ClipDoc.fromTimeline`) and flattened back when it is kept (`toTimeline`). Neither the file format nor the
Vessel's player changed. The rules that make a clip out of cues:
- Pictures are stacked tracks; a lower-numbered track wins, and the track below resumes (its `from_s` adjusted by
  `playState`) when the one above ends. A gap is black. Two pictures that overlap on one track are a transition (cut,
  fade or dissolve): the overlap is the transition's length (`transitionAt`, `setTransition`).
- Words are one track per layer. Music overlapping music is a crossfade. Voice is a track of its own (it can't be
  ended: the format has no voice stop).
- Toys: each channel's owner is the last cue to start it; fades in and out are stepped levels. Fades are only made for
  plain levels, not patterns.
- Effects (spiral, binaural beats, light pulse, screen look, dim, volume and pan, zoom; the tables are in
  `lib/comm/hivesight_effects.dart`) are clips that write `set` and `ramp` cues: the settings are set when the clip
  starts (glided in over its fade in) and put back to their defaults when it ends. Those cues carry two extra keys the
  player ignores: `fxg` (a group id) and, on the first, `fxclip` (the clip as JSON), so reopening a recording finds the
  effect clip again instead of showing a heap of settings. Settings without such tags stay as "Anything else" clips.
- The recording's end follows the content (`ClipDoc.length`, an automatic end unless one was placed; an `end` cue is
  always written).

The round trip is tested by comparing `previewAt` at sampled times before and after.

Editing: drag a clip to move it, its edges to resize, (Shift/Ctrl or a box to select several; they move, cut, duplicate
and delete together), split at the playhead, markers (kept for the session only), drag files and cues in from the media
panel, undo and redo. Frame step uses the video's frame rate (ffprobe). The source monitor takes over the preview to play
a media file with in and out marks (`[` and `]`); dragging from it adds the marked part. Thumbnails, waveforms (a real dB
scale) and durations come from ffmpeg and ffprobe (`lib/comm/hivesight_media_probe.dart`; two jobs at once).

Saving writes a new recording signed by the Guide's key (`writeEditedRecording`): the timeline is the edited one, and
the media files its cues still use are copied from the original by streaming, never held in memory (`writeStoredZip`:
stored, zip64 past 4 GB, written under a `.part` name and renamed; Python's zipfile reads it in
`test/hivesight_edit_test.dart`). Media no cue points at is left out. The edited recording is the editor's, not the
first author's. The older cue-level model is still `TimelineDoc` (`lib/comm/hivesight_timeline.dart`), which also makes
the checks the sender makes.

**The preview** is `PreviewView` (`lib/ui/guide/timeline_preview.dart`), working from `previewAt`
(`lib/comm/hivesight_preview_state.dart`), which works out the state at any moment from the cues the way the Vessel's
player does. It shows one eye (the left): a picture's layout (mono, side by side, half side by side, top and bottom) is
cropped by `EyeBox` (`lib/ui/guide/eye_box.dart`) everywhere the picture appears, so the preview, the source monitor and
the thumbnails agree. Videos are played by `VideoPane` (`fvp`/libmdk), music and voice by `SoundBank`, both held in place
by `needsSeek`: the library reports its position only about twice a second, so they are re-seeked only when the playhead
jumps (more than 0.3 s) or the player has really drifted (more than 1.5 s), by comparing with the position the sound
should have from where it was last placed and a stopwatch. Comparing the stale reported position with the timeline made
every steady tone cut in and out.

Binaural beats and the terminal's typing sounds are made up for the preview (`lib/comm/hivesight_synth.dart`, tested in
`test/hivesight_synth_test.dart`): a 12 kHz stereo WAV rendered on an isolate (`renderInBackground`, a top-level function:
a closure from a State method would capture the widget and can't be sent) from `previewAt` sampled every 0.25 s, played
while the timeline plays. Tones use phase accumulators; pink and white noise are band noise spun at the carrier (right
ear shifted up by the beat) with a loudness control, not a set of sine tones, which sounded like a chord. Capped at 15
minutes. They are approximations: the Vessel makes the real sound, and the preview says so under the picture. Not
previewed: motion and distortion of words, the light pulse (never flashed), toys (listed, not played), panning and the
Vessel's voice effects.

Tests for the page (`test/hivesight_editor_widget_test.dart`) use a fake Guide and `VideoPane.enabled = false` (no libmdk
in the test environment; `SoundBank` respects it too).

A recording can also be made from nothing (the pencil menu, "Make a new recording"): it starts on black with an
end at 10 seconds. "Pictures, videos and sound…" and the media panel add files from disk (a picture, a video or sound the
phone plays, found by its extension: `mediaKindOf`); each is hashed as it is added (`EditedMedia.fromFile`: the system's `sha256sum`/`shasum`/`certutil` with a Dart fallback, the CRC-32 in an isolate, results cached by path+size+mtime in `media-hashes.json` in the support folder) and goes in
under `media/<name>`. Files no cue uses are left out when it is saved. "Built-in logo…" adds one of the sender's built-in
videos (the logos, from `hivesight-sender/builtin`) as a looping picture, the way a recording made live keeps them.

Toys clips are made as a channel list (`ToyCue`, `lib/comm/hivesight_toy_cue.dart`, tested): a 0 to 20 level for each of
V1 to V6, and optionally one of the built-in patterns with its speed, or one from the app's pattern library (favorites
first). A custom pattern is a set by hash (`ToyCue.hash`) with the pattern's parts (0x45 cues, `ToyParts.cuesFor`) just
before it at the same time, as a recording made live has them; `ToyParts.tidy` runs after each edit. The preview lists
E-stim clips (`ClipKind.estim`) write a 0x51 at the start; at the end a zero set (which lets down on the wearer's
ramp) or the set of the longer clip it was inside. Level A/B, preset (MK-312 modes from `estim_presets.json`) and
effect are in the inspector; there are no fades, and the preview doesn't play E-stim. The lane only shows once it has a clip.
Story facts `vibe_count`, `estim_count`, `has_vibe`, `has_estim` come from `VesselToys.vibeCount/estimCount` (what
this Guide, or a recording's author, could use now), through `VesselFacts`, Kotlin `Vars` and the sender's `story.py`;
a recording played without "Use my toys" reports 0.
The preview lists where each channel has been left, and never sends anything: the Vessel's own permissions decide what is done on playback.

Not done: a Left/Right/Both eye switch in the preview, previews while scrubbing for the made-up sounds, headset playback
of tagged effect cues checked on a real Vessel, use on a tablet.

## Dissolve

The renderer holds two pictures, as two `PictureSlot`s (`cur` is the one on show). Each has its own mode
(black, video, still, color), size, layout and textures: an external texture and a `SurfaceTexture` for a
video, a 2D texture for a still. The shader makes `pic()` and `picB()` from one template and mixes them by
`uMixB` (`dissolveT`) before the look settings, so the spiral, words and light pulse sit over the mix and
nothing dips. The first slot's texture units are 0 and 1, the second's 2 and 3.

`Pictures.dissolve` does this: the picture going out is frozen with its current look (a still's zoom,
place and fit, a color), because the settings (`image.*`, `color.rgb`) now belong to the one coming in;
the new picture is loaded into the other slot; when it has its first picture `dissolveT` runs 0 to 1 over
`s`; then `promote()` swaps the slots and lets the old one go (`PictureFlow.dissolve` is the order of it,
tested without Android). A video going out fades its sound over the dissolve and one coming in fades in.
A new `picture` cue during a dissolve settles it first (it goes to whichever picture was nearer).

Video to video needs two decoders at once. If the second one can't start, or gives no picture in 2 seconds,
the old video is stopped where it is (its slot keeps the last frame) and the new one tries again, so the
dissolve still goes from the old video's last picture and nothing dips to black.

The editor's preview draws the same: `PreviewState.under` is the picture going out, whole, under the new
one at `alpha`. A video that was on keeps playing under the dissolve (muted), unless a cue had paused it; it holds its last frame if it ends.

## Exporting as a video

`tools/hivesight-sender/export.py RECORDING OUT.mp4 [--eye left|right|both] [--layout sbs|hsbs|tb|htb] [--size 1280x720] [--fps 30] [--frame picture|vessel] [--projection flat|equirect] [--to S]` plays a recording offline into an ordinary H.264 + AAC MP4. A recording is a script, so nothing is captured: `preview.Renderer` draws every frame (one eye, no lens distortion), `exportaudio.Mixer` mixes the sound, and ffmpeg encodes both.

- Frames are drawn in parallel by stretches of the timeline, each into its own MP4, then joined with the sound. Videos in the recording are read in order from one ffmpeg each (`VideoFrames`).
- Sound follows the Vessel's AudioEngine: voice (pan, auto-pan), music, a video's own sound, tone or noise binaural beats, pink noise, with the settings looked at 20 times a second. Not included: the sound of typed words, toys.
- `--frame picture` crops the field to the picture so it fills the frame; `vessel` keeps the whole field the Vessel sees, border included.
- Limits are those of `preview.py` (no light pulse, word depth or most word motion). On a 24-core desktop 720p30 draws about 3x faster than real time for words and spirals.
- `--eye both` draws both eyes (`Renderer(stereo=True)`): each shows its half of a side-by-side or top-bottom picture, `fx.swap` and `fx.mono` work as on the Vessel, and words get the Vessel's depth offset (the plane at 1/nearness seen from `EYE_HALF` either side). `--size` is one eye's; `sbs` doubles the width, `hsbs` squeezes each eye to half the width so the file stays that size (`tb`, `htb` likewise).
- A stereo file gets an `st3d` box (`stereo3d.py`, ffmpeg 4.4 can't write one from a filter), which is what YouTube and 3D players look for to offer it in 3D. Without it they show two flat pictures side by side.
- In the app: the recordings manager's menu has "Export as video (3D or one eye)…" (`ui/guide/export_video_dialog.dart`, `comm/hivesight_export.dart`): eyes, layout, size, frame rate, fill the frame, then a save dialog and a progress box with Cancel. It runs `export.py --json` and reads its progress lines, like Trim does. Linux only, as the Guide is.
- Needs only numpy, PIL and ffmpeg (the system Python has no scipy, so the noise is made with FFTs).
- `--projection equirect` (the dialog's "A 360° video") makes each eye a whole 2:1 sphere (`--size 3840x1920`; `sbs`/`tb` for both eyes, never squeezed; tagged `st3d` + `sv3d`). `export.SphereDrawer` draws two parts with `Renderer.part`: `sphere` is the 360 pictures alone, resized to the frame (no words, spiral, vignette, fade, `fx.rotate180`); `front` is everything head-locked (flat pictures, words, spiral, vignette) as one flat view in the usual field. The front view is drawn over black and over white (`Renderer.bg`), which gives its coverage per pixel (alpha = 1 - (white - black)) and its premultiplied colour, so it is laid over the sphere with the inverse of `_equirect`'s direction maths, aimed by `--look` (default straight ahead). The fade applies to the whole frame at the end. Costs two flat draws plus a resize per frame.
- Not done yet: a start time.

## 360 videos (layout `eq`)

A picture cue's video can have `layout: "eq"`: one equirectangular (360°) video for both eyes (a still can be `eq` too; stills decode up to 6144 px wide for `eq`). Export one from Insta360 Studio as an ordinary MP4 (the X4's own `.insv` files are dual-fisheye, not equirectangular).

- Vessel: `StereoRenderer` turns each lens position (the tan-angle point `q`, after the lens correction) into a direction, takes it through `uHead` into the world and wraps the video round the sphere (`uEq`, in `pic()`). The words, spiral and light pulse stay head-locked. `HeadTracker` supplies `uHead` from the game rotation vector (no compass), remapped for the screen's rotation. The sensor's yaw is zeroed once, when the first 360 picture shows (not at each picture), and a double tap zeroes it again.
- Preview and export have no head: `Renderer._equirect` looks along `Renderer.view` (yaw, pitch degrees; `export.py --look YAW,PITCH`, default straight ahead). Mono only; the picture's field is the same as for flat pictures.
- The head sensor is started by the first 360 picture (`HeadTracker.want`, called each frame by the renderer) and then kept on through flat pictures and black until the Activity pauses (`stop`): a game rotation vector restarts with a new arbitrary heading when re-registered, which would lose the zero and what a carried-over picture keeps.
- Heading and carry (`source.heading_yaw`/`heading_pitch` in degrees, right and up; `carry_yaw` default false, `carry_pitch` default true; also the settings `image.heading_*`, `image.carry_*` for a live session, used when the source has none). When a 360 picture first shows on a slot (`PictureSlot.aimed`), `HeadTracker.aim` gives it a turn `(yaw, pitch)`: without carry the action is straight ahead (`yaw = heading - facing yaw`; pitch the same with `facing pitch`); with carry it keeps the last picture's turn plus the change of heading, so the viewer stays as far from the action as before. Pitch carry with no earlier picture is `pitch = heading` (a level head looks at the action). The turn goes to the shader as `uAim` (turns; the yaw wraps, the pitch is added to the latitude, so the horizon stays level, which a rigid tilt would not do). Each slot keeps its own turn, so a dissolve doesn't move the picture going out. A double tap puts the shown pictures' yaw back to their heading (`reaimYaw`), leaving the pitch. A live session's settings are read when its picture starts, so a slider moved later changes the next one.
- In the preview and a flat export the viewer faces straight ahead, so the heading is added to the look (`Renderer._equirect`). A 360 export rolls the picture sideways so its `heading_yaw` is in the middle (`_sphere`); the pitch is not applied (a file has none to aim).
- Live: `hivesight_sender.py --program 360 [--program-size 3840x1920]` (the Guide's Sender tab, "360° session") makes the program a 3840x1920 frame instead of 2560x720 side by side, with a 20 Mb/s default bitrate. `switcher.configure_program` resets `W`, `H`, `EYE_W`, `EYE_H` and `PROGRAM_CAPS` before anything is built. Each source fills that frame one of two ways, and the Vessels are told which in `stream.layout`: `eq` (a 360 video, scaled whole into the frame; a 2:1 file is guessed to be one, or the Source panel says so) or `psbs` (anything else: two 16:9 eyes, 1920x1080 each, side by side along the top, black below; the Vessel's `Geo` crops to them). So flat, 3D and 360 sources mix. A change between the two packings is forced through a fade (at least 0.6 s) and the Vessels are told at its midpoint (`Switcher.shown`), so the layout never flips under a visible picture. Without `--program` nothing changes; a 2:1 file in an ordinary session plays flat with a note.
- A camera clip recorded in a 360 session is a packed frame but is written as `sbs`: not handled.
- Stereo 360: `eqtb` (left eye on top) and `eqsbs` (left eye on the left) are `eq` with a stereo frame. `Geo` treats them as top-bottom / side-by-side, so each eye's `uEyeRect` picks its half and the shader looks up the sphere inside that half (`pic()`, clamped off the half's edge rows). A roughly square file is guessed `eqtb` (`media.guess_layout`, `assets.guess_layout`). Video only, like `eq`. Frame size is the phone decoder's limit: 2880x2880 (two 2880x1440 eyes) is about what it takes, 3840x3840 is too much. In a live 360 session a stereo 360 source plays as its left eye (the frame has no room for two); an ordinary session plays it as a flat top-bottom or side-by-side picture, after the offer to start a 360 session. If the eyes look swapped in the viewer, `fx.swap` flips them.
- Making stereo 360 from mono: `tools/mono2stereo/mono2stereo.py --equirect FILE [--width 2880] [--strength 2] [--zero 0] [--start S --duration D] [--depth-every 2]` (`equirect.py`) writes `FILE_eqtb.mp4`, left eye on top. Depth-Anything is run on eight 100-degree flat views of the sphere (six round the horizon, up, down), not on the stretched 2:1 picture. Each view's depth is only relative, so a scale and offset per view are fitted by least squares on directions several views see (`align`), smoothed in time, and the views blended back by distance from each view's edge (`blend`; checked without the model in `test_equirect.py`, correlation 0.999 against a known depth). Nearness is normalised with smoothed percentiles and its edges snapped to the picture with a guided filter, as for flat pictures. `warp` moves each pixel along its row (wrapping round the sphere) by a disparity that falls off as cos(latitude), z-buffered on the GPU, with gaps filled from the farther side. Near things move right in the left eye. The far distance is at zero disparity and everything nearer is in front of the screen, as from a real stereo camera (`--zero 0`, the default for 360; the flat default of 0.5 puts mid-depth things at the screen, which left a first 360 test looking almost flat). `--strength 2` is the nearest things' depth in % of the width: 3.5 is a lot more depth, and its near silhouettes break up (ragged edges where the depth edge is fuzzy and the background is stretched in). About 2 fps at 2880 wide on an RTX 4060 laptop (depth every frame, 8 GB card, under 3 GB used); the model is most of it, so `--depth-every 2` nearly doubles that. Stereo here is an illusion from one picture: it is wrong when the head tilts sideways, weak near the poles, and fast motion shows the fills. The file is marked as top-bottom stereo and equirectangular (`stereo3d.tag_stereo(..., equirect=True)` adds `st3d` and an `sv3d`/`proj`/`equi` box), so YouTube and VR players treat it as a 360 stereo video; `--curve 0.6` lifts middle distances for more depth overall, but strengthening either only adds more artifacts, so 3D from a mono 360 video is parked (a diffusion inpainter such as StereoCrafter would be the next idea). A camera clip recorded in a 360 session keeps just the two eyes along the top of the frame (`ClipWriter` crops), as `sbs`.
- 180 pictures (`eq180`, `eq180tb`, `eq180sbs`): the front half of the sphere in a square frame per eye (a stereo pair is 1:2 or 2:1). The names start with `eq`, so everything that tests `startsWith("eq")` (heading, carry, head sensor, 360 sessions, offers) covers them for free. The shader's `uEq` is 2 for a 180 picture (`Geo.half`): `pic()` returns black where the direction is more than a quarter turn from the picture's front (after the aim), fades the colour over the last 3% of a turn and maps the rest to the whole width (`eq.x = 0.5 + (eq.x - 0.5) * 2`). `Renderer._equirect` does the same in numpy (`half_edge` for the fade), and `_sphere` (a 360 export) puts the picture in the middle half of the frame. A live 360 session (`switcher.arrange`, `ImageSource._render`) scales it to half the frame width and pads black either side, with no fade. The layout is never guessed (a square file is `eqtb`, a 2:1 one `eq`): `media.shape_note` says when a chosen one doesn't match. `to180.py` makes one with ffmpeg's `v360` (`equirect` to `hequirect`; `w`/`h` are one eye's size, it stacks or joins the pair itself) and `stereo3d.tag_stereo(..., span=180)` writes the `equi` box with a quarter of the width cropped off each side (VR180). Tests: `tests/to180_test.py`.
- 360 stills: a picture cue with `kind: image` can have `eq`, `eqtb` or `eqsbs` too. The shader's 360 branch (`pic()`) takes the sphere from the still's texture (rows top-down, so the eye's part starts at `1 - (v0 + height)`) as it does from the video's, and `Pictures.still` lets a mono 360 still decode up to 6144 px (4096 otherwise; GL_MAX_TEXTURE_SIZE isn't checked). A live 360 session's `ImageSource` guesses a 2:1 still to be `eq` and a square one `eqtb` (from `layout: mono`), scales the left eye whole into the frame, and refuses nothing; an ordinary session plays a 360 still flat after the offer to start a 360 session. The Source panel's image layout list has the three 360 choices.
- Not done: live stereo 360, moving the heading during a picture (a look-here cue). The Vessel's live 360 and a phone's 3840x1920 decode are untested on a headset.
