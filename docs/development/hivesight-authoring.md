# Making recordings offline (the authoring server)

The [Guide API](hivesight-api.md) drives a live session, which a recording can log. This is the other
way round: an AI, or a script, builds a [recording](hivesight-recordings.md) from nothing with no Guide,
session or Vessel running, then checks it and saves it. Code: `tools/hivesight-sender/authoring.py` (the
checks and the file), `hivesight_author_mcp.py` (the MCP server), `tests/author_test.py`.

    claude mcp add hivesight-author -- /usr/bin/python3 /path/to/hivesight_author_mcp.py

It speaks MCP over stdio like `hivesight_mcp.py`, but it is a separate server: it needs no token and never
touches a session, so it can't send anything to a Vessel.

## What it signs with

The Guide's own identity: the seed the Linux app keeps in `identity-seed` (the same Ed25519 key that signs
a recording saved from the Guide's editor), under the Guide's username. The file says `origin: hand`
and nothing about how it was made. A Vessel sees the same author as for the Guide's other recordings.

## Tools

`reference` (read first: every cue, every setting with its range, what is allowed, an example),
`new_draft`, `list_drafts`, `set_info` (title, the note the person reads before it plays), `set_start`,
`list_library`, `add_media`, `add_events`, `list_events`, `remove_events`, `state_at`, `preview`, `validate`, `save`.

- **Cues** are the recording format's own (`set`, `ramp`, `words`..., `picture`, `audio`, `toys`, `end`). Each
  is checked as it goes in, against the same rules as the Guide's editor and the Vessel's limits (ranges of
  every setting, the words fields, a picture's file being a file that was added); a batch goes in whole or
  not at all, and the reason names the cue. They are kept in time order.
- **Toys** can be written as `{levels: [8, 8]}` or `{levels: {"V2": 12}, pattern: "Wave", speed: 100}` or
  `{stop: true}`; the server makes the others.h Vibe command the Guide's sliders make. Custom patterns are
  not offered (only the six built in), nor are raw commands from the AI's own imagination: a raw `v` is
  accepted but only its length is checked.
- **Media** comes only from the library: the media folders and the sender's built-in logo videos, by name.
  No absolute paths, no `..`, no link that leads out of the folder. A cue names a file as `add_media` named
  it; only files a cue uses are written, streamed and never held whole.
- **`state_at`** works out what is showing and doing at a time (settings with a ramp part way, the words with how
  visible each is, the picture and what it is dissolving from, a video's place in its file, the sounds and their
  volume, the toys), in words.
- **`preview`** draws it: one eye, 640x576, as a JPEG; or up to 12 times as a sheet with the times on it (`times`, or
  `from_t`, `to_t` and `count`), returned as an image the model can see, with notes on what it left out. See below.
- **`save`** checks everything, adds an `end` if there is none, writes `~/Documents/HiveSight/<title>.hivesight`
  (never over another file: ` 2`, ` 3`...), reads it back, and returns the path.

Drafts are kept in `~/.local/share/hivesight-author/` as they change, so a restart doesn't lose one.

## What is allowed

| | default | to change |
| --- | --- | --- |
| toys cues | on | `HIVESIGHT_TOYS=0` |
| light pulse (`photic.*`) | **off**: any such setting is refused | `HIVESIGHT_LIGHT_PULSE=1` |

With the light pulse on, the limits a script has in a live session apply: a pulse never above 3 Hz (when it
follows the beat, `beats.beat_hz` counts), checked at every change and at the end of every ramp. Either way
the look (`fx`, `spiral`, `color`, `image`, `photic`) may change at most 6 times a second, so a recording
can't strobe through settings; ramps count as one change. The Vessel's own consent step and Permissions apply
on playback, as for any recording.

## Environment

`HIVESIGHT_MEDIA` (folders, `:` apart; default `~/Documents/HiveSight/media`, a folder of its own so nothing else on the disk is on offer to an AI), `HIVESIGHT_OUT`, `HIVESIGHT_AUTHOR_DIR`,
`HIVESIGHT_IDENTITY`, `HIVESIGHT_AUTHOR_NAME` (default: the username in the app's settings file).

## The preview

`tools/hivesight-sender/preview.py`. `state_at` is a port of the editor's `previewAt`
(`hivesight_preview_state.dart`), so the timing rules are the same as the editor's and the Vessel player's: ramps,
fades through black, dissolves, a video's place through holds and jumps, words crossing over on a layer, appended
words after their pause, typing, music crossfades. The drawing (numpy and PIL; ffmpeg for frames of a video)
follows the Vessel's renderer where that is cheap: a still is placed as the fragment shader places it (fit, fill,
stretch, `image.zoom`, `x`, `y`, the layouts, the eye's part of a side-by-side or top-bottom file), the spiral is
the shader's logarithmic spiral (its turns are the integral of `spiral.speed`), and the effects are its `adjust`
and vignette. Words use the Vessel's units: a line `size` tall, wrapped 1.3 across, at x*0.5, y*0.4, with the modes
that move them (breathe, drift, orbit, sway, spiral) drawn where they are at that moment.

It is a check on what is where and when, not the exact look. Not drawn: the light pulse (a note says it is on), the
lens distortion and the eye's real field of view (a view 2 units tall is assumed, so "runs past the edge" is
approximate), a word's depth and 3D turning, its distortion effects and the motion of the other modes, the spiral
and words' stereo offset. A video that ffmpeg can't read is a card. The tests (`tests/preview_test.py`) check the
state rules cue by cue and the pixels of colours, stills in each layout, zoom, spiral, words and effects.

## Not here yet

- Making assets: pictures, speech, music. The AI works with what is in the library.
- Custom toy patterns, and the voice effects of a live voice track.
- Opening the saved file in the editor from the tool; open it in the Guide's editor to look before sharing.
- Playing it on a Vessel: the preview is a drawing, not the player.
