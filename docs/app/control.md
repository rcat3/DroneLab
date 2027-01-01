# HiveMind Control

HiveMind Control runs parts of other drones' units, through those units: over the server or over direct mode, wherever they are.  It has areas: **Toys**, their [Vibe toys](../features/toys.md) and their [E-stim](#e-stim) box (machines are planned), and **Display unit**, words and pictures on their [display](text.md#their-display), and sounds from their unit's speaker.  It only works on what their wearers have allowed you (see [Permissions](permissions.md)); if they haven't, your first command asks them.

<img src="../images/app/control.png" width="300" alt="Toys, to everyone in a channel: the Vibe tab, STOP, and Levels for V1 to V4">

Back to [the app](README.md).  Running *your own* toys is on your unit's [Toys](../features/toys.md) feature, or the [Remote](remote.md) tab's *Toys*; which channel each of your toys follows is in [Setup: Pairing and Mapping](#setup-pairing-and-mapping).

## Sending

The **HiveMind Control button** (a remote) at the top of a [Text](text.md) conversation opens a menu of what you can control, by area: under *Toys*, **Vibe**, their toys, and **E-stim**, their e-stim box; under *Display unit*, **Display**, words or a picture on their display, and **Sounds**, a sound from their speaker.  It's for whoever that conversation is with, which it says at the top.  From a person's conversation it's their unit, sent both ways they can be reached (their unit does each once, by whichever way it allows); from a channel's, the units of everyone in it, if the channel [takes commands](#commands-to-a-channel).  *Broadcast*, to everyone who can hear you, carries texts only: nobody can set off everyone's toys at once.

<img src="../images/app/control_menu.png" width="300" alt="The HiveMind Control menu in a conversation: Vibe under Toys, Display and Sounds under Display unit">

For one person, what they don't let others control is grayed out: they've set it to *Nobody*, or for Vibe, have no toy connected, or for Sounds, have a unit without a speaker.  Each unit says what it lets others control (see [What others see](permissions.md#what-others-see)).  In a channel, everything is, as each person in it may allow different things.

The **Control** button on someone's card, from the [Voice](voice.md#whos-there) list, opens the same choice as a screen, by area: each one, whether anyone can control it or only people they allow, and what's grayed out.

<img src="../images/app/control_choose.png" width="300" alt="HiveMind Control, to one person: Vibe under Toys, Display and Sounds under Display unit">

## Toys

Picking **Vibe** opens *Toys*.  Along the top are the classes of toy: **VIBE** and **E-STIM** (grayed out unless they've set it up), with *MACHINE* grayed out until it comes.  Below them is **STOP**, always in reach: it stops everything on their toys at once, vibes and E-stim, levels, patterns and reactions, and says *STOPPED* once it's gone.  On your own toys it's your STOP: it also holds commands off until you allow them, and turns into **TAP TO ALLOW** (see [Who can control your toys](#who-can-control-your-toys)).

Vibe toys are run by **channel**, **V1** to **V6**, not by toy.  Each person chooses which of their own toys' outputs follow which channel (in their [Setup: Pairing and Mapping](#setup-pairing-and-mapping)), so V1 may be a vibrator for one person and a rotator for another, and everyone in a channel takes the same commands whatever toys they have.  V1 to V4 show to start with; **More channels** shows V5 and V6.  For one person, the app knows which channels their toys follow: those with nothing on them are grayed out, and V5 and V6 show by themselves if they use them.

**Follow along on my toys**, under the classes, shows while your own unit has Vibe toys connected and mapped.  Checked, your toys do what you send, on the channels you mapped them to, STOP included: start it mid-way and they join in at what's playing, uncheck it and they stop.  Channels the person you're sending to has nothing on stay grayed out, but can be moved for your own toys.  It's kept for next time.

The Vibe tab has three sections:

- **LEVELS**: a slider for each channel, from 0 to 20.  20 is each output's top, whatever it is.  Tap channel names to **gang** them: moving any ganged slider moves them all to the same level, sent as one command, so they change at the same moment.  Tap a name again, or **Ungang all**, to take them out.  A grayed-out channel can't be moved or ganged, unless your own toys follow along on it.  The levels also set how high Patterns and React go.
- **PATTERNS**: plays a pattern, in step, on the channels picked under *ON* (all those shown, to start with): the six built-in ones (*Wave*, *Pulse*, *Heartbeat*, *Climb*, *Surge*, *Wander*), then under *YOURS* the ones you've made and starred in [Vibe Patterns](patterns.md), which go to their unit along with it.  A pattern with several rows plays its first row on the first channel picked, and so on.  *SPEED* runs them from 25% to 300%, on the channels picked.  Changing the speed or a level while a pattern plays keeps it where it is, rather than starting it again.
- **REACT**: the channels picked under *ON* follow **their own** voice or movement, as their unit senses it: *VOICE*, *MOVING*, *STILL*, *MOTION* or *TILT* (see [React to](../features/toys.md) for what each does).  It keeps going until it's changed or stopped.  Tap the one that's on to turn it off: channels with no pattern left go back to 0.

<img src="../images/app/control_groups.png" width="300" alt="Patterns with Two groups on: group B, on V3, plays Pulse, while group A plays Wave on the other channels">

**Two groups**, above *ON* in Patterns and React, splits the channels into **GROUP A** and **GROUP B**, each with its own pattern, speed and reaction: say a slow *Wave* on V1 and V2 while V3 follows their *VOICE*.  Pick a group, then its channels; a channel is in one group at a time, and moving one into a group gives it that group's pattern, speed and reaction.  A dot on a group's tab means it's playing or reacting.  Turning *Two groups* off puts group B's channels back with group A's.

What you set stays set on their toys until it's changed or stopped, even once you've closed it.  Each command is noted in your conversation with them, and in theirs with you, with its channels: *set your toys on V1+V2 to 8*.  Each one is sent again a moment later, in case the first was lost.  Over the server, it needs a Mumble server from version 1.4 on.

## E-stim

Picking **E-stim** opens the same *Toys* page on its **E-STIM** tab, for someone who has a DG-LAB Coyote 3 box connected to their phone, has [set their own limits](#setup-e-stim) this time, and has allowed you.  You never send a strength.  Everything you send is a share of **their** range, from their own lowest and highest setting, so 100 % is the most they chose, and nothing you send can go past it.

- **A** and **B**: buttons for each channel, **−5 −1 +1 +5**, from 0 to 100 %.  There's no slider to slip on: one press is one step.  The level climbs at the rate they chose, so a high level takes a moment to arrive.
- **PRESET**: the shape that plays: *Waves*, *Stroke*, *Climb*, *Combo*, *Intense*, *Rhythm*, *Toggle*, *Orgasm*, *Random 1*, *Random 2* and *Torment*, the same set the MK-312 box has, though they won't feel identical on a Coyote.  The presets run on their phone, so they play the same whatever you send them with.
- **EFFECT**: the preset's speed, like turning the MK-312's multi-adjust dial clockwise: more is faster, and it rests at 128 (0 to 255).  Buttons again, **−10 −1 +1 +10**, as a slider is hard to set exactly.
- **STOP** is the same one on both tabs: it sets both channels to 0, stops the pulses and stops their vibes too, and is sent again a moment later in case the first was lost.  On your own toys, if the E-stim box isn't connected or your limits aren't set, a notice at the top says so, with **CONNECT** or **SET LIMITS** to take you to Setup → E-stim.

Changing the preset cuts the old one at once, and the new one fades in over a couple of seconds.  Changes go out as you press, at most every third of a second, and again a moment after the last.  What you set stays on their box until it's changed or stopped.  They're noted in your conversation like the other commands: *set your e-stim to 40 % and 40 %*.  E-stim goes by their phone, which runs the box: over the server, or over [direct mode](../features/comms.md#direct-mode) when their phone is connected to their unit, which passes it on.  Direct mode is slower than the server.

## Display unit

Picking **Display** puts words or a picture on their unit's display, for a while or until they move on: see [Their display](text.md#their-display).

### Sounds

Picking **Sounds** plays a sound from their unit's speaker: one of your [recordings](record.md), with your voice effect, or a sound file (WAV, MP3 or FLAC) from your phone.  Pick one and tap **Send**.  ▶ beside a recording plays it on your phone first.

- It plays **once**, as it comes, over whatever their unit is playing, which carries on after.  By default nothing shows on their display, but **On their display** can pick a [Sound Visualizer](../features/visualizer.md) style to bring up while it plays, showing just that sound, and their unit goes back to what it was showing when the sound ends.  It plays at **their** volume: you can't make it louder.
- It plays for **10 seconds** at most.  Recordings longer than that are grayed out: switch on [Stop at 10 s](record.md#recording) in Remote → Sound → Recording to make one that fits.  A longer sound file is cut off after 10 seconds.
- It's kept on their unit, as a track at the end of its [Sound](../features/sound.md#sounds-from-others) player, for them to play again or delete.
- It goes **over the server only**, as it's too big for direct mode.  A recording, or a 16-bit WAV file, is made small on the way (about 60 KB for 10 seconds), and made loud, to about the level of a song: recordings come at HiveMind's level, which the unit's player would play far quieter than the voice effect.  An MP3 or FLAC file goes as it is, so it must be small enough already, 96 KB at most, less if the server's limit for pictures is lower, and plays as loud as it was made.  A file that can't go says why under the list as soon as it's picked.
- Someone on plain Mumble (not DroneLab) sees a small pink speaker and *🔊 A sound for DroneLab units*: the sound travels inside that picture, and only DroneLab plays it.

## Taking turns

When several people send to the same person, the one who owns the toys decides how they [take turns](permissions.md#taking-turns): everyone at once, or one at a time (or a few at a time), until they leave or for a set time.  On a page for one person, a line under STOP says where you stand: **You're in control**, **Free: the first command takes it**, **Alice is in control**, or **Stopped by Alice. Waiting for them to allow commands**.  While someone else is in control, the controls are grayed out, and they come back when the turn is free.  The same line is on the Display and Sounds sheets.  If you aren't allowed yet, it says so, with **Ask for permission**, which makes a request on their phone, and shows *Asked ... Waiting for an answer* until they answer.

STOP is the exception: it works for anyone they've allowed (unless they've turned that off), whoever is in control, and takes no turn.  It stops their vibes and their E-stim.  Their own STOP also locks commands out, which shows as *Stopped by ...*, until they allow them.

The same rules work over [direct mode](../features/comms.md#direct-mode) and the server, and for the toys the phone runs on its own.  Over direct mode it's a second or so behind the other person, as everything goes by radio.

## Watching someone's toys

A page for one person doesn't only show what *you* sent.  While it's open, it follows what's set on their toys, whoever set it: the levels, the patterns, each group's speed and reaction, E-stim's A and B, preset and effect.  When someone else changes something, your sliders and buttons move to match, and nothing is sent when they do.  It leaves alone what you're holding, and for half a second after you've sent something, so your own change doesn't jump.  Closing the page stops it.  Each person's phone or unit only tells those with a page open, and only the names of those in control.

**Batteries.**  On a page for one person, you also see the battery of the devices they let you control: each toy with its channels, or the E-stim box.  A toy that doesn't report one isn't listed (of those a phone runs itself, only Lovense ones do).  Both of you need an app that does this, and over direct comms their unit needs firmware that does too.

## Commands to a channel

A page for a channel shows **what was last sent to the channel**: *Last commanded by Bob, 2 min ago*, with the levels or the preset as he set them, and your own sends as *you*.  It says *Not known yet* until something has been sent to the channel since the app started, as the app has no one to ask.  It's what was *sent*, not what each person's toys did: everyone in a channel chooses their own permissions and turns, so a command can play for some and be dropped by others, and nothing tells the sender.  A STOP sent to the channel shows both Vibe and E-stim at 0.

**E-stim ignores channel commands unless its owner turns that on**, so the E-STIM tab says so.

A channel can say **who may command it**.  On a server, it's in the channel's description (the app writes it for you, under [Channel details](text.md#channel-details)):

- **Open**, to start with: anyone in the channel can send to all of it.
- **Commanders**: only the people listed can.  Everyone else's controls for the channel are grayed out, with *Only Alice and Bob can command this channel* above them, and a command sent anyway is dropped by everyone's app, with a line in their [log](permissions.md#command-log).  That includes their STOP.
- **Blocked**: nobody can, the commanders included.  The channel takes only texts.

A channel with a description the app can't read yet (a long one takes a moment to arrive after you connect), or can't read at all, takes **no commands** until it can, and says so.  This is for server channels, root included; each has its own, and nothing carries down into the channels below.  A direct channel isn't covered, and commands to one person aren't affected.

## Who can control your toys

The same works the other way: you choose whose commands your toys take, in [Permissions](permissions.md).  E-stim is stricter: see [Setup: E-stim](#setup-e-stim).  It's **Allowed** to start with, so someone new asks you first, and you accept or decline.  **STOP** on your own unit, or in your Remote tab, stops whatever anyone's set.  A STOP pressed by *you* (on screen, the floating one, or your own button) stops every toy you have, vibes and E-stim, ends everyone's turn, and also locks commands out: the next command from anyone is refused until you tap **TAP TO ALLOW**, or hold your STOP button for 5 seconds (the unit's button reads **ALLOW** while it's locked, and tapping it allows).  Allowing sets every level back to 0.  When more than one person sends, you choose how they [take turns](permissions.md#taking-turns).

Which of your toys follow which channel, and what your unit's screen shows, is up to you: see [Setup: Pairing and Mapping](#setup-pairing-and-mapping).

It's separate from who can [put words on your display](text.md#who-can-put-words-on-your-display), so someone can put words on your display without being allowed near your toys.  Texting you needs neither.  People are known by their identity, not their name, so nobody can pass as someone you've allowed: see [Commands from others](../features/toys.md#commands-from-others) for the details.

## Setup: Pairing and Mapping

Setup's **Pairing and Mapping**, under *Toys*, sets up your own toys for HiveMind Control.  With your unit connected, it sets up the unit's toys, and needs the unit's firmware from this release on.  Without one, it sets up toys your **phone** runs itself over Bluetooth, up to three, which is enough for a [HiveSight](../hivesight/being-guided.md) Guide, or anyone in your hive over the server, to drive them, with the same channels, mapping and permissions.  Each connected toy says whether it's controlled through the unit or the phone.  The Linux app does the same with your computer's Bluetooth (BlueZ), over the server: HiveSight's Vessel side is Android only.  Their **React** is greyed out for someone whose toys the phone runs, and a reaction sent anyway does nothing.  Commands sent over [direct mode](../features/comms.md#direct-mode) need the unit, which is what hears them.  The phone doesn't have the unit's React (it follows your voice or movement as the unit senses it), and what the unit's own screen shows isn't there either.  Connect the unit and your phone lets its toys go, so the unit can have them.  Unlike the unit, which stops its toys by itself if the app goes quiet, the phone can't: if the app dies, what a toy does is up to the toy.  How it's put together is in [the app's own toys](../development/phone-toys.md).

A toy you've connected comes back by itself when you turn it on, on the unit or the phone, as with its maker's app: it looks for it for a few seconds every 15 seconds or so while the toy's missing.  **Disconnect** makes it forget the toy until you connect it again; turning it off, or walking out of range, doesn't.  Looking for toys uses a little battery, mostly the unit's, so *Reconnect toys automatically*, on this page, turns it off for both: you can still connect them by hand.  Disconnecting the app from a unit that has toys connected asks whether the unit keeps them (others can still control them while your phone's away) or hands them to your phone, which then looks for them straight away.  A toy the phone hasn't seen lately says *Not seen: turned off, out of range, or connected elsewhere*, as a toy that's connected to the unit can't be reached.

<img src="../images/app/setup_toys.png" width="300" alt="Setup's Toys: an Edge on V1 and V2, a Nora vibrating on V1 and rotating on V3, and screen controls V1, V2 and V3">

- **Channels**: each toy the unit has found, with **Connect** or **Disconnect** and, once it's said, its battery, and under it each of its outputs (each motor, the air pump and so on) with the channel it follows: **V1** to **V6**, or **None**, which leaves it to your own controls.  What anyone sends on V1 drives every output on V1, so two toys on one channel move together.  To start with, a toy's first output follows V1, its second V2.  The app keeps it, by toy, and gives it to your unit with your [permissions](permissions.md#your-phone-and-your-unit), so it holds while your phone's away.  **Look for toys** finds toys turned on near the unit.  The line under them says which channels others can control.
- **Screen controls**: the rings around your unit's [Toys](../features/toys.md#screen-controls) screen.  **Lay them out** for up to three, each with a label and the channels it drives together, so one ring can run V1 and V2 at once; **Save** keeps them, and sends them to the unit.  **One per channel** goes back to a ring for each channel a connected toy follows, as it starts.

The [Remote](remote.md) tab's *Toys* has the toys' levels, patterns and reactions; the channel each output follows is set here and in Setup's *Toys*.

## Setup: E-stim

Setup's **E-stim**, under *Toys*, connects a DG-LAB Coyote 3 and sets **your** limits.  Nobody can play it until you've done both, and only the people you've allowed in [Permissions](permissions.md), who can't be everyone: E-stim has no *Anyone*.

The first time, the app shows the [E-stim safety notes](e-stim-safety.md) and asks you to agree to them before anything else.  They cover who shouldn't use it, where the pads never go, and how to use it, and they stay under **Safety notes** on that page.

1. Turn the box on and close the DG-LAB app, which keeps it to itself.  Put the box in **pairing mode**: pull down (don't press) the wheels on both sides at once until the lights on its shoulders flash yellow and blue.  Out of pairing mode the box hides itself, so a phone or tablet that hasn't used it before can't see it.  Tap **Look for it**.  The app looks for a few seconds.  If it sees one Coyote it connects to it; if it sees several, it lists them (by the end of their address) and you tap **Use this** on yours, so turn the others off if you're unsure which is which.  It remembers the one you used and later only connects to it.
2. Tap **Set them**.  It first reminds you where the pads may go: never across the chest, on the head, neck or throat, or with a heart condition or pacemaker, never while asleep, driving or in water.
3. A steady wave plays on both channels from 0.  Raise a channel with the **+1** button (**−1** lowers it), slowly, a press at a time, and press **I FEEL IT** where you first feel it, then carry on to the most you would want and press **THIS IS MY LIMIT**.  That sets the channel to 0 again.  A channel with no limit stays off.  The strength goes to 100, or to 200 (the box's maximum) if you switch on *Allow up to the box maximum*.  The strength only climbs at the rate under *Fastest rise*, which you can set from 5 to 40 steps a second, so it never jumps.  **STOP** sets it to 0 at once, and so does leaving the page.  After your box is playing, a floating **STOP** is on every screen.
<p align="center"><img src="../images/app/estim_before_you_start.png" width="240" alt="The reminder before the limits are set">&nbsp;<img src="../images/app/estim_find_limits.png" width="240" alt="Finding your limits: a step button, I FEEL IT and THIS IS MY LIMIT for each channel"></p>

4. Tap **Done**.  What others send is now a share of the range between *I feel it* and your limit: a small level fades in below your lowest setting rather than switching on with a jump, and 100 % is your limit, the only thing that can't be passed.  The box is also told your limit as its own, as a second guard.

**Feel** (shown while the box is connected) sets two numbers the Coyote keeps: *Low-rate throb* and *Pulse width*, each 0 to 255.  *Low-rate throb* turns each slow pulse (below about 17 Hz) into a quick cluster of two or more, which feels like a throb; at 0 every pulse is single, like the MK-312's.  *Pulse width* widens the slow pulses a little.  The app starts at 0 and 0, and **Reset** puts those back.  They stay in the box when it's off, and the app sends them every time it connects.

Your limits last until you turn E-stim off, set it to *Nobody* in Permissions, or close the app, and then it asks again: set them each time you put it on.  If the box disconnects, it stops and forgets its strength; look for it again and it starts from 0 with your limits, after the box has confirmed it is at 0.  **Turn off** disconnects it and forgets your limits.

While it's connected and your limits are set, others see **E-stim** among what you let others control, as *Only people they allow*.  How it's put together is in [E-stim: presets, engine and the Coyote 3](../development/e-stim.md).
