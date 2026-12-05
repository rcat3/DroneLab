# Interactive HiveSight recordings (stories)

A recording can be a graph of scenes, like a choose-your-own-adventure book. Each scene is an
ordinary timeline; `graph.json` says which scene starts and how each one is left. A recording
with no `graph.json` is one scene. Code: `app/lib/comm/hivesight_story.dart` (graph, runner,
checks) and `hivesight_condition.dart` (the condition grammar). Manifest `requires` gets `branching`.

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
