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
| `media/...` | pictures and sound the timeline points at (not yet used) |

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
- `end`: the recording is over: the view fades to black and closes.

A recording can only set the sections `mix`, `beats`, `fx`, `spiral` and
`photic`. The lens calibration (`view.*`), the stream and the preview are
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
`~/Documents/HiveSight`. Ending the session stops a recording too. If a
script or API client did any of it, the manifest's `origin` is `script`.

## Not built yet

Media (`picture` and `audio` cues), toys, the editor, pause and carry on, and QR download. See the plan in the notes.
