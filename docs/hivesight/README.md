# HiveSight

*Experimental.  Android phone and a headset for the Vessel; a Linux or Windows computer for the Guide.*

HiveSight is DroneLab's way of being guided.  One person, the **Vessel**, puts a phone in a "cardboard style" virtual reality headset and puts on headphones.  Someone or something else, the **Guide**, decides what they see and hear: a picture or a video, a slowly turning spiral, words that drift and type themselves across the view, binaural beats, a voice in their ear, and, if the Vessel allows it, their toys.

The Guide can be:

- **A person**, running a live session from a computer, with a camera or videos, a microphone and a panel of controls.
- **A recording**, made by anyone, that plays on the Vessel's phone by itself: no Guide, no network, nothing needed but the file.
- **A script or an AI**, which drives a session live, or writes a whole recording from a prompt.  A computer can be your Guide.  How fitting!

So there are three things you can do, alone or together:

| | |
|---|---|
| **Be guided** | Put on the headset and let a Guide take you somewhere: live, from a friend or partner in the room, or from a recording you were sent, found or made.  See [Being guided](being-guided.md). |
| **Guide someone** | Run a live session for a Vessel on the same network, from the Guide control panel on a Linux or Windows computer.  See [Guiding](guiding.md). |
| **Make experiences** | Record a session as you run it, edit it on a timeline, or have an AI build one from an idea, then share it with a QR code.  A recording can even branch, like a choose-your-own-adventure.  See [Recordings](recordings.md), [Stories](stories.md) and [AI guides](ai-guides.md). |

Recordings are signed files, from a few kilobytes for words and settings to a few gigabytes for a video.  You can make them for other people, play other people's, or play ones a script made for you alone.

## What's in a session

Everything the Guide controls is drawn or played on the Vessel's phone, so it works the same whether it's live or recorded:

- **Picture**: the Guide's camera, a video, a still image, a color or black, shown in 3D if it's stereo.  A built-in test pattern and the KatCorp and DroneLab logos are in the box.  Fades and dissolves between them.
- **Spiral and color**: a hypnotic spiral turning over the picture or simple color cards.  You control the details.
- **Words**: phrases that appear on the view, in several styles, typing themselves out, or drifting, fading and pulsing, in front of the picture at a depth the Guide chooses.  Perfect for subliminal messages.
- **Sound**: the Guide's voice, with voice effects, music and video sound, binaural beats, and noise to carry them.
- **Light pulse**: a flashing light at a rate the Guide sets.  It's off unless the Vessel turns it on (see [Safety](#safety)).
- **Toys**: the Vessel's [toys](../features/toys.md), through their display unit or their phone, at levels or patterns the Guide sets, if the Vessel allows it.

## Safety

HiveSight puts someone else in charge of what you see and hear, so it asks first, and keeps you in control:

- **A Guide only guides you if you let them.**  A first invitation, or a recording from someone new, asks whether you want to allow that person.  *HiveSight* in [Permissions](../app/permissions.md) can be set to *Nobody* to refuse everyone.
- **You can leave at any moment**: long-press and choose Leave, or press Back.  It works with the headset on, and stops the toys.
- **The flashing light pulse is off unless you turn it on.**  *Ignore light pulses*, in Setup → Permissions → HiveSight, never shows it, whoever guides you.  A recording that uses it says so before it plays, with a warning that flashing lights can trigger seizures in people with photosensitive epilepsy.  Don't play it with the pulse if that might be you.
- **Your toys are separate.**  A Guide can only use them if you've allowed them on *Vibe*, and *Ignore toys* stops it altogether.  They stop when the session ends, you leave, or the link drops.
- **The Guide has a BLACKOUT button** that takes everything off the view at once, and a STOP TOYS button for the toys.
- **Recordings are signed.**  The phone checks that a recording is whole and is from who it says, and shows you who made it and what it uses before it plays.

HiveSight isn't a medical or therapeutic product, and it makes no claims about what it does to anyone.  It's a toy for adults, and you're responsible for yourself: don't use it while driving, or anywhere you could hurt yourself by being unaware of the room.

## What it needs

| | |
|---|---|
| **The Vessel** | An Android phone with Android 11 or newer, with the [DroneLab app](../app/installing.md), and a headset that holds the phone in front of the eyes (the cardboard kind that costs a few dollars is fine) and headphones.  Their [display unit](../build/README.md), if they have one, can stay nearby to run their toys.  The VR headset doesn't fit under a gas mask, so the Vessel doesn't wear the gas mask during a session. |
| **The Guide, live** | A Linux computer (Ubuntu 22.04 or newer, or the like) with the [DroneLab app for Linux](../app/installing.md#on-a-linux-computer), or a Windows 10 or 11 computer with the [app for Windows](../app/installing.md#on-a-windows-computer), on the same network as the Vessel.  A camera, microphone and videos are optional.  The app tells you if it needs more packages. |
| **Recordings** | Nothing but a phone to play them.  To make or edit them: the Guide's computer, or a script or AI with the [authoring server](ai-guides.md). |
| **Same network** | A live session runs over the local network: a router, even one with no internet, or a phone's hotspot.  There's no server in between, so it keeps working far from the internet. |

For a minimalist configuration, the display unit isn't needed for HiveSight at all, nor is a server: it's the app, a phone and a headset.  Toys work without it too: the phone runs them itself over Bluetooth (see [Pairing and Mapping](../app/control.md#setup-pairing-and-mapping)).

## Where next

- [Being guided](being-guided.md): joining a session, playing a recording, leaving, and what you can switch off.
- [Guiding](guiding.md): setting up the Guide, inviting a Vessel, running the controls.
- [Recordings](recordings.md): playing, making, editing and sharing them.
- [Stories](stories.md): recordings that branch, on choices, toys, the time and what's happened so far.
- [AI guides](ai-guides.md): scripts, AI clients, and building a recording from an idea.
- [HiveSight in the developer docs](../development/README.md): the recording format, the sender, the API.
