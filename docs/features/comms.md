# HiveMind (Comms)

*The ESP32-S3-Touch-AMOLED-1.75, with the DroneLab app on an Android phone.  Cloud mode works end to end; direct mode is experimental, and reaches across a room at most.*

HiveMind links every drone in the hive into one mind: they talk to each other, like a radio.  On the unit it's the *HiveMind* feature; in the app it's the *HiveMind* tab too.  Each unit sends its wearer's voice, through the [voice effect](voice-effects.md), and the others' voices come back to the wearer's headphones, through their phone.  The display shows who's talking, with their avatar.  The unit only sends while the wearer talks: with *Push to talk*, while the talk button is held, and in *Voice* mode, whenever it hears them speak.

It has two modes, which can be on together:

| | Cloud | Direct |
|---|---|---|
| How the voice travels | Over Bluetooth to the wearer's phone, and on over the internet to a [Mumble](https://www.mumble.info) server the hive shares | Unit to unit over the radio (ESP-NOW, on the WiFi radio) |
| Range | Anywhere with a phone signal or WiFi | Across a room at most (see [Direct Mode Range](../hardware/direct-mode-range.md)) |
| Needs | A Mumble server, and a phone with internet | Nothing else: no server, internet or phone signal.  A phone is still needed to listen |
| Who can join | Anyone on the server, including people without a unit: the DroneLab app [on its own](../app/voice.md#without-a-display-unit), talking from the phone's microphone, or a Mumble app: [Mumla](https://mumla-app.gitlab.io/) on Android, or Mumble on a computer | Other DroneLab units nearby, on the same channel |
| Privacy | Whoever runs the server, and anyone it lets in | Channels with a passphrase are encrypted end to end |
| Shown on the unit and in the app as | *Server* | *Direct* |
| Status | Works | Experimental: for demos, scenes and drones close together |

```mermaid
flowchart LR
    mic["Microphones"] --> fx["Voice effect"] --> unit["Your unit"]
    unit -- "Bluetooth" --> phone["Your phone"]
    phone -- "Cloud: the internet" --> server["Mumble server"]
    server --> others["The hive's phones<br>and computers"]
    unit -- "Direct: the radio" --> near["The hive's units nearby"]
    near -- "the radio" --> unit
    server -- "their voices" --> phone
    phone --> headphones["Your headphones"]
```

You hear both modes at once: the app plays the server's voices and the direct ones together.  Talking goes one way at a time (see [Talk to](#talk-to)).  Nothing heard one way is passed on the other.

## Getting started

1. [Install the app](../app/installing.md) and [pair it](../app/connecting.md) with your unit: on the unit, switch on the *Phone App* page in [Settings](settings.md), after Brightness.
2. **For cloud mode**, the hive needs a Mumble server (see [Setting up a Mumble server](#setting-up-a-mumble-server)).  Enter it in the app's *Setup*, behind the gear on the Voice tab (*Join the server*): its address, your name and the server password, then connect.
3. **For direct mode**, switch on *Direct*: on the unit's *Direct* page, in the HiveMind feature, or in the app's *Setup*, behind the gear on the Voice tab.  Then [pick a channel](#channels).
4. Talk: hold the talk button, or set *Voice* mode and just speak.

The *Phone App* stays on, or off, from one startup to the next.  The voice effect has to run the whole time it's on, so it uses more battery: the [speaker model](../build/speaker-housing.md)'s 2000 mAh battery runs about 9.5 hours with comms on, against about 13.5 without.  Direct mode costs a little more again, as the radio has to listen the whole time.

Everything else is in the *HiveMind* feature on the unit, swiping up and down, after Sound.

## Setting up a Mumble server

Cloud mode needs one [Mumble](https://www.mumble.info) server for the whole hive: one person sets it up, and everyone else just connects to it.  Mumble is free, open-source voice chat, and its server is small enough for a Raspberry Pi.  There are three ways to get one:

- **Use one someone already runs.**  If anyone in the hive, or a friendly community, has a Mumble server, ask for its address and password.  A server can have channels, so several hives can share one.
- **Rent one.**  Many hosting companies rent Mumble servers, priced by how many people can be on at once; a small one costs little.  Search for *Mumble server hosting*.
- **Run your own**, on any computer that stays on: a home server, a Raspberry Pi, or a small cloud server.  [`tools/mumble/`](../../tools/mumble/) has a ready-made Docker setup and instructions: copy one file, set two passwords, and start it.  A [Raspberry Pi](../../tools/mumble/README.md#on-a-raspberry-pi) can run it with or without Docker.  To reach it from outside your home, forward port 64738 (TCP and UDP) on the router.  Mumble's own [server documentation](https://www.mumble.info/documentation/mumble-server/) covers installing it without Docker, and every setting.

Whichever you use, everyone needs its **address**, its **port** (64738, unless it says otherwise) and its **password**, if it has one.  The server should be Mumble 1.4 or newer for the app's *Terminal* and *Control* tabs.  Channels are made from Mumble on a computer, logged in as the server's *SuperUser*.

To let someone besides the SuperUser manage a channel, including naming who may [command it](../app/control.md#commands-to-a-channel) from the app's channel details, make them an admin: log in as the *SuperUser* in Mumble on a computer and **register** them (they need to be connected: right-click them, *Register*), then, in the root channel's *Edit* ‣ *Groups*, add them to the **admin** group.  The app asks the server what each person may do, so it shows the editor only to those it lets write to the channel.  The group of a channel below the root gives its admins the same for that channel alone.

## On the display

| ![The status screen](../images/screens/comm_status.png) | ![HiveMind Setup](../images/screens/comm_setup.png) |
|:-:|:-:|
| The status screen | HiveMind Setup |

### The status screen

The first page shows how comms are doing at a glance, as a green screen like the [Terminal](terminal.md)'s:

- At the top, *HiveMind* and an antenna: red and struck through with no uplink (the phone running the app), yellow without its waves while the app's connected but the server isn't, and green with its waves once everything's connected.
- In the middle, an avatar in a frame, with a tag on its bottom edge:
  - **RX**: whoever's talking, their avatar in full color and the frame lit up, with their name underneath, and "+1" and so on for others talking at once.
  - **TX**: your own avatar, in full color, the frame white-hot, and a ring round the edge of the screen.  A cloud (cloud mode) or a handheld radio (direct mode) shows where it's going, with the channel's name.
  - *PTT* or *VOX*, the mode, while it's quiet: your avatar, dim and green, with the channel talking goes to underneath, a cloud for the server's or a handheld radio for direct, then its name; *PRIVATE* in a [call](../app/voice.md#calls); or what's missing (*NO UPLINK*, *NO SERVER*, *COMMS OFF*).

Holding the avatar talks, for trying it out with the display in hand.  It waits a moment before it starts, so a swipe across it doesn't, and once it's talking the page holds still until you let go.  In the mask, the app, the headphones' button or the talk button does the talking.

The status screen can be picked to show when the display turns on, in [Settings](settings.md#startup).

### HiveMind Setup

- *Push to talk* or *Voice*: in *Push to talk*, the unit sends while the talk button (or the app's, or the avatar) is held, and in *Voice*, whenever it hears you speak.
- *Speaker off while talking*: the speaker goes quiet while the unit's sending, voice effect and sound files alike, so those nearby don't hear what goes to the hive.  Always on, and grayed out, while the [HiveMind voice effect](#hivemind-voice) differs from the speaker's (your choice comes back when it's the same again).  Not on the low-profile unit, which has no speaker.
- *Show HiveMind while*: *Talk*, *Hear* or *Both* comes to the status screen by itself while the unit's sending, while someone else is talking, or both, and goes back to the page you were on two seconds after it stops.  If you swipe somewhere else in the meantime, it stays where you went.  It waits while you're touching the screen.

### HiveMind Voice

Titled *HiveMind Voice Effect* on the screen: the voice effect for what the hive hears: *Same as speaker*, or any of the [voice effects](voice-effects.md), so you can sound natural on comms and like a robot out loud, or the other way round.  The unit runs one voice effect at a time, as two of the heavier ones together are more than its processor can keep up with.  So with a different effect, the speaker goes quiet while you talk to the hive, and HiveMind's effect takes over until you stop, then the speaker's comes back.  In voice mode, a transmission then starts as the unit hears you, not a moment before as it otherwise does, so the very start of the first word can be clipped.  With *Same as speaker*, the speaker can carry on while you talk, and you're heard with the one effect both out loud and by the hive.

### Talk to

Talking goes to one place at a time: your server channel, your direct channel, or one person alone, picked on the app's [Voice tab](../app/voice.md#where-your-voice-goes).  A channel goes its own way, the server's or direct; one person goes direct if their unit's nearby, else through the server.  Without the phone there's no server, so talking goes to the direct channel meanwhile, by itself.

If nobody would hear you (the server isn't connected or nobody else is in your channel, no units are nearby on direct, or the one you picked is out of reach), the unit doesn't talk at all: the app buzzes in your headphones, and the unit's HiveMind screen says *NOBODY HEARS*.  Let go and talk again once they're back.  That's decided as you start talking, and doesn't change partway through.

### The talk button

A Bluetooth camera shutter remote can be the talk button: hold it to talk, in either mode.  It has to be a Bluetooth LE one, which shows up as a keyboard, and one that reports the button being held, not just pressed.  The cheap *AB Shutter3* remotes work.  The ATUMTEK one pairs, but only sends a press, so it can't hold the channel open.

1. In the app, Setup → Display Unit → General Setup → **Remote button** → *Pair* (the unit does the pairing, with the app connected), or on the unit's *Talk Button* page, after *HiveMind Setup*, tap *Pair a button*.
2. Put the remote in pairing mode: switch it on, or hold its button until it blinks.  The unit pairs with the nearest one it finds, and shows its name.

The unit remembers it.  The remote goes to sleep after a minute or so; pressing it wakes it, the unit connects again, and that press counts, a moment late.  It's only used while the Phone App is on.  *Forget it* unpairs it.  A remote usually remembers only the last thing it paired with, so pairing it with the unit unpairs it from a computer or phone it was used with.

The same remote can instead be a **STOP for every toy** (E-stim and vibes): switch on *STOP for E-stim* on the same **Remote button** page.  With two buttons, tap **Choose** next to *Talk button* and press the one that should talk, and **Choose** next to *Which button stops* and press the other: each does only its own job.  If you only choose one, the rest do the other (choose the talk button and every other button stops; choose STOP and the others talk).  With none chosen, every button stops and none talks.  The remote has to be awake and connected: press it first.  Hold a STOP button for 5 seconds to allow commands again after it (the phone buzzes once).  (A remote paired with the phone itself, or a gamepad, works too: see [E-stim](e-stim.md).)

The headphones' play/pause button talks too, while the app's connected.  Headphones send a press rather than a hold, so a press starts talking and another stops it, with a rising chirp in your ear as it starts and a falling one as it stops.  It stops by itself after two minutes, in case it's been left on.  Holding the button down usually starts the phone's voice assistant instead.

### Avatars

Each person's avatar is their [Mumble](https://www.mumble.info) avatar, so desktop Mumble shows the same pictures, and anyone who's set one in Mumble shows up with it on the units.  Set yours in the app's *Setup*, under *Identity*: *Choose* cuts it square from the middle.  Anyone without one shows as a head in a visor.

In cloud mode, the app gives yours to the server each time it connects, fetches everyone's, shrinks them to the unit's size, and sends them to the unit in the background, yours and whoever's talking first, about a second each.  The unit keeps 16, until the app's link drops.

In direct mode, each unit sends its wearer's avatar to the others on its channel over the radio, at the size the unit shows it (112x112), a little at a time.  The pixels go every eighth one each way first, then every fourth, every second and the rest, so a talker shows straight away as big blocks of their picture, which sharpen as more comes in.  All of it goes soon after a new unit's heard and every five minutes, about twenty seconds' worth of small packets; the coarsest two layers go every half minute; and none of it while the wearer's talking.  Pieces that don't arrive are asked for again and resent, so a picture fills in within seconds.  The unit needs its phone to have given it the avatar once since it started.

## Cloud mode

The unit sends its wearer's voice to their phone over Bluetooth, and the app passes it on to a [Mumble](https://www.mumble.info) server on the internet that the hive shares.  What the others say comes back through the phone, to the wearer's headphones.  People without a unit join from a Mumble app.

The server can have channels, so that several hives can share it: only those in the same channel hear each other.  *Change*, by the channel's name in the app, moves you to another, and the app goes back to it each time it connects.  Channels are made on the server, from Mumble on a computer, logged in as its SuperUser, or as someone it lets make them.

Each person on the channel has a speaker button in the app, which mutes them for you alone: the app doesn't play them, and the unit doesn't show them talking.  The app remembers who by name, so they stay muted the next time they join.

Voice goes to and from the server over UDP, which is quicker on a patchy connection, as a lost packet doesn't hold up the ones after it.  Where UDP is blocked, it goes inside the connection to the server instead, and the server card says which.  The server needs both its TCP and UDP port open (64738).

The *Buffer* (in the server settings) is how long the others' voices wait before they play, to ride out an uneven connection: 60 ms to start, more on mobile data.  It doesn't grow by itself, so the delay stays put.

The app trusts the server's certificate the first time it connects, and if the certificate changes after that it won't connect without asking, as that could be someone pretending to be the server.

## Direct mode

*Experimental.  As built, direct mode is best for demos, scenes and drones close together, across a room at most, without the fuss of setting up a server on the internet.  The board's built-in antenna is tiny, and the display and the battery right next to it soak up most of the signal, so walls and people soon stop it.  [Direct Mode Range](../hardware/direct-mode-range.md) has what was measured, and what might make it reach further.*

Direct mode carries the hive's voices unit to unit over the radio, with no internet, server or phone signal in between.  Each unit broadcasts its wearer's voice, through the voice effect, to the units in range, and passes what it hears from the others to its phone, which plays it to your headphones.  So a phone is still needed to listen, but it doesn't need any signal.

The unit's *Direct* page, in the HiveMind feature, switches it on, and lists the units it hears, strongest first, with bars for how well.  It talks the same way as in cloud mode: the talk button, holding the avatar on the status screen, voice mode, or the app's Hold to talk.

### Channels

Units start on the **open channel**, which any unit in range can hear.  To keep it to your hive, use a channel with a passphrase: in the app's *Setup*, under *Direct*, tap the channel, or *Change* on the Voice tab while talking direct.

- **Create a channel**: give it a name, which others nearby can see, and a passphrase, which they'll need to join.  A few unrelated words make a good passphrase.
- **Heard nearby**: every unit on a channel says so every couple of seconds, with its channel's name (not its passphrase), so the channels about show up in the list, with how many units are on each.  Tap one and type its passphrase to join; a wrong one's caught straight away, without trying it on the air.
- **Your channels**: those made or joined on this phone, to switch between.  *Delete* takes one off this phone; it carries on for anyone else who has its passphrase.

The app turns the channel's name and passphrase into a key (PBKDF2, deliberately slow), and the unit encrypts everything with it (AES-128-GCM), so units outside the channel can neither hear it nor send to it, however they're changed.  The passphrase never leaves the phone.  What's not hidden: that a channel's there, its name, and how many are on it; and anyone who's been given the passphrase is on it, so start a new channel if someone shouldn't be any more.  The unit keeps its channel's key in its settings, so someone with the unit itself could read it out.

Commands, texts and words for the display are signed by whoever sent them (see [Commands from others](toys.md#commands-from-others)), so nobody can send them as someone else, on any channel.  Voice isn't: it's too much to sign every few milliseconds, so it's shown as coming from the unit it says it's from.  On a channel with a passphrase only its members can talk at all; on the open channel someone could talk as another unit nearby.  On the server, voice is tied to each person's certificate, so it can't be.

The app's status strip shows a gray arrow when someone's talking on another channel nearby: the unit hears it on the air, but can't listen to it.

### Frequencies and Long Range

Each channel has a radio frequency, 1, 6 or 11 (the three WiFi channels that don't overlap), and can use **Long Range**, Espressif's name for its own slower mode (500 kb/s).  Despite the name, it only holds on a little better at the edge of direct mode's short range, and fewer units can share the channel, as each packet takes about twice as long to send.  Both are chosen when the channel's made, and come with it to everyone who joins.  The open channel is on frequency 6, in Long Range.  Every unit hears both ordinary and Long Range broadcasts, so it doesn't matter which a unit on the channel sends.  The open channel is on 6, so a new channel is best on 1 or 11, where it doesn't share the air with it.

A unit only hears its own frequency, so opening the app's *Direct Channels* screen has it listen on each of the three for a couple of seconds, to find the channels on the others; what's said on its own meanwhile is missed.  It can't while the hotspot's on.  The hotspot moves to the channel's frequency, if it's on.

### Relaying

A unit that hears one of its channel's broadcasts only weakly, as from the edge of its range, passes it on once, after a short random wait, unless it hears another unit do so first.  So two units just out of range of each other still hear each other through one in between, without every unit repeating everything.

### Range and battery

The radio has to listen the whole time direct mode is on, which costs about 80 mA more than with it off.  Range is across a room at most: the board's built-in antenna loses most of the signal to the display and the battery beside it, and walls and people take the rest.  A unit in between relaying helps texts more than voice, as each text is sent three times.  See [Direct Mode Range](../hardware/direct-mode-range.md) for the measurements, and an external antenna or a LoRa radio as possible ways further.  Joining a network on another channel, for the Voice Lab, takes the unit off its direct channel's frequency while it lasts.

## The app

The DroneLab app is the phone's side of HiveMind: it joins the server, plays the hive to your headphones, and has the talk button.  It has its own guide, [The DroneLab App](../app/README.md):

- [Connecting](../app/connecting.md): pairing it with the unit, joining the server, your avatar.
- [HiveMind](../app/voice.md): the two links, who's there, the ways to talk, hearing the hive, channels, and the talking settings.
- [Text](../app/text.md) and [HiveMind Control](../app/control.md): texts, words on displays and toy commands to others, and who may send you theirs.
- The [status strip](../app/README.md#the-status-strip) and the app's other signs.

## Trying it out

### Without the app

`tools/comm_bridge.py` stands in for the phone, on a computer with Bluetooth.  It can play what the unit sends, save it to a file, or pass it on to a Mumble server, and pressing Enter talks:

```
python3 tools/comm_bridge.py --play
python3 tools/comm_bridge.py --wav comm.wav
python3 tools/comm_bridge.py --mumble 192.168.1.10 --password secret --user Pup
```

The computer has to pair with the unit first, as the app does: `tools/ble_pair.py`, or in `bluetoothctl`, `agent on`, `pair` and the unit's address, and type in the code the unit shows.  See the top of the script for more.  It needs `pip install bleak`, and for `--play`, `numpy` and `sounddevice`.

### Direct mode on your own

The [voice and text responders](../app/developer-options.md) in the app's Developer options stand in for a second person: leave one unit and its phone at base with them on, take the other unit out, and what you say or text comes back.  It's how the [range tests](../hardware/direct-mode-range.md) were done, relaying included.

With only one phone, a second unit built with `-DRCAT_DIRECT_ECHO=1` echoes back what it hears instead, on a channel called *Echo Test* with the passphrase `dronelab`.  It can't relay or link to a phone of its own:

```
idf.py -C platforms/esp-idf -B build-s3-175-echo -DRCAT_DIRECT_ECHO=1 build flash
```

## How it works

The unit is a Bluetooth LE peripheral with one service.  It notifies the phone with the voice, as 20 ms Opus packets of 16 kHz mono at about 32 kb/s for the server (24 kb/s over direct mode, where smaller packets spend less time on the air), and with its status.  The phone writes to it to talk, to change the mode, and to say how the server's doing and who's talking.  The messages are described at the top of [`core/app/comm.h`](../../core/app/comm.h).

In cloud mode the Opus packets go on to Mumble as they are, so the phone doesn't need to decode or encode anything.  `comm_bridge.py` shows how: it logs in to Mumble and sends the packets inside its TCP connection.  In direct mode the unit broadcasts the same packets itself: see the top of [`core/app/direct.h`](../../core/app/direct.h) for what's broadcast, and `comm.h` (0x07 and 0x08) for how it reaches the phone.

The voice is turned up by an automatic gain, separate from the speaker's volume, which evens out the voice effects' levels: it settles at about 17 to 21 dB.  The settings to tune are at the top of [`core/app/comm.c`](../../core/app/comm.c): how loud the voice is made (`AGC_TARGET_DB`), how loud speech has to be for voice mode (`VOX_DB`), and how long it keeps talking after the voice stops (`VOX_HANG_MS`).  `COMM_DEBUG` prints how loud the voice is, the gain, and how long encoding takes, every two seconds.
