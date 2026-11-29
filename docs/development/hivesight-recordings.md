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
canonicalised; the hashes in it tie every other file to it. The Vessel checks
the signature and the timeline's hash each time it opens one, and every
file's hash once, at import.

`features` is what the Vessel lists before playing: `words`, `light_pulse`
(and later `toys`, `voice`, `video`). A recording that sets `photic.on` has
`light_pulse`.

`description` is the creator's note (up to 2000 characters). The Vessel shows
it in the consent dialog and, in the headset, with a countdown before it
plays. How long that wait is, is a setting on the phone (HiveSight →
Settings, 1 minute to begin with): the info shows on both eyes' halves, then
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
  toys" off, and ticking it allows the author on Vibe. Whatever's playing stops at the end
  and when the viewer is left.
- `end`: the recording is over: the view fades to black and shows "End of Recording".

A recording can only set the sections `mix`, `beats`, `fx`, `spiral`, `photic`,
`image` (the still's `zoom`, `x`, `y` and `fit`: placed in the eye's frame the way the
Guide's sender does) and `color` (`rgb`, for a colour on the picture). The lens calibration (`view.*`), the stream and the preview are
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
  Leaving (volume-down held, or the app going to the background) ends the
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
Guide page has signed a manifest that lists their hashes. A colour or black
is just a cue. The camera (and the test pattern) is kept while it's on the
picture, as an MP4 of what the Vessels see (`clipwriter.py`, both eyes side by side,
x264 at 6 Mbit/s), a new clip each time it's taken, and the picture cue points at it.

A video is copied whole, so a few seconds of a long film would cost all of it. When Record stops,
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
Its cues are on a time line in lanes (look, pictures, words, sound, toys) and in a list; a cue can be dragged
to move it, and its fields changed, or deleted; cues can be added, the recording ended at a cue, a stretch cut
out (the rest closes up) or room made (everything after a time moved). Undo and redo cover each step.

The model is `TimelineDoc` (`lib/comm/hivesight_timeline.dart`, tested in `test/hivesight_timeline_test.dart`),
which also makes the checks the sender makes. Saving writes a new recording signed by the Guide's key
(`writeEditedRecording` in the writer): the timeline is the edited one, and the media files its cues still use
are copied from the original by streaming, never held in memory (`writeStoredZip`: stored, zip64 past 4 GB,
written under a `.part` name and renamed; Python's zipfile reads it in `test/hivesight_edit_test.dart`).
Media no cue points at is left out. The edited recording is the editor's, not the first author's.

The preview (right of the editor) plays the cues in real time, or follows the slider and the ruler above the
time line. `previewAt` (`lib/comm/hivesight_preview_state.dart`, tested) works out the state at any moment from
the cues the way the Vessel's player does: settings from their defaults and the start state, ramps gliding from
where they were, words by layer with their fades, a picture change out through black and in (or a dissolve, the old picture whole under the new), a video's place
through pauses and jumps. It draws one eye: colours, stills, the spiral and the words; a video is played (muted) by
`VideoPane` with the `fvp` backend of `video_player` (libmdk, registered on first use on Linux, Windows and macOS; the
video is copied out of the recording to a temporary file, removed on leaving), and toys are listed, not played. The light pulse is never flashed.

A recording can also be made from nothing (the pencil menu, "Make a new recording"): it starts on black with an
end at 10 seconds. "Pictures, videos and sound…" adds files from disk (a picture, a video or sound the phone plays,
found by its extension: `mediaKindOf`); each is hashed as it is added (`EditedMedia.fromFile`) and goes in under
`media/<name>`. "Add a cue" then has picture, video, music and voice entries that choose one of those files, and
cues for holding, letting go and jumping a video or the music. The inspector gives a picture's source and
transition as choices (file, layout, start, loop, colour; cut, fade or dissolve) rather than as text. Files no
cue uses are left out when it is saved, and the list says which those are.

"Add a cue → Built-in logo…" adds one of the sender's built-in videos (the logos, from `hivesight-sender/builtin`,
found beside the Guide's sender) as a looping picture, the way a recording made live keeps them.

The preview plays sound: music and voice by `SoundBank` (a player each, from `previewAt`'s `sounds`: where each is in its
file, how loud with the cue's gain, its fades, a crossfade out of the last music, and the recording's `mix.media_vol`,
`mix.voice_vol` and `mix.master`; held and jumped by the sound cues), and a video's own sound at `mix.media_vol` as its
picture fades. The speaker button in the preview turns it off. Panning and the Vessel's voice effects aren't heard.

Toys cues are made as a channel list (`ToyCue`, `lib/comm/hivesight_toy_cue.dart`, tested): "Toys: set levels" has a
box and a 0 to 20 slider for each of V1 to V6, and optionally one of the built-in patterns with its speed; "Toys: stop"
stops them all. The `v` it writes is the same others.h Vibe command the Guide sends live (`OthersCommand.setVibe`).
The Pattern list also holds the app's pattern library (favourites first). A custom pattern is a set by hash
(`ToyCue.hash`) with the pattern's parts (0x45 cues, `ToyParts.cuesFor`) just before it at the same time, as a
recording made live has them; the player already sends every earlier part again after a jump. `ToyParts.tidy` runs
after each edit: parts nothing sets are dropped, and parts that a moved cue has got ahead of move up to it. A pattern
that has since left the library still plays (the recording carries it) and is listed by its hash. The preview lists
where each channel has been left, and never sends anything: the Vessel's own permissions decide what is done on playback.

Not in the editor yet: use on a tablet.

## Dissolve

The renderer holds two pictures, as two `PictureSlot`s (`cur` is the one on show). Each has its own mode
(black, film, still, colour), size, layout and textures: an external texture and a `SurfaceTexture` for a
film, a 2D texture for a still. The shader makes `pic()` and `picB()` from one template and mixes them by
`uMixB` (`dissolveT`) before the look settings, so the spiral, words and light pulse sit over the mix and
nothing dips. The first slot's texture units are 0 and 1, the second's 2 and 3.

`Pictures.dissolve` does this: the picture going out is frozen with its current look (a still's zoom,
place and fit, a colour), because the settings (`image.*`, `color.rgb`) now belong to the one coming in;
the new picture is loaded into the other slot; when it has its first picture `dissolveT` runs 0 to 1 over
`s`; then `promote()` swaps the slots and lets the old one go (`PictureFlow.dissolve` is the order of it,
tested without Android). A video going out fades its sound over the dissolve and one coming in fades in.
A new `picture` cue during a dissolve settles it first (it goes to whichever picture was nearer).

Film to film needs two decoders at once. If the second one can't start, or gives no picture in 2 seconds,
the old film is stopped where it is (its slot keeps the last frame) and the new one tries again, so the
dissolve still goes from the old film's last picture and nothing dips to black.

The editor's preview draws the same: `PreviewState.under` is the picture going out, whole, under the new
one at `alpha`. A film that was on holds at the place it had got to (it doesn't play under the dissolve).

## Exporting as a video

`tools/hivesight-sender/export.py RECORDING OUT.mp4 [--eye left|right|both] [--layout sbs|hsbs|tb|htb] [--size 1280x720] [--fps 30] [--frame picture|vessel] [--to S]` plays a recording offline into an ordinary H.264 + AAC MP4. A recording is a script, so nothing is captured: `preview.Renderer` draws every frame (one eye, no lens distortion), `exportaudio.Mixer` mixes the sound, and ffmpeg encodes both.

- Frames are drawn in parallel by stretches of the timeline, each into its own MP4, then joined with the sound. Videos in the recording are read in order from one ffmpeg each (`VideoFrames`).
- Sound follows the Vessel's AudioEngine: voice (pan, auto-pan), music, a film's own sound, tone or noise binaural beats, pink noise, with the settings looked at 20 times a second. Not included: the sound of typed words, toys.
- `--frame picture` crops the field to the picture so it fills the frame; `vessel` keeps the whole field the Vessel sees, border included.
- Limits are those of `preview.py` (no light pulse, word depth or most word motion). On a 24-core desktop 720p30 draws about 3x faster than real time for words and spirals.
- `--eye both` draws both eyes (`Renderer(stereo=True)`): each shows its half of a side-by-side or top-bottom picture, `fx.swap` and `fx.mono` work as on the Vessel, and words get the Vessel's depth offset (the plane at 1/nearness seen from `EYE_HALF` either side). `--size` is one eye's; `sbs` doubles the width, `hsbs` squeezes each eye to half the width so the file stays that size (`tb`, `htb` likewise).
- A stereo file gets an `st3d` box (`stereo3d.py`, ffmpeg 4.4 can't write one from a filter), which is what YouTube and 3D players look for to offer it in 3D. Without it they show two flat pictures side by side.
- In the app: the recordings manager's menu has "Export as video (3D or one eye)…" (`ui/guide/export_video_dialog.dart`, `comm/hivesight_export.dart`): eyes, layout, size, frame rate, fill the frame, then a save dialog and a progress box with Cancel. It runs `export.py --json` and reads its progress lines, like Trim does. Linux only, as the Guide is.
- Needs only numpy, PIL and ffmpeg (the system Python has no scipy, so the noise is made with FFTs).
- Not done yet: a start time.
