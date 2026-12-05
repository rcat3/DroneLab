# Interactive HiveSight recordings (stories)

A recording can be a graph of scenes, like a choose-your-own-adventure book. Each scene is an
ordinary timeline; `graph.json` says which scene starts and how each one is left. A recording
with no `graph.json` is one scene. Code: `app/lib/comm/hivesight_story.dart` (graph, runner,
checks) and `hivesight_condition.dart` (the condition grammar). The phone's player is `hivesight/Story.kt`
(the same logic, tested with the same cases: `StoryTest.kt`) and `Player.kt`. Manifest `requires` has `branching`.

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
`make_test_recordings.py` makes a test story). A story is not editable in the timeline editor yet:
`Recording.timelineText()` refuses, and the manager's edits are for single timelines.

## Leaving a scene

An action is in a scene's `next` (the scene played to its end) or in a cue (the scene got there).

| action | meaning |
|---|---|
| `goto {scene, at?, cut?}` | go to another scene. `at` is seconds or a marker's name |
| `gosub {scene, at?, cut?, then?}` | play a scene and come back: to where the call was made, or to `then` (needed when called from a scene's end) |
| `return` | leave a scene that was called |
| `loop {scene?, count?, then?}` | go round again (to `scene`, this one by default) until this exit has been reached `count` times, then `then`. No `count`: for ever, a story with no end; the Vessel leaves when they want |
| `end {name?}` | The End. A story can have several |
| `stop` | wait where it is (a scene with no `next`) |

**Jumps carry on by default**: sound, toys and settings continue from where they were and the
new scene's cues change what they say, so one scene flows into the next. `cut: true` stops
them and sets the target up as if it had played from the start.

## Cues

`marker {name}` (a place to jump to), `set_var {name, value | add}`, `jump {do}`,
`choice {window?, options: [{when, do}], default}`. A choice must have a default (silence,
timeout). The first option whose condition holds is taken.

## Conditions

`toy_count >= 2 and battery > 20`, `visits.intro == 0`, `not charging`. Facts: `name`,
`toy_count`, `toy_level`, `battery`, `charging`, `hour`, `minute`, `weekday` (1 Monday),
`session_s`, `elapsed`, `remaining`; the story's own `vars`; `visits.<scene>` (times entered).
A missing value fails every comparison except `!=`/`== null`. Text ignores case.

Later phases: head/IMU, speech (`in.*` inputs, answer windows). See the plan in the notes.

## What the phone does

`Player.kt` plays one scene at a time on a clock that restarts in each scene (so `position` and `duration` are
the scene's), and asks the runner what a `jump` or `choice` cue, or the scene's end, leads to.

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
- **The end**: an End, or a scene with no way out, finishes the recording like a plain one's last cue (fade out,
  the End screen); `on_end: loop` applies only to a recording of one scene. A story that loops for ever has no end.
- **Pause, seek and resume** (long press) keep the story's place: the runner, with its variables, visits and calls,
  lives in the view across them, and the new player picks the scene up where it was paused. A seek into the scene
  does not run the story cues it passes. "Carry on from" is not offered for a story (no saved place). Beginning
  again (the loop setting) starts the story afresh.
- Conditions read the phone's facts as they are when the cue is reached (`Vars.storyFacts`).

## Preview and checking in the Guide

`StoryPlayback` (`hivesight_story_play.dart`) plays a graph on a clock the caller drives: `advance(seconds)` or
`run()`, with `facts:` and `vars:` to override what conditions see and test a path. `log` says where it went; the
scene's picture at the moment is `previewAt(doc, t)`. A carry-on jump is drawn as a cut (the preview draws a
scene from its own cues; the phone carries on). `Recording.storyGraph()` reads and validates a story: errors
refuse it to play.
