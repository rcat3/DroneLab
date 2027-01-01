# Toys

*Boards with Bluetooth: the ESP32-S3 boards*

The Toys feature is the unit's side of **HiveMind Control**: the toys it runs itself, over Bluetooth, for you and for others in your hive.  It connects to up to three toys at once, and the connections stay up while you look at other features, so the levels stay as they were set.  Everything here can also be done from a phone, with the [WiFi Hotspot Remote](phone-remote.md) or the app's [Remote](../app/remote.md) tab.

It runs toys over Bluetooth itself, without any maker's app, up to three at once.  See [Supported toys](#supported-toys) for which ones.

| ![Toy Visualizer](../images/screens/toy_visualizer.png) | ![Control](../images/screens/lovense_control.png) | ![Devices](../images/screens/lovense_devices.png) | ![Patterns](../images/screens/lovense_patterns.png) | ![React to](../images/screens/lovense_react.png) |
|:-:|:-:|:-:|:-:|:-:|
| Toy Visualizer | Control | Devices | Patterns | React to |

## Supported toys

| Maker | Status | Toys |
|---|---|---|
| **Lovense** | **Tested.**  A few models have been tried with a unit and work; the rest the unit recognizes use the same commands. | Lush, Hush, Ambi, Domi, Osci, Mission, Ferri, Diamo, Gush, Calor, Tenera, Vulse, Flexer, Dolp, Fizz, Synth, Edge, Dolce, Hyphy, Gemini, Gravity, Spinel, Max, Nora, Velvo, Ridge, Lapis, Solace, Sex Machine and more. |
| **We-Vibe** | *Probably works, untested.* | Bloom, Ditto, Jive, Pivot, Rave, Verge, Wish, 4 Plus, Gala, Nova, Sync, Melt, Moxie, Vector, Wand, Bond, Chorus and their newer versions. |
| **Magic Motion** | **Tested** with the Candy, from a unit and from the phone app; the rest of the line *probably works*. | The Candy, Smart Mini Vibe, Smart Bean, Flamingo, Eidolon and the rest of their app-controlled line. |
| **Kiiroo** (and OhMiBod toys built on it) | *Probably works, untested.* | Kiiroo's vibrators, such as the Pearl, and OhMiBod's such as the Lumen. |

The untested ones, and the rest of Magic Motion's line, are written from the [Buttplug project](https://github.com/buttplugio/buttplug)'s descriptions of the toys, which are widely used, but nobody has tried one yet.  Your phone runs the same makers when there's no unit (see [HiveMind Control](../app/control.md#setup-pairing-and-mapping)), with its own copy of each driver; only Lovense and the Magic Motion Candy have been tried on the phone.

**Exceptions:**

- **Kiiroo's strokers** (Keon, Onyx, Launch) aren't supported: they're told positions, not levels.
- **Toys that aren't on the lists above** aren't supported, whatever their maker.  More makers can be added, each with a driver of its own (see `core/app/toy_driver.h`).
- **A toy that's already connected to something else**, such as its maker's own app, can't be reached until it's let go: a toy takes one Bluetooth connection at a time.
- **Battery levels** are only shown for Lovense toys.
- A firmware update on a toy could change how it responds.  None of this is made, supported or endorsed by the toys' makers.

### Does yours work?

Please tell us, whether it worked or not.  Open an [issue](https://github.com/rcat3/DroneLab/issues) or post in [Discussions](https://github.com/rcat3/DroneLab/discussions) with the toy's name as it shows under *Devices*, and what it did (connected, which channels moved, anything odd).  That's how a toy moves from *probably* to *tested*.

## Channels

Vibe toys (vibrators, and the toys that rotate, pump or thrust) are run by **channel**: **V1** to **V6**, each with a level from 0 to 20.  Each of your toys' outputs (each motor, the Max's air pump and so on) follows one channel, or none.  To start with, a toy's first output follows V1, its second V2, and so on, so an Edge's two motors are V1 and V2, and a Lush on its own is V1.

You change which channel each output follows under *Devices* in the remote's or app's *Toys* tab, and it's remembered for that toy.  Two toys can follow the same channel and move together, and any output can follow any channel: a Nora's rotation can be V1 if you'd rather.

Whoever's controlling, you or someone in your hive, sets channels, never particular toys.  So everyone in a channel can have different toys, and all take the same commands: someone sending V1 and V2 runs whatever each person has put on V1 and V2.  A level of 20 is each output's top, so the air pump's 3.

## The pages

Left to right:

- **Toy Visualizer**: not the [Sound Visualizer](visualizer.md) of your voice and sound, but what each channel a connected toy follows has run at over the last few seconds, as a glowing line in its own color scrolling across the screen, with where it is now at the head on the right.  While a pattern or reaction drives a channel, a dotted line shows how high it can go.  Each channel's name and level are along the top, and **STOP**, under the lines, stops everything as soon as you touch it.  You can have the display start on it (see [Startup](settings.md#startup)).
- **Control**: a ring around the edge for each of the screen's controls, with the level on its knob.  Drag a knob around its ring to set the level.  Only the knobs respond, so you can swipe from anywhere else.  To start with there's a ring for each channel a connected toy follows, up to three, labeled *V1*, *V2* and so on.  Your app can lay them out differently: fewer rings, your own labels, or one ring driving several channels together (see [Screen controls](#screen-controls)).  A control with no label is called by its channels, such as *V1+V2*.  The toy's name (or how many are connected) is in the middle.  **STOP** stops every toy, and any pattern or reaction, as soon as you touch it.
- **Devices**: turn your toys on and they show up here while it's on screen.  Tap one to connect (it turns green), or tap it again to stop it and disconnect.  Bluetooth only starts the first time it's needed.  A toy you've connected comes back by itself when you turn it on again, as with its maker's app: the unit looks for it for a few seconds every 15 seconds or so while it's missing.  Tapping a connected toy to disconnect it makes the unit forget it, until you connect it again.  The app's *Reconnect toys automatically* switch (Setup → Toys → Pairing and Mapping) turns this off, to save battery.
- **Patterns**: tap a pattern to play it, and tap it again to stop it.  The arrows at the top pick where it plays: on every channel, or on one control's channels.  **-**/**+** at the bottom set the speed, of the channels picked: each channel has its own, so others can play patterns at different speeds on different channels.  While a pattern plays, each ring on the Control page sets how high its channels go, and a thin line inside the ring shows the level as it plays.  Your favorites from the app come first (see [Your own patterns](#your-own-patterns)), then the six built-in ones.
- **React to**: drives every channel from your voice or how you move, on top of any pattern.  *Voice* follows how loud you talk.  *Moving* runs while you move and stops soon after you stop.  *Still* runs only once you've held still with the display upright for a second (set the display's [Rotation](settings.md#rotation) first, so upright is right).  *Motion* gets stronger the more you move, and *Tilt* the further you tilt from upright.  Tap the one that's on to turn it off: channels with no pattern then go back to 0.  Others can set different channels to different reactions from the app, and each one that's followed is lit.  The line under the list shows what it's sensing.  As with patterns, the rings on the Control page set how high each channel goes.  **STOP** turns the reaction off too.
- **Options**: *Hold*: on, a control keeps its level when you let go of its knob; off, it springs back to 0.
- **Others** (*Hive Commands*, the last): who may send commands to your toys over the [comms](comms.md) (see [Commands from others](#commands-from-others)), as your app has set it: *Off*, *Ask* (those you've allowed, listed with a check mark) or *Anyone*, and what's ignored.  **Turn off** stops anyone's commands at once, without your phone; switch it back on in the app.  The line at the bottom says who sent the last command that was done.

## Screen controls

The round screen only has room for a few rings, so what they do is set up in your app rather than on the unit: up to three controls, each with a label and the channels it drives.  One control can drive several channels at once, so a single ring can run V1 and V2 together.  With none set up, there's a ring for each channel a connected toy follows.

## Commands from others

*The ESP32-S3-Touch-AMOLED-1.75, with comms*

Others in your hive can send commands to your toys with **HiveMind Control** in the DroneLab app (see [HiveMind Control](../app/control.md)): stop, set channels to a level (several at once, moving together), play a pattern on channels, change the patterns' speed on channels, or have channels react (*React to*) to your own voice or movement, as your board senses them.  Which channel each of your toys follows, and the screen's controls, are set in the app's [Setup: Pairing and Mapping](../app/control.md#setup-pairing-and-mapping).  They come over the Mumble server, through your phone, or board to board over [direct mode](comms.md#direct-mode).  Your board does them as if you'd used its own controls, and they stay set until they're changed: **STOP**, on the Control page, stops them as it stops everything else, and a STOP sent by someone else stops reactions too.

Whose commands are done is up to you, in the app's [Permissions](../app/permissions.md), as *Nobody*, *Allowed* or *Anyone*, with requests to accept or decline and a log of every command.  The app gives them to your board, which keeps the last it was given and goes by them while your phone's away (see [Your phone and your unit](../app/permissions.md#your-phone-and-your-unit)):

- **Ask** (*Allowed* in the app), to start with: only those you've allowed are obeyed.  The first time someone else sends you a command, your app makes it a request for you to accept or decline.  Nothing is done until you've said yes, and with your phone away, nothing is.
- **Anyone**: everyone's commands are done, allowed or not.
- **Off** (*Nobody*): commands are ignored.  **Turn off** on the *Hive Commands* page sets it here, on the board.

Your board keeps up to 32 people from your app: those allowed something, and those you've muted.

Each kind of thing others can control has its own permission and check marks: Vibe toys, and the [Terminal](terminal.md#messages-from-others) on your display, so someone can be allowed words on your display without being allowed near your toys.  [E-stim](e-stim.md) has its own permission too, and is stricter: it has no *Anyone*, and ignores commands sent to a whole channel to start with.  More kinds are planned (machines).  None of them is ever open to everyone to start with.

One more setting in Permissions ignores some commands whoever they're from: those sent **To a whole channel** (the open direct channel, which anyone nearby can hear, counts as one).  With it on, only commands sent to you alone get through.  Commands sent to everyone, a broadcast, are never done: they carry texts only.  When several people send to you, you choose how they [take turns](../app/permissions.md#taking-turns).  And anyone you've muted in the app is ignored, whatever's set here.

Someone's known by their identity, not their name: their DroneLab app makes a key pair the first time it runs and signs every command with it, and your board checks the signature (or your app does, for those that come over the server).  It's the same person whether they're heard in cloud or direct mode, and the app marks someone new using a name it already knows with ⚠: it's someone else with that name.  A command can't be recorded and played back later either, as each is numbered and an old one's dropped.

Your board also tells the others what you let them control: Vibe toys while they're on *Ask* or *Anyone* and a toy is connected, with which channels your toys follow, and the [Terminal](terminal.md#messages-from-others) while it isn't *Off*.  It's said in its hello over direct mode, and by your app over the server, for their apps to gray out what you don't allow (see [What others see](../app/permissions.md#what-others-see)).  It doesn't say who you've allowed.

A pattern someone's made comes with the command that plays it, so you don't need it first: your board holds those channels at 0 until it's all there, then plays it.

## Your own patterns

Make your own in the app's [Vibe Patterns](../app/patterns.md), or import ones in Lovense's pattern format, and star the ones you want on your unit: they go to it, and it keeps them.  Up to 32 fit, in 16 KB.

The levels are scaled to each output's own range (0 to 3 for the air pump), and then by how high each channel is set.  A pattern with several rows plays its first row on the first channel it's played on, its second row on the next, and so on.  Some built-in patterns run the second, fourth and sixth channels half a cycle behind the others, so two channels take turns.  Patterns aren't read from the SD card any more.
