# Interactive HiveSight recordings (stories)

A recording can be a graph of scenes, like a choose-your-own-adventure book. Each scene is an
ordinary timeline; `graph.json` says which scene starts and how each one is left. A recording
with no `graph.json` is one scene. Code: `app/lib/comm/hivesight_story.dart` (graph, runner,
checks) and `hivesight_condition.dart` (the condition grammar). The phone's player is `hivesight/Story.kt`
(the same logic, tested with the same cases: `StoryTest.kt` and the shared `story_cases.json`) and `Player.kt`. Manifest `requires` has `branching`.

## In the file

A story has no `timeline.json`. The zip holds `manifest.json`, `manifest.sig`, `graph.json`, one
`scenes/<id>.json` per scene (an ordinary timeline, plus the story cues) and the `media/` they use.

```
graph.json  {"format": 1, "entry": "intro", "vars": {"rounds": 0},
             "scenes": {"intro": {"timeline": "scenes/intro.json", "next": {...}}, ...}}
manifest    "requires": ["branching", ...], "features": the scenes' together, "length_s": the scenes' lengths
            added up (what a story plays depends on its choices). files: graph.json (kind story), scenes/*
            (kind timeline), media/*
```

All of it is signed as for one timeline: the manifest names every file's size and hash. Writers:
`writeStoryRecording` (hivesight_recording_writer.dart) and `build_story` (tools/hivesight-sender/recording.py;
`make_test_recordings.py` makes a test story). `graph.json` may also hold `"layout": {"<scene>": [x, y]}`, where the
story map editor drew each scene; players ignore it. `Recording.timelineText()` refuses a story (it has scenes, not one
timeline): the story editor reads it with `Recording.storyGraph(lenient: true)`.

## Leaving a scene

An action is in a scene's `next` (the scene played to its end) or in a cue (the scene got there).

| action | meaning |
|---|---|
| `goto {scene, at?, cut?, transition?}` | go to another scene. `at` is seconds or a marker's name |
| `gosub {scene, at?, cut?, transition?, then?}` | play a scene and come back: to where the call was made, or to `then` (needed when called from a scene's end) |
| `return` | leave a scene that was called |
| `loop {scene?, count?, transition?, then?}` | go round again (to `scene`, this one by default) until this exit has been reached `count` times, then `then`. No `count`: for ever, a story with no end; the Vessel leaves when they want |
| `end {name?}` | The End. A story can have several |
| `stop` | wait where it is (a scene with no `next`) |
| `continue` | keep playing the scene as it is, with nothing swapped: for a `choice`'s option or default (or a `jump`), say when `toy_count == 0` should do nothing. A scene's `next`, or a `then`, can't be it (the checker says so; the player waits there) |

**Jumps carry on by default**: sound, toys and settings continue from where they were and the
new scene's cues change what they say, so one scene flows into the next. `cut: true` stops
them and sets the target up as if it had played from the start.

## Cues

`marker {name}` (a place to jump to), `set_var {name, value | add}`, `jump {do}`,
`choice {options: [{when, do, set?, label?, icon?, yaw?, pitch?}], default, ask?}`. An option's `set` is `{name, value | add}` as a `set_var` cue has it; the runner does it when that option is taken (`cue` or `answer`, via `_take`/`take`/`_chosen`), never when the default is, and never in `peekCue`. A choice must have a default (silence,
timeout). The first option whose condition holds is taken.

### A choice put to the viewer (`ask`)

`ask {window?, dwell?, layout?, yaw?, pitch?, size?}` on a choice puts it to the viewer instead: every option whose condition holds is shown, and
the viewer picks one by looking at it for `dwell` seconds (default 2, 0.5 to 10) or with a controller button. The scene
plays on meanwhile; if nothing is picked within `window` seconds (default 8, up to 600), or the scene ends first, the default
is taken (a default of `continue` at the scene's end then lets the scene's exit go). With no option on offer the default is
taken at once. `layout` is `row` (default), `stack` or `grid` (two across, rows filled left to right, an odd last one centred), in front of the viewer; the block's `yaw`/`pitch` (degrees, within 90 / 45) move the whole group off straight ahead (so the options need not hide a character in front of the viewer) and `size` (0.5 to 1.5) scales the panels and their spacing. Each option shows its `label` (up to 32
letters) and/or one built-in `icon` (`yes no left right up down door heart star stop play question`), and `yaw`/`pitch`
(degrees, within 60 / 40) move it off its place in the layout. At most 4 options. A choice with no `ask` ignores labels and icons.

The runner: `cue()` gives an `Asking {t, closes, dwell, layout, options[{index, label, icon, yaw, pitch}]}` for such a choice
(`closes` is the end of the window, or of the scene if that is first). The player shows it, then calls `answer(asking, index)` or
`timeout(asking, atEnd)`; both return the usual step. `peekCue` guesses the default (nothing known of what the viewer will pick).
The simulator answers at once (the first option on offer, or what `viewer` says; null is silence). Dart, Kotlin and Python run the
same cases (`ask`, `answer`, `timeout` ops in `story_cases.json`).

On the phone (`Player` + `AskMenu`, `Gaze.kt`, `AskIcons.kt`): `Player` opens the menu and keeps the `Asking` pending on its own clock;
each loop it takes `AskMenu.takePicked()` (-> `answer`) or, when `closes` passes, `timeout` (`atEnd` if `closes` is the scene's end);
a jump or end in between closes the menu. With no head sensor (`AskMenu.available()`), or no menu, the default is taken at once.
The menu is part of `StereoRenderer` (`menu.update(dt)` each frame, `menu.drawEye` after the words). Options are flat panels fixed in the
world (`GazeLayout.place`: a row 27 degrees apart, squeezed to 70 degrees across for four, a stack 14.5 degrees apart, or a grid 27 across and 14.5 down, centred on
the way the viewer faces when they appear, pitch kept within 20 degrees of level; panels 2:1, up to 24 degrees wide), 4 lens-space
units away (`AskMenu.DIST`, about 1.6 m), drawn through the lens like `Words` (own shader: rounded plate, label/icon texture
512x256 made with a Canvas, brighter and 7% bigger when looked at). Only the reticle (a dot, which becomes a ring filling clockwise) is
head-locked. `Gaze` is pure: nothing is picked in the first 0.7 s; the ring fills over `dwell` while the look is inside the panel (a fifth bigger once it
is on it), drains 3 times as fast when it leaves, and the pick holds 0.35 s, lit, before the options fade. `Gaze.move`/`confirm` are the
controller's hooks (not wired to keys yet). A double tap (recenter) lays the options out again in front of the viewer. The head sensor
is started when the first menu opens (`HeadTracker.want`), so the zero ("straight ahead") of a story with a menu before its first 360
picture is where the viewer faced then. A pause or seek during the window loses the choice (the new player does not replay choices).
Test: `tools/hivesight-sender/make_test_recordings.py` makes `ask-tour.hivesight`; Gaze maths: `GazeTest.kt`.

Controllers (`Controls.kt`, `ControlsDialog.kt`, `HiveSightActivity.dispatchKeyEvent`): key events become a `ButtonIntent` (UP, DOWN, LEFT,
RIGHT, BACK, CONFIRM, RECENTER, MENU) through a key-code map kept in the `hivesight` prefs (`controls`; gamepad defaults, BACK/HOME/POWER
reserved, a press repeated within `DOUBLE_MS` counts once). While a menu is up, the direction intents call `Gaze.move`, CONFIRM `Gaze.confirm`;
otherwise they drive the player's controls, and in the app's own screens the intents become arrow/enter keys so Flutter's focus moves (the
selection outline follows the last key, not Flutter's highlight mode, which a gamepad never sets). Sticks and hat axes aren't read: gamepads send
DPAD keys. Not built: a tick sound on selection (haptic only), `anchor: picture` (pin an option to a direction in a 360 picture), preparing
the gazed option's video once the ring passes about half.

Authoring: the editor's choice form (`story_forms.dart`, `_askSection` and `_askOption`) writes `ask {window, dwell, layout, yaw, pitch, size}` (only what
differs from the defaults) and each option's `label` and `icon`; an option's own `yaw`/`pitch` are in the format and the checks but have no form. The
simulator panel (`story_editor.dart`) keeps `_simAnswers` ("scene@seconds" to an option index, -1 for silence) and gives
`StoryDraft.simulate` a `viewer`. `ConditionField(always: true)` shows the condition `true` as "Always". In Python, `Playback(viewer=)` takes a
function from the `Asking` and the scene to an option index (or None) and the MCP `simulate` tool's `viewer` maps "scene@seconds" (or "*") to an
option's label or icon, or "nothing".

## Conditions

`toy_count >= 2 and battery > 20`, `visits.intro == 0`, `not charging`. Facts: `name`,
`toy_count`, `toy_level`, `battery`, `charging`, `hour`, `minute`, `weekday` (1 Monday),
`session_s`, `elapsed`, `remaining`; the story's own `vars`; `visits.<scene>` (times entered).
A missing value fails every comparison except `!=`/`== null`. Text ignores case.

**How the picture arrives**: `transition {effect: cut|fade|dissolve|scene, s, sound_s?, toys_s?}` (0 to 60 s, the shape of a picture cue's) on a `goto`,
`gosub` or `loop` says how the target scene's first picture comes in. It *replaces* the transition of the picture cue the
scene shows at the arrival point (the last `picture` cue at or before `at`); with none, that cue's own transition is used.
`effect: scene` leaves the picture to the scene's own cue (the transition is only for the next two). `sound_s` and `toys_s`
(0 to 60, default 0) are how long sound and toys take to change over. Player.kt: the arriving `audio`/`audio_stop` cue at
the arrival point gets `fade_s` = `sound_s` (Sounds retires the old track by fading it, then stops it); a cut with `sound_s`
fades everything out (`Sounds.fadeOutAll`) instead of releasing it, and glides the audio settings (`mix.*`, `beats.*`) from their old values to the scene's start over the same time (`SettingsGlide`: numbers in a line; the beats' volume goes down or up from nothing, `beats.on` and `beats.source` switch at the end; a cue's `set`/`ramp` takes a setting out of the glide). Toys: Player keeps a `ToyState` of the levels it has sent
and, for the toys cue at the arrival point (set or stop), starts a `ToyGlide` (ToyGlide.kt, unit-tested) that steps the levels
along a line, at most five commands a second, and ends by sending the cue itself; a cut with `toys_s` and toys running glides
them down to a stop. A glide goes on into the next scene; any other toys cue ends it by taking over.
A fade goes out through black and in; a dissolve mixes the new picture over the old with nothing black. It is about the
picture only, not toys, sound or settings (`cut` is for those). Other actions (`end`, `return`, `continue`, `stop`) have none.

Planned: gaze choices (a `choice` cue's `ask` block: options the viewer looks at to pick, with a window and a dwell time). See the plan in the notes. Speech and head gestures are not planned.

## The story map editor

Guide, on a computer: Recordings → **New story**, **Open** on a story, or **Make interactive…** on a linear recording
(its timeline becomes the entry scene; `on_end: loop` becomes a scene that loops for ever, otherwise the scene ends the
story, so it plays as it did). Code: `app/lib/ui/guide/story_editor.dart` (the map), `story_forms.dart` (the forms),
`timeline_editor.dart` (a scene open in the timeline editor) and, with no widgets, `hivesight_story_edit.dart` (the
model and what it checks: `StoryDraft`, tested in `hivesight_story_edit_test.dart`).

- **The map**: scenes are boxes in columns by steps from the entry (drag to place them; positions are saved as `layout`).
  A solid arrow is how a scene ends (`next`); a dashed one comes from a cue in it (`jump`, a `choice`'s options and
  default). Ends, waits and returns are pills under the scene. Drag a box's round handle onto another scene to make the
  scene go there (onto empty space: a new scene). Ctrl+Z / Ctrl+Shift+Z undo and redo.
- **Inspector**: with nothing chosen, the entry scene and the story's variables (and what they start as). With a
  scene chosen: rename, open the timeline, duplicate, delete, move in the list, how it ends (goto, call, loop N times or
  for ever with what follows, return, End by name, wait; `cut` per jump; the place to start at is the start, a marker
  of the target scene picked from a list, or seconds) and its story cues, each edited in place: marker, set_var (set or
  add), jump, choice (options with conditions tried in order, and the default every choice must have).
- **Conditions** are checked as they are typed (`conditionError`), names nothing sets are flagged, and the names the story
  knows (phone facts, variables, `visits.<scene>`) can be inserted from a list.
- **Checks** are live in the bar: errors block Save (`StoryDraft.review`: the graph's own checks plus an option with no
  condition), warnings don't: a scene nothing leads to, a story with no End and no endless loop, a condition on a name
  nothing sets. Deleting a scene leaves what led to it as errors (shown as a red "No scene" pill) to be pointed elsewhere.
- **Simulate** (bottom panel) plays the story on a clock with the phone facts and the variables' starting values you set:
  Step goes to the next scene change, Run goes to the end (an endless story stops after an hour of story). The scene it is in
  is lit on the map; the log lists each scene change, variable set and the option each choice took; it says which End
  was reached, and which scenes were not visited. It plays the story as the player does (`StoryPlayback`).
- **Ends** (in the story panel, when no scene is chosen): every End the story writes, with the scenes and cues that lead to
  it. Click one to light a route to it on the map (a second click puts it out); the route is written out under it, with the
  conditions its choices were taken by. **Explore every path** (`exploreStory`, `hivesight_story_explore.dart`) plays the
  story as the player does but follows every option and default of every choice, whatever its condition, tracking the
  variables, visit counts, loops and calls, and says for each End (and each place the story would wait, or go round for
  ever) whether the phone facts set under Simulate really get there (green) or only other facts do (amber, with the
  conditions needed), and which scenes no path enters. Changing a fact, variable or starting visit forgets the result.
  Time doesn't matter to it, only the order of the cues; a story with over 20 000 states is cut short and says so.
  Before exploring, a route is found from the arrows alone (`staticRouteToEnd`). The runner's `copy()` and `stateKey()`
  exist for this; the Vessel's player doesn't use them.
- **Simulate's counters**: "Now" lists the variables, `visits.<scene>` and loop passes as the run goes; "Visits, starting as"
  sets how many visits a scene counts as having before the story begins, to test a later-visit path directly.
- **A scene in the timeline editor**: double-click it (or Open the timeline). The editor works as for any recording, with
  a **Story** tab to add marker, set_var, jump and choice cues at the playhead, and flags for them on the ruler (click one
  to edit it, drag it to move it; they are cues, not clips, and shift with Cut and Trim). Ctrl+C, Ctrl+X and Ctrl+V (and
  the right-click menu of a clip or a cue's flag; empty space on the tracks has one with Paste) copy, cut and paste the selected clips or the selected cue at the playhead; what was copied is
  kept for the whole app (the menus' Paste puts it where you right-clicked, Paste at the playhead and Ctrl+V at the playhead), so a clip or cue can be pasted into another scene (a clip only where its file is in the
  recording). "Back to the story map" hands the timeline back
  (and any files added); nothing is written until the map is saved. A scene's `end` cue only sets how long it is: the
  story's own exits say where it goes (the player ignores it in a story).
- **Saving** writes a signed story through `writeStoryRecording` (the story's files shared by all its scenes), as a new
  file or over your own. Trim (at save, or later in the manager) cuts each video once, to the part any scene uses (`trim.py`'s `trim_timelines`); the picture showing when a scene ends is cut a transition longer, and kept whole if some scene starts with no picture of its own (it carries the last one on).
- **Limits**: a scene is still a timeline, held to the same checks as any recording's (`TimelineDoc.problems`: settings
  a recording may set, toys, media), and the player still applies the settings, light-pulse consent and toy permissions
  to every scene. Nothing in the editor can write a cue that gets round them, and a branch can't either.

## What the phone does

`Player.kt` plays one scene at a time on a clock that restarts in each scene (so `position` and `duration` are
the scene's), and asks the runner what a `jump` or `choice` cue, or the scene's end, leads to.

- **Seamless videos**: a moment before the exit it is going to take (2.5 s before the next `jump` or `choice` cue, or the
  scene's end; `Player.prime`), the player asks the runner where the exit would go now (`peekCue`, `peekEnd`: no
  visit, call or loop pass is counted) and gets the first picture there ready, if it is a video (`Pictures.prepare`). The
  video is decoded to the idle picture, holds on its first frame (its sound waits) and the scene's `picture` cue then
  finds it: a cut shows it on the very frame of the jump (no black), a fade or dissolve starts from it. For a choice only
  the option the facts pick now is prepared; if the story goes another way (a variable changed meanwhile, another option)
  the prepared video is dropped and the jump takes the usual path, with a gap of 0.1 to 0.3 s. Nothing but the picture
  is touched, so every limit holds as before. On the phone tested (S911U) two decoders run at once, an 8K HEVC beside
  another 8K HEVC included; a third is untested, so a choice does not prepare more than one. A `cut` jump's black clear
  waits 0.4 s for a prepared video to be taken (so it doesn't flash black first). A first picture that is a still is prepared
  too, by decoding its file on a thread of its own (`Pictures.prepareStill`): a big 360 still takes a good part of a second to
  decode, and the picture cue that shows it then finds the bitmap done (it waits for one still being decoded rather than
  decoding it twice). One still at a time, dropped after 1.5 s if nobody takes it; the GL upload still happens when it shows.
- **Carry on** (the default): the new scene's events and clock replace the old ones and nothing else
  happens. Sound, toys, settings and ramps go on; the new scene's cues change what they say. The new scene's
  `start` block is *not* applied (it is the state a scene starts a recording with); say what a scene needs at
  its start in cues at `t: 0`.
- **A jump to a place** (`at` after the scene's start, a marker or seconds): what the scene's own cues before it
  said is brought up first (the same catch-up a pause or seek uses) *without* stopping anything they say
  nothing about. So jumping to a marker in `core` shows `core`'s words, picture, sound, toys and settings as
  they are at that point, and what `core` did not touch goes on. This settles the open question from phase 1:
  the earlier cues are not skipped. Cues that only run the story (`set_var`, `jump`, `choice`) are never run
  again by a catch-up, so a variable set before the marker is not set by jumping past it.
- **`cut`**: stops sound and toys, clears words and the picture, puts the settings back, applies the scene's
  `start`, then does the same catch-up.
- **Limits hold whatever a branch does**: every scene sets settings through `Params` (the light pulse only with the
  Vessel's consent), and toys through the app's permission checks and the unit's lease, exactly as a single
  recording does. A scene cannot reach past them, and a jump does not reset them.
- **An `end` cue in a scene** (the timeline editor always writes one, at the scene's length) only counts towards the
  scene's length in a story; in a recording of one scene it ends it, as before.
- **The end**: an End, or a scene with no way out, finishes the recording like a plain one's last cue (fade out,
  the End screen); `on_end: loop` applies only to a recording of one scene. A story that loops for ever has no end.
- **Pause, seek and resume** (long press) keep the story's place: the runner, with its variables, visits and calls,
  lives in the view across them, and the new player picks the scene up where it was paused. A seek into the scene
  does not run the story cues it passes. "Carry on from" is not offered for a story (no saved place). Beginning
  again (the loop setting) starts the story afresh.
- Conditions read the phone's facts as they are when the cue is reached (`Vars.storyFacts`).

## The same logic in Python

The authoring tools (`tools/hivesight-sender/story.py`, used by `authoring_story.py` and `recording.build_story`) hold a port of the
conditions, the actions' checks, `StoryGraph.validate`, the runner and the playback, so a story can be checked and simulated
without the app. The Dart, the Kotlin and the Python all run `app/test/story_cases.json`; see
[Making recordings offline](hivesight-authoring.md#stories). The user's guide is [Stories](../hivesight/stories.md).

## Preview and checking in the Guide

The simulator's log says how each jump's picture arrives (a dissolve or fade and its length); the preview draws a scene from
its own cues and so doesn't show the mix itself, only the phone does.

`StoryPlayback` (`hivesight_story_play.dart`) plays a graph on a clock the caller drives: `advance(seconds)` or
`run()`, with `facts:` and `vars:` to override what conditions see and test a path. `log` says where it went; the
scene's picture at the moment is `previewAt(doc, t)`. A carry-on jump is drawn as a cut (the preview draws a
scene from its own cues; the phone carries on). `Recording.storyGraph()` reads and validates a story: errors
refuse it to play.

### Story variables in words

`Vars.storyVars` (Kotlin) holds a copy of the runner's variables, published by `StoryRunner.onVars` on every `setVar` (which an option's `set` also uses) and once when a `Player` is made; `Vars.begin` clears it. `Vars.render` gives a story variable precedence over a built-in of the same name, and the words cue's existing four-times-a-second refresh keeps it live. In the Guide, `storyWordsVariables` (hivesight_vars.dart) is set by the timeline editor's build to the story's variables and their start values: it stops them being flagged as unknown and feeds the preview.
