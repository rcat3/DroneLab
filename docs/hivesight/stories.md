# Stories

A [recording](recordings.md) can branch.  A **story** is a recording made of **scenes**, like a choose-your-own-adventure book: each scene is an ordinary timeline, and the story says which scene starts and where each one goes next.  What the Vessel's phone knows (how many toys are connected, the battery, the time of day), or what has happened so far in the story, can decide the way.  Back to [HiveSight](README.md).

The Vessel plays a story the way they play any recording: they open it, agree to what it uses, and it runs by itself.  They don't see a menu; the branches are decided by the story.  A story can have several endings, or no ending at all: one that goes round for ever plays until the Vessel leaves.

A story needs a phone with an app new enough to follow one (the recording says so, and an older app refuses it before it plays).  Its timeline limits are the same as any recording's: see [Limits that always hold](#limits-that-always-hold).

## Making one

**In the editor.**  On a computer, in the Guide's *My recordings*: **New story** starts one, **Open** on a story edits it, and **Make interactive…** on an ordinary recording turns it into a story whose one scene is that recording.  The *story map* shows each scene as a box with arrows between them; drag from a scene's round handle onto another scene to make it go there.  The mouse wheel zooms the map, dragging empty space moves it, and the buttons in its corner zoom, go back to 100% or fit the whole story.  An arrow that carries on has a soft band under it; an arrow that cuts has a short bar across it.  Double-click a scene to open its timeline in the usual editor (it has a **Story** tab for the story cues).  *Simulate* plays the story on a clock so you can check it without a headset.  The details are in [Recordings](recordings.md#edit-one) and the [developer notes](../development/hivesight-interactive.md#the-story-map-editor).

**With an AI or a script.**  The [authoring server](ai-guides.md#making-a-recording-from-an-idea) has the same tools: it makes a story with `new_story`, adds scenes, says how each is left, checks it, runs it with different facts, previews a scene and saves it, signed with your key.  It can open a story you made in the editor, too, and change it, saving the result as a new file.  Ask for what you'd like ("a story that opens with a short induction, then goes the toys way if a toy is connected and the plain way if not, and comes round to one of two endings"), and then open the file in the editor to look at the map.

**By hand**, if you like: the file is `graph.json` and one timeline per scene.  See the [developer notes](../development/hivesight-interactive.md).

## Scenes and markers

A scene is a timeline of its own: pictures, words, sound, toys and effects, with the usual [editor](recordings.md#edit-one).  Its length is where its last cue ends.

A **marker** is a named place in a scene.  Other scenes can jump straight to it ("start the next scene from `deep`"), so one scene can hold a whole piece with several ways into it.

## Leaving a scene

A scene is left in one of two ways: it **plays to its end**, and then its exit is taken, or a **cue** in it is reached (a *jump* or a *choice*), and the cue's action is taken part way through.  Both use the same actions:

| Action | What it does |
|---|---|
| **goto** *scene* | Go to another scene.  Optionally from a place in it (seconds, or a marker's name). |
| **gosub** *scene* | Play another scene and come back: to where the call was made, or to what you say to do *then* (a call made at a scene's end needs one). |
| **return** | Leave a scene that was called. |
| **loop** | Go round again (to this scene, or another) until this exit has been reached *count* times, then do *then*.  With no count it goes round for ever: the story has no ending and the Vessel leaves when they want to. |
| **end** *name* | The End.  A story can have several, each with its own name. |
| **stop** | Wait where it is (a scene with no exit does this). |
| **continue** | Keep playing the scene as it is, with nothing swapped.  For a choice or a jump only: "if no toys are connected, change nothing". |

### Carrying on, or cutting

A jump **carries on** by default.  Sound, toys, settings and glides go on from where they were, and the new scene's cues change what they say, so one scene flows into the next: the music keeps playing, a toy keeps its pattern, the spiral keeps turning.  A jump to a place in a scene also brings up what that scene had said earlier (its words, picture and so on, as they are at that point), without stopping what it said nothing about.

**Cut** is the other way: it stops the sound and toys, clears the words and picture, puts the settings back, applies the scene's own starting state and sets the target up as if it had played from the start.  Use it when a scene must look as you made it whatever came before.  On the map a carrying-on arrow has a soft band under it, and a cutting one a short bar across it.

A scene's *start* settings are used for the first scene, and on a cut.  Anything else a scene needs at its start belongs in cues at 0 seconds.

### How the picture arrives

A goto, gosub or loop can say how the new scene's first picture comes in: **cut** (straight), **fade** (out through black and in) or **dissolve** (the new picture mixes over the old, nothing black), with a time of 0 to 60 seconds.  It replaces the transition of the picture cue the scene shows at that point; with none given, that cue's own is used.

### How the sound and toys change over

The same transition can also give the sound and the toys time, in seconds (0 to 60; 0 means the scene's own cues decide, as before):

- **Sound**: the music crosses over to the music of the arriving scene (the old fades out while the new fades in over that time), and a voice is replaced the same way.  On a **cut** with no new music, the old sound fades out over that time instead of stopping at once.  On a cut the **binaural beats, noise and volumes** glide too: from what they were to what the arriving scene's start sets, over the same time (beats that the new scene doesn't use fade out; ones it starts fade in).  On a jump that carries on they keep going as they are, and the scene's own `set` and `ramp` cues change them.
- **Toys**: they glide from what they were doing to what the arriving scene says first (a toys cue at the arrival point), a step at a time, instead of jumping.  On a **cut** with no toys cue there, they glide down to nothing instead of stopping at once.  A toys cue later in the scene happens when it says, as always.

In the editor these are two more fields under *On arrival*; leave the picture on *As the scene says* to change only the sound or the toys.  Settings (the spiral, the pulse) are not faded: their own glides do that.  A video that comes next is made ready a couple of seconds before the exit, so a plain cut between two videos doesn't flash black.

## Choices and conditions

A **choice** cue has a list of options, each with a *condition* and an action, and a **default**.  When it's reached, the first option whose condition is true is taken; if none is, the default is.  The default is required, so a choice can never stall.

A condition is a short sentence about things the story knows:

- `toy_count >= 1`
- `battery > 20 and not charging`
- `visits.intro == 0`
- `rounds >= 3 or name contains "sam"`

You can use **and**, **or**, **not** (also `&&`, `||`, `!`), `==`, `!=`, `<`, `<=`, `>`, `>=`, **contains**, brackets, numbers, "text", true and false.  Text ignores case.  A value that isn't known never takes a branch by accident: every comparison with it is false except `!=` and `== null`.

What a condition can look at:

| Name | What it is |
|---|---|
| `name` | The Vessel's name (missing if they haven't one) |
| `toy_count` | How many toys are connected |
| `toy_level` | The toys' present level (missing if none) |
| `vibe_count` | How many Vibe toys this Guide (or the recording's author) could use right now |
| `estim_count` | 1 if the E-stim box could be used right now, else 0 |
| `has_vibe`, `has_estim` | True when the matching count is above 0, so `has_estim` or `not has_estim` reads well in a condition |
| `battery`, `charging` | The phone's battery percent, and whether it is charging |
| `hour`, `minute`, `weekday` | The time of day, and the day (1 is Monday) |
| `session_s` | Seconds since the session began |
| `elapsed`, `remaining` | Seconds played and left of the recording |
| your own variables | See below |
| `visits.<scene>` | How many times that scene has been entered |

The toy counts mean *could be used now*: connected, switched on in Permissions, allowed for this Guide or author, not ignored (*Ignore toys*, *Join without toys*) and not stopped by the wearer's STOP.  A recording played without *Use my toys* sees 0.  `toy_count` still counts every connected toy.  `{{vibe_count}}` and `{{estim_count}}` work in words too.

The phone's facts are read when the cue is reached, on the Vessel's phone, and the story doesn't send them to the Guide.

## Asking the viewer

A choice normally decides by itself, from facts.  Switch on **Ask the viewer** and it is put to the person in the headset instead: the options appear in front of them, and they pick one by **looking at it**.

- **The question**: switch on **Show a question above the options** to write what is being asked (up to 200 letters).  It sits above the options and stays put with them, unlike words, which follow the head.  It can show variables as words do, e.g. *You have {{score}} points. Go on?*, filled in when the menu appears.  Leave it off when someone in the picture asks.
- **What they see**: each option whose condition is true is shown as a panel with its words and/or one small picture (yes, no, left, right, up, down, door, heart, star, stop, play, question).  An option whose condition is false is not shown, so a choice can offer "Go back" only after a first visit.  Up to four options, with words of up to 32 letters.
- **How they pick**: they keep their gaze on a panel and a ring fills; when it is full the option is taken.  Looking away lets the ring drain.  How long it takes is **Look for** (2 seconds unless you change it, 0.5 to 10).  Nothing is picked in the first moment the panels appear, so a glance on the way past doesn't count.
- **Layout**: **Side by side**, **One above another** or **Grid** (two panels across, rows below; with three options the last one sits alone in the middle).  The panels are laid out where the viewer is facing when they appear, and stay put in the room while they look around.  Double-tapping the phone (re-centring) puts them in front of the viewer again.
- **Where they sit**: if the choices would cover a character or whatever else the story puts in front of the viewer, move them.  **Up** and **Right** (degrees, negative for down and left; up to 45 and 90) shift the whole group from straight ahead, so *Grid* with *Up* at -30 sits well below the eye line.  **Size** (0.5 to 1.5, 1 unless you change it) makes the panels smaller or bigger, and their spacing with them.  The editor's preview shows this roughly; the headset is the real test.  An individual option can also be nudged with its own `yaw` and `pitch` in the authoring server.
- **If nobody answers**: the scene carries on playing while the options are up.  When the **Window** (8 seconds unless you change it, up to 600) has passed, or the scene ends first, the **Otherwise** is taken, as with any choice.  If there is no head sensor, or no option is on offer, the Otherwise is taken at once.  Give it a real way on, or *keep playing*.
- **With a controller**: the same choice can be answered with buttons.  The direction buttons move a highlight between the options and **Select** takes the one highlighted; **Select** while looking at an option takes it at once.  The other intents are **Back**, **Menu** (opens the player's controls: on the phone's screen, or in the headset as panels picked with the controller only) and **Face forward** (the same as double-tapping).
- **Choosing the buttons**: the defaults suit most gamepads (D-pad and A, B, Y/X, Start; L1 and R1 for left and right).  To change them, open the HiveSight settings on the phone and choose **Controller buttons…**: press *Set* next to an intent, then the button you want; *Test controller* shows what a button sends.  Anything that sends key presses can be used (a gamepad, a keyboard-mode remote, a Bluetooth keyboard), and the same buttons move around the app's own screens, with a pink outline round what is selected.

In the editor, the choice's form has the switch at the top.  Each option gets a **Shown as** field and an **Icon**, besides its condition (**Offered when**: write *Always* for an option that is shown whatever the facts) and where it leads.  In **Simulate**, *The viewer, when asked* lists each such choice and says what the simulated viewer does at it: picks the first option on offer, looks at one you name, or says nothing so the Otherwise is taken.  The authoring server's `add_events` takes the same `ask` block, and its `simulate` takes `viewer` answers.

## Variables and counters

A story can have **variables**, each given a starting value (a number, true/false or short text) in the story's settings.  A **set variable** cue changes one: it can *set* it to a value, or *add* a number to it.  A name can't be one of the phone's facts above or start with `visits`.

A variable can be shown in **words**: write it in double braces like the other words variables, e.g. *Score: {{score}}* or *You went {{path|nowhere}}*.  It is filled in on the phone and keeps up while the words are on screen, so a number you add to in the scene shows the new value within a moment.  Whole numbers show without a decimal point, and a variable with no value shows its fallback.  If a story variable has the same name as one of the built-in ones (`date`, `time`, `now`, `guide`...), the story's wins.  The editor's preview shows the variable's starting value.

A choice can remember what was picked: switch on **Also set a variable** in an option and taking that option sets (or adds to) a variable, just as the cue does, before it goes on to where it leads.  Do this in an asked choice to keep the viewer's answer for later (*path = left*) and have a later choice or scene branch on it.  Only the option taken does it; if nobody answers, the Otherwise runs and no variable is touched.

A scene's **visit count** (`visits.hub`) goes up each time it's entered, so a choice can take a different way the second time round without a variable.  A **loop** counts its own passes.  Loops and visits are the easy way to say "three times round, then on".

A tip: a variable that only ever goes up, used in a condition inside a cycle, is a story that never repeats itself.  That's fine to play, but it makes *Explore every path* (below) unable to close the story up.  Count with `visits` or a loop's count where you can.

## Calls and loops

- A **gosub** is a call: *bridge* can be played from several places and come back to each.  A call can call, up to 16 deep.
- A **loop** with a *count* plays the scene that many times in all, then does its *then*.  Without a count, the story goes round for ever.

## Ends

Every story should either end, or loop on purpose.  An **end** action finishes the recording like the last cue of any recording (it fades out and shows *End of Recording*), and a story can have several ends with different names.  The editor lists them: *Ends* in the story panel shows which scenes and cues lead to each.

## Checking a story

- **Live checks**: the editor shows errors as you work, and won't save a story with an error: a goto to a scene or marker that isn't there, a choice with no default, a condition that doesn't parse, a *keep playing* at a scene's end.  Warnings don't stop you: a scene nothing leads to, a story with no End and no loop, a condition on a name nothing sets.
- **Simulate**: plays the story on a clock with facts you choose (for example `toy_count` 0, then 2) and variables and visit counts to start from.  It logs each scene change and what each cue did, says which End it reached and which scenes it never visited.  The authoring server's `simulate` does the same.  Run it with different facts to take every branch.
- **Explore every path** (in the editor's story panel): follows every option and default of every choice whatever its condition says, and tells you for each End whether your facts really get there or only other facts do.
- **On the phone**: the best check.  A simulation and the phone's player follow the same rules, but the pictures, sound and toys are the phone's.

## Limits that always hold

A branch can't get round the rules.

- Every scene is a timeline, held to the same checks as any recording's: the settings a recording may set, the toys, the media.
- The phone applies its limits to every scene, whatever path got there: the light pulse still needs the Vessel's consent, the toys still need their permission, and a jump doesn't reset either.
- The authoring server also holds the light pulse to 3 Hz **across jumps**: because a jump carries on, a pulse one scene turns on keeps running into the next, so if any scene turns it on, no scene may set its rate above the limit.  And it warns about a scene that can end the story with a toy still running.
- A story can be paused and resumed as any recording can, and keeps its place while it is open, but the app doesn't offer *Carry on from* for one later: it has no saved place to come back to, so playing it again starts it afresh.

## A worked example

The test story that comes with the sender, `story-tour`, uses every action and every kind of transition on plain colors, in ten short scenes.  With no toys connected: it opens (*intro*), dissolves into a *hub*, which on its first visit calls *detour* (a gosub with a fade) and comes back, goes round the hub again, takes a dissolve into *loopy* which plays twice (a loop), returns to the hub, and on the third visit goes by a fade to a marker in the *finale*, which calls *bridge*, goes on to *outro*, calls *bridge* once more and ends **plain**.  With a toy connected the first choice takes the *toys* scene instead, and the story ends **with toys**.  A branch for a name nobody has leads to a scene that loops for ever.

To make it: `python3 tools/hivesight-sender/make_test_recordings.py OUT_DIR`, then open `story-tour.hivesight` in the editor to see its map, or import it on a phone.

For how it is stored and how the phone follows it, see [Interactive recordings](../development/hivesight-interactive.md) in the developer notes.
