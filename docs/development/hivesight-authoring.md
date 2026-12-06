# Making recordings offline (the authoring server)

The [Guide API](hivesight-api.md) drives a live session, which a recording can log. This is the other
way round: an AI, or a script, builds a [recording](hivesight-recordings.md) from nothing with no Guide,
session or Vessel running, then checks it and saves it. Code: `tools/hivesight-sender/authoring.py` (the
checks and the file), `authoring_story.py` (stories), `story.py` (the story logic), `hivesight_author_mcp.py` (the MCP server),
`tests/author_test.py`, `tests/story_author_test.py`, `tests/story_test.py`.

> **Keep adult content away from hosted AI services.**  Recordings are often intimate or explicit.  Mainstream hosted AI
> services forbid sexually explicit material in their acceptable-use policies, and the AI client you connect to this server
> sends everything it sees (cue text, descriptions, preview and media pictures, a live session's picture) to its provider,
> which can get an account restricted or closed.  Use a locally run AI and local picture, video and speech models for adult
> material.  This server itself sends nothing anywhere except to the speech server and generator commands you configure.
> See [AI guides](../hivesight/ai-guides.md).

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
`list_library`, `describe_media`, `look_at_media`, `add_media`, `make_asset`, `make_speech`, `list_voices`, `run_generator`,
`list_generators`, `add_events`, `list_events`, `remove_events`, `state_at`, `preview`, `validate`, `save`; and for
[stories](#stories): `new_story`, `add_scene`, `remove_scene`, `rename_scene`, `set_story`, `set_exit`, `story_map`, `simulate`; and for changing a saved file: `list_recordings`, `open_recording`, `open_story`.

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

## Stories

A story (see [Interactive recordings](hivesight-interactive.md)) is a `StoryDraft` (`authoring_story.py`, kept as
`<name>.story.json`): a graph plus one `Draft` per scene, so every cue, effect, media and preview tool works on a scene as on
a recording. The tools that are about a scene (`add_events`, `list_events`, `remove_events`, `set_start`, `add_effect`,
`list_effects`, `remove_effects`, `state_at`, `preview`) take `scene` (it may be left out only when the story has one); the media
is shared by all scenes. A recording draft and a story can't share a name.

- **Scene cues**: a scene accepts `marker`, `set_var`, `jump` and `choice` as well (a plain recording refuses them and says to use
  `new_story`). An action in a jump or choice is `story.check_action`: unknown fields refused, `transition {effect, s 0..60}` only on
  `goto`/`gosub`/`loop`, `count` a whole number from 1, a choice needs its `default`, every `when` must parse.
- **Graph**: `set_exit` (a scene's `next`; `continue` refused), `add_scene` (optionally `copy_from`), `rename_scene` (rewrites every
  action, `then` and `visits.<scene>` condition), `remove_scene` (leaves what led to it as errors), `set_story` (title, note, entry,
  variables, `layout`: where the story map editor draws each scene, written to `graph.json` and ignored by players).
- **Checks** (`validate`, and `save` refuses on errors): the app's `StoryGraph.validate` rules ported to `story.py` (missing scene
  or marker, a call at a scene's end with no `then`, a loop in a cue with no scene, `continue` where nothing is left to play, two
  markers of a name, variable names, `visits.` of no scene; warnings for a scene nothing leads to, a name nothing sets, a call that
  can call itself); every scene's own timeline checks; and two checks that need the whole story because a carry-on jump keeps what
  is playing: **the light pulse** (if any scene turns `photic.on` on, no scene may set `photic.hz` or `beats.beat_hz` above 3 Hz, since
  a scene's own check starts from its own start state), and a warning for a scene that can end the story with toys running.
  `recording.build_story` runs the graph checks too, so a script that builds a story directly can't write a broken graph.
- **Opening a saved file** (`open_story`, `open_recording`; `list_recordings` lists the folder `save` writes to): the file's
  signature is verified, its media is copied out into `<drafts>/opened/<name>/`, and the timelines are read back the way the
  editor reads them: the tagged effect cues (`fxg`, with the clip in `fxclip`) become effect clips again and a picture's move
  cues (`mg`) are dropped, so they are written once on the next save. A story keeps its scenes, exits, variables and `layout`.
  Files are named by their bare name in the saves folder, never a path. `save` always writes a new file (never over the old
  one) signed with the Guide's key; for a file someone else made the answer warns that it will be signed as you. An existing
  draft of the same name is only replaced with `replace: true`.
- **`simulate`** plays `story.Playback` (a port of the app's `StoryPlayback`) with `facts`, `vars`, `visits` and `seconds`.
  It refuses a story with errors. `story_map` lists each scene's markers, exits, the cues that leave it, where it is entered from.
- **Saving**: `save` writes each scene with an `end` cue at its length (as the editor does; it only sets a scene's length in a
  story), then `build_story`. The `reference` tool has a Stories section for the AI.

`story.py` is the third copy of the story logic (the app's Dart in `hivesight_condition.dart`/`hivesight_story.dart`/`hivesight_story_play.dart`
and the phone's `Story.kt` are the others): conditions, actions, the graph checks, the runner and the playback. All three run
**`app/test/story_cases.json`**: conditions (true and false, bad ones), and scripted runner sessions (`begin`, `sceneEnded`, `cue`,
`setVar`, `peekEnd`, `peekCue`, each with the step expected in words, and the variables and visits after). Run them with
`flutter test test/hivesight_story_cases_test.dart`, `tests/story_test.py` (part of `run_tests.py`) and, for the Kotlin port,
`StoryCasesTest.kt` (Gradle can't run it on this machine, see the notes: a scratch JVM project with `Story.kt` and the test, with
`STORY_CASES` pointing at the file, does). **A change to the grammar or to how a story is followed is made in all three, with a case.**

The test story `make_test_recordings.py story_tour()` (`story-tour.hivesight`) uses every action and a transition of each
effect on a goto, a gosub and a loop, on colour pictures; `tests/story_test.py` checks it and
`app/test/hivesight_story_fixture_test.dart` reads the signed file back through the app's own checks and Explore every path.

## Assets

Code: `assets.py` (stills, loops, sound, looking at media, generators) and `speech.py` (Piper over Wyoming). Files
made here go in the library's `generated/` folder (so `list_library` and `add_media` see them like any file) with a
`<file>.info.json` saying how each was made, and are added to the draft in the same call (`add_to_draft: false` to
leave it). A name that is already taken is refused; with no name the file is named from the request, so asking for the
same thing again returns the file already made instead of making it twice.

- **Looking.** `describe_media` gives size, length, dimensions, a guess at the stereo layout (from the name, or a shape
  that can only be two pictures side by side; a half side-by-side file looks like a flat one, so look), loudness, and how
  it was made. `look_at_media` shows a picture whole (so its layout is visible), a video as a sheet of frames, a sound
  as its waveform.
- **Simple assets, no outside tools** (`make_asset`): stills `solid`, `gradient`, `radial`, `noise`, `pattern`,
  `text_card` (PNG, 1920x1080 by default, up to 3840x2160); videos `colorcycle` and `breathing` (H.264, up to 1920x1080
  and 120 s, **loops that join up**: the hue turns exactly once, the brightness swells once, in the length asked); sounds
  `drone` (slowly shifting sines, detuned a little between the ears), `noise` (white, pink, brown) and `silence` (Ogg Opus,
  up to 30 minutes). `layout: sbs` repeats a still or video for both eyes. Deterministic: a `seed` gives the same file.
- **Speech** (`make_speech`, `list_voices`): a Piper server over the Wyoming protocol, set with `HIVESIGHT_TTS=host:port`
  (the speech tools only exist when it is set). The text is split into sentences, each spoken on its own on one connection,
  joined with `gap_s` between (0.4 s) and longer where the text says `[pause 2s]`; `speed` (0.5 to 2) is ffmpeg's
  `atempo` on each sentence. The file is Ogg Opus, mono, with 2 dB of headroom, and the answer lists each sentence's
  `start_s` and `end_s` so words cues can be set to the voice (it is also kept in the file's info, for `describe_media`).
  The voice is chosen per call by name or by part of one (`ryan` means the best quality `ryan`; two different voices
  matching is an error that lists them), with `speaker` for multi-speaker voices (checked against the voice's list). The
  default is `HIVESIGHT_TTS_VOICE`, or the server's own. The Wyoming Piper image downloads a voice the first time it is
  asked for, and some voices fail on the server (a `FileNotFoundError` from it); that is passed on with a hint to try another.
- **Generators** (`run_generator`, `list_generators`): any command that writes a file. `HIVESIGHT_GENERATORS` names a JSON
  file:

      {"generators": {"image": {
          "description": "a picture from a prompt (local ComfyUI)",
          "extension": "png", "timeout": 300,
          "command": ["/home/me/bin/make-image", "--prompt", "{prompt}", "--size", "{size}", "{out}"],
          "params": {"prompt": {"description": "what to draw", "required": true},
                     "size": {"description": "WxH", "default": "1920x1080"}}}}}

  The command runs without a shell: each `{param}` is one argument whatever it contains. `{out}` is where it must write; it
  is renamed into place when the command succeeds, and a command that fails or writes nothing is reported with its error
  text. The extension decides what kind of file it is. The AI sees the generators and their params, nothing of the command.

- **Your own footage over a generated background** (`composite.py`). Film against any plain, evenly lit backdrop (mid-grey or
  off-white; not black behind black latex, and nothing the colour of your outfit). No green screen: green spills onto shiny
  surfaces, and a network that cuts out a person doesn't care what colour the backdrop is. `composite.py FILM BACKGROUND OUT`
  mattes the person with Robust Video Matting (`rvm_resnet50_fp32.torchscript`, from the project's v1.0.0 release; put it in
  `~/ai-dl/rvm` or set `HS_RVM_MODEL`), then dresses the result so it isn't pasted on: a softened background, light wrap and a
  tint from the background onto the subject, lifted blacks, a contact shadow under the feet (only when the feet are in the
  frame) and grain. `--scale/--x/--y` place the subject; `--matte-out` writes the matte so it can be checked. The output is
  flat: run `hs-stereo-video` on it for 3D. Light the shoot with big soft sources and keep the room around you plain, so the
  reflections in latex read as a studio and fit most backgrounds. As a generator it is `composite` (`/home/greg/bin/hs-composite`
  takes the options as one string). The tests are `tests/composite_test.py` (synthetic pictures; skipped without torch).

- **Background jobs** (`jobs.py`; `run_generator` with `background: true`, `job_status`, `cancel_job`). A generator that
  takes minutes or more (a picture animated into a video can take most of an hour) is marked `"slow": true` in the
  generators file, and then runs as a job unless the call says `background: false`; any generator can be run as a job
  with `background: true`. The call answers at once with a job id and the AI carries on. The command is started apart
  from the server (its own process group, output in a log, run as `sh -c '"$@"; echo $? > "$0"' EXITFILE argv...` so the
  arguments reach it untouched and the shell only records how it ended), and a record of it is kept in
  `<work dir>/jobs/`, so a job goes on if the server is restarted and is picked up by the next one.
  Every tool call, and `job_status` in particular, looks at the running jobs: one that has ended is finished (its file
  moved into `generated/`, with its info), or failed (with the command's exit status and the tail of what it printed). A
  finished job's file is added to the draft it was started for, whichever draft is current by then. `job_status` also
  shows the tail of the log of a running job, which is how a command reports progress (print lines; the AI sees the
  last eight). Limits: two jobs at once; the same request while it runs is that job; a request for what is already made
  is the file, with no job; `timeout` in the generator's entry counts the whole job (two hours if it is slow and says
  nothing), after which it is stopped and failed; `cancel_job` stops one and removes its part file; the latest 40
  finished jobs are kept. Linux and macOS only.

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

`HIVESIGHT_TTS` (a Piper server, `host:port`), `HIVESIGHT_TTS_VOICE`, `HIVESIGHT_GENERATORS`, `HIVESIGHT_MEDIA` (folders, `:` apart; default `~/Documents/HiveSight/media`, a folder of its own so nothing else on the disk is on offer to an AI), `HIVESIGHT_OUT`, `HIVESIGHT_AUTHOR_DIR`,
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
state rules cue by cue and the pixels of colors, stills in each layout, zoom, spiral, words and effects.

## Not here yet

- Music and richer pictures need a generator set up (above); nothing is built in.
- Stereo pairs from a single picture beyond repeating it (`layout: sbs`).
- Custom toy patterns, and the voice effects of a live voice track.
- Opening the saved file in the editor from the tool; open it in the Guide's editor to look before sharing.
- Playing it on a Vessel: the preview is a drawing, not the player.

## Driving it with a local model

`tools/hivesight-sender/local_agent.py` is a small chat CLI that connects an Ollama model to the same stdio MCP servers any MCP client uses (authoring, and optionally the live Guide one). It reads `~/.config/hivesight-author/local-agent.json` (Ollama address, model, `num_ctx`, and the servers with their environment); the file stays outside the repo because it holds addresses and tokens. See the docstring for the format.

- Input is a proper multi-line box when `prompt_toolkit` is available (the shebang is `env python3`, so the conda one is used): Enter sends, Ctrl-J or `\` + Enter makes a newline, pasted text stays together, Ctrl-C interrupts a request, Ctrl-D leaves. Replies stream as they are made; each tool call shows as `● name(args)` with a one-line result. Without it, plain readline is used.
- `local_agent.py` opens a chat; `-p "request"` does one request and exits; `--servers author,live` picks servers; `-v` shows the start of each tool result.
- Planning is optional: type `/plan` before a request (or set `"plan_first": true` in the config to always plan) and the model may only look things up (`reference`, `list_library`, `describe_media`, `list_voices`, `list_generators`) and replies with scenes, times, assets and questions. Reply with changes to revise it, or say `go` (changes may follow: `go, but make scene 3 longer`) to build. `/build` drops planning, `--plan` plans a `-p` run.
- An `add_events` batch with a bad cue would block its good cues, and a small model loops on that. The agent drops the cue the error names, adds the rest and tells the model which cues were left out and why, so only those are fixed.
- Conversations are saved after every step (`~/.local/state/hivesight-local-agent/sessions`). `--resume`, `--resume ID` or `--resume DRAFT` carries one on after a restart; the recording itself lives in the draft either way. `/status`, `/log [N|errors]` and `/resume` do the same inside a session.
- Every request ends with a summary (why it stopped, the draft's cues, length, errors and whether it is saved, and the resume line). Steps print one line each, `✓`/`✗` with a short result; Ctrl-O during a request shows them in full. Near a full context window, older tool results are shortened automatically.
- The model cannot see pictures: `preview` and `look_at_media` images are replaced by a note.
- Tested with `qwen3:30b-a3b-instruct-2507-q4_K_M` (MoE, 3B active): about 23 tokens/s on a 12 GB GPU plus RAM, and it built and validated a 30 s recording in two minutes. It does not read `reference` first unless pushed, and fixes its calls from the error text.
