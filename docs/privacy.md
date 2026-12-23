# Privacy

DroneLab is a hobby project run by one person.  There's **no DroneLab account, no DroneLab server, and no analytics, advertising or tracking** in the app or the firmware.  Nothing is sent to the project, and the project can't see who uses it.

This page says what the app and the display unit do with what they know, who else can see it, and what stays on your devices.  It describes the software as it is now; if you find it saying something that isn't true, please [report it](https://github.com/rcat3/DroneLab/issues/new/choose).

## The short version

- Your **voice, texts and pictures go where you send them**, and nowhere else.  In cloud mode that includes the server's owner; in direct mode it's the units nearby.
- The app and the unit **only talk to the things you set up**: your Mumble server, your unit, your toys, your Guide or Vessel on your own network.
- The one place the app calls out on its own is **GitHub**, to see whether a newer release is out (below).
- **Your identity key never leaves your phone** unless you back it up yourself.
- **Consent is built in.**  Others can only run your toys, put words or pictures on your display, or guide you in HiveSight once you've allowed them, and you can take that back at any time.  See [Permissions](app/permissions.md).

## What the app can use, and why

| Permission | Why |
|---|---|
| **Microphone** | Talking to the hive from the phone or a headset with no unit, and nothing else.  With a unit, your voice comes from the unit's microphones. |
| **Bluetooth** (nearby devices) | Finding and linking your display unit and your toys.  On older Android, Bluetooth scanning needs the location permission as well; DroneLab doesn't read your location. |
| **Camera** | Scanning a QR code (a HiveSight invitation, the unit's hotspot), and taking a photo to send, only when you tap those. |
| **Photos and files** | Choosing a picture, sound or recording to send or play, and saving what you choose to save. |
| **Network** (internet and local network) | The Mumble server, the release check, and HiveSight sessions on your own network. |
| **Notifications** and **Do Not Disturb access** | Showing incoming texts, keeping the app running with the screen off, and the quiet mode for HiveSight sessions. |
| **Foreground service** | Staying connected while the screen is off.  Android shows a notification while it's running. |

You can refuse any of them; the features that need one stop working and the rest carry on.

## What stays on your phone

- **Your identity**: an Ed25519 key pair, kept in the phone's secure storage.  Others know you by it, and it signs your commands.  It isn't in Android's cloud backup (the app turns that off).  *Back up* in Setup → Identity writes it to a file you keep; whoever has that file can be you, so look after it.
- **Your settings**, name, avatar, channels, passphrases and Permissions rules.
- **Your texts and pictures**, as the app received them.  *Delete* takes one off your phone only; others keep their copies.
- **The command log**: who asked your unit or phone to do what, and what you answered.
- **Recordings you've saved or been sent**, and the pictures and sounds on your unit's SD card.

Removing the app removes all of it.  The identity key goes with it, unless you've backed it up.

## What the display unit does

- It **hears through its own microphones**, applies the voice effect, and plays it from its speaker.  That audio isn't recorded or kept.  It goes out only as hive voice, when you're talking on a channel.
- It **links to your phone over Bluetooth**.  It also announces itself and its channel nearby in direct mode (below).
- It keeps its settings, direct channel keys, and paired devices in its own memory.  **Someone with the unit in their hands can read them out.**  The SD card holds only what you put on it.
- Its WiFi hotspot, when you turn it on, is for you to join; it's off otherwise.

## Cloud mode: the server

In cloud mode your voice goes from the unit, over Bluetooth, to your phone, and from there over the internet to a [Mumble](https://www.mumble.info) server that the hive shares.  The server is **not run by this project**; it's run by whoever you choose to join, and they can:

- **hear** everything said on it, and read **texts** sent through it (a channel's texts go to the channel, one person's go to them alone, but the server carries all of them);
- see your **name, avatar, certificate, IP address, and when you're connected**;
- see which **channels** you're in, and keep or log what they like.

The connection to the server is encrypted in transit.  The app remembers the server's certificate the first time and warns you if it changes.  That protects you from outsiders on the way, not from the server's owner.  **Only join a server run by someone you'd trust to hear what you say.**  Photos sent over the server are held by it too.

If you run a server, you're the one who holds that information; see [Setting up a Mumble server](features/comms.md#setting-up-a-mumble-server).

## Direct mode: units nearby

In direct mode units talk to each other over the WiFi radio (ESP-NOW), with no server and no internet.

- On a channel with a **passphrase**, voice, texts and commands are encrypted (AES-128-GCM, with a key made from the channel's name and passphrase) and only people who have the passphrase can use them.  The passphrase never leaves your phone, and anyone you give it to can listen.
- The **open channel** isn't encrypted, so anyone with a unit in range can hear it.
- What isn't hidden, even on a private channel: **that a channel is there, its name, and how many units are on it**.  Every unit announces them every couple of seconds.  Don't put anything in a channel's name that you wouldn't say out loud.
- Commands, texts and words for the display are **signed**, so they can't be sent as someone else.  Voice isn't signed.

[How direct mode works](features/comms.md#direct-mode) gives the details, and the [direct range findings](hardware/direct-mode-range.md) say how far it carries (not far).

## Toys, e-stim and commands from others

Your toys connect to your phone or unit by Bluetooth, and **no manufacturer's app, account or server is involved**.  Others can only run them if you've allowed that person (and you can allow a person for some things and not others); each command is signed, logged, and can be stopped with the wearer's STOP.  Anything you don't allow is ignored.

Some of what a toy does can be seen by anyone close enough with a Bluetooth scanner, such as its name; that's how the toys themselves work and DroneLab can't change it.

## HiveSight

HiveSight sessions run on **your local network** (or a hotspot), with no server between the Guide and the Vessel.

- The Vessel's phone **tells the Guide nothing about its person** beyond the session itself; what the app knows of you (your name, your toys, how hard they're running) is used only on your phone, for the words and effects in what you're playing.  Anything you've set to *Ignore* stays ignored.
- **The Guide sees and hears what they send, and chooses what you get.** 
- The Guide and the phone set up their link with TLS, and the Guide's programmable interface needs a token.  Treat the video and sound of a live session as visible to **other people on the same network**: a home router or a hotspot you control is fine; a public WiFi isn't.
- **Recordings are signed, not secret.**  A `.hivesight` file proves who made it and that it's whole, but anyone with the file can see what's in it, and it carries the author's identity.  A *share* link served from a Guide's computer is open to whoever on the network has the link.
- The optional **authoring server** and its generators (pictures, speech, video) run on your own computer or one you point it at, and send what they're asked to make to the service you've set up.  Check the privacy of any online service you connect.

## The one call the app makes by itself

On start, and then once a day while it's open, the app asks GitHub for the **latest release** of this project, over HTTPS, to show an "update available" banner.  GitHub, like any website, sees your IP address and that your app asked.  Nothing else about you is sent.  The web installer for the firmware is a page on GitHub Pages and works the same way; it also loads its installer script (esp-web-tools) from unpkg.com, so unpkg sees your IP address too.

Updating a unit's firmware from the app sends the release's firmware file to the unit over Bluetooth; it isn't uploaded anywhere.

## Children

DroneLab is an adult project: it's about kink, toys and erotic play.  It isn't for anyone under 18, and the project doesn't knowingly serve anyone under that age.

## Your control

- Turn off anything in [Permissions](app/permissions.md), or set a category to *Nobody*, whenever you like.
- Leave a HiveSight session at any moment, and stop toys at any time.
- Delete your texts and pictures from your phone; remove the app to remove everything.
- To stop being known on a server, change your name (or your identity) and tell the server's owner to remove the old one: only they can.

## Questions and changes

Questions about what DroneLab does with data can be asked in [Discussions](https://github.com/rcat3/DroneLab/discussions).  A security or privacy *vulnerability* goes to the private route in [SECURITY.md](../SECURITY.md).

If a feature ever changes any of this, for instance by calling out to a new service, this page changes in the same release, and the release notes say so.
