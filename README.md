# DroneLab

![DroneLab, from KatCorp Drone Systems Division](docs/images/dronelab_banner.png)

<p align="center"><img src="docs/images/dronelab_worn.jpg" width="420" alt="A DroneLab speaker model worn in a gas mask, its display lit with the KatCorp cat"></p>

## What is DroneLab?

KatCorp Drone Systems Division is pleased to announce DroneLab: an experience platform for latex drones.

DroneLab makes the drone experience real, as far as it can be, and gives you new ways to connect with the hive, or to go somewhere on your own.  It has three parts, and you can use any of them without the others:

| | |
|---|---|
| <img src="docs/images/icons/hivemind.svg" width="72" alt="HiveMind icon"><br>**[HiveMind](docs/features/comms.md)**<br>*Connect* | Link the whole hive into one mind.  Talk to other drones like a radio, text them, and, with their consent, run their toys and put words and pictures on their displays.  Over the internet, or unit to unit while in close proximity |
| <img src="docs/images/icons/hivesight.svg" width="72" alt="HiveSight icon"><br>**[HiveSight](docs/hivesight/README.md)**<br>*Be guided* | Put a phone in a "Cardboard style" VR headset and let someone, or something, take you somewhere: a friend or partner running a live session, a recording made by someone else, or a computer or an AI as your Guide.  Make experiences for others, play theirs, or have one made just for you. |
| <img src="docs/images/icons/display-unit.svg" width="72" alt="The display unit icon"><br>**[The display unit](#the-display-unit)**<br>*Wear it* | A glowing round touch screen that screws into the voice port on a compatible MSA Millenium¹ gas mask: it shows your designation, images and animations, lights up as you speak, and in the speaker model gives you a new voice.  It's the hive's face and voice on the outside of the mask, and an accessory to both HiveMind and HiveSight. |

All of it runs from the **[DroneLab app](docs/app/README.md)**: on an Android phone, or a Linux or Windows computer.  The display unit is the part you build.

**Who it's for:** latex and rubber drones that require an upgrade to the latest hive networking protocols and speech coding units... and anyone else who wants to feel connected, guided or looked after: partners, friends, cosplayers, costume and prop makers, and anyone with a compatible mask who needs some tech bling.

**What it is, really:** a hobby project with its source published: an app, firmware and 3D printable housings for an off-the-shelf Waveshare display board, free to build, change and share for non-commercial use (see [License](#license)).  KatCorp isn't a real company, and DroneLab isn't sold.  You install the app yourself, and build your own display unit (see [Get started](#get-started)); nothing needs soldering.

## HiveMind: one mind, wherever the hive is

<table>
<tr>
<td width="290" align="center"><a href="docs/app/voice.md"><img src="docs/images/app_hivemind.png" width="270" alt="The DroneLab app's Voice tab: the Cloud Server and Direct channels, each with the one talked to and the others to move to, and the talk button"></a></td>
<td>
<p>Link every drone into one mind, with or without a display unit.  In the DroneLab app you can:</p>
<ul>
<li><b>Talk to the hive.</b>  Push to talk, or just speak, and your voice, through the effect of your choice, goes straight into every other drone's headphones.</li>
<li><b>Text the hive.</b>  Any drone can text any other, or a whole channel, with photos and reactions.</li>
<li><b>Send and receive orders.</b>  With a drone's consent, you can run its toys, put words or a picture on its display, or play a sound from its speaker.  And the same goes for you.</li>
</ul>
<p>Consent comes first: you choose whose orders are followed, and you can change your mind at any time.  Someone new must always ask.</p>
<p><a href="docs/app/voice.md">Talking</a> · <a href="docs/app/text.md">Texting</a> · <a href="docs/app/control.md">HiveMind Control</a> · <a href="docs/app/permissions.md">Permissions</a> · <a href="docs/features/comms.md">How HiveMind works</a></p>
</td>
</tr>
</table>

## HiveSight: be guided

*Experimental.*  One person, the **Vessel**, puts a phone in a "Cardboard style" virtual reality headset and wears headphones over it.  The **Guide** decides what they see and hear: a picture or a video in 3D, a slowly turning spiral, words that type themselves out (like a terminal or dial-up modem), binaural beats, a voice in their ear, and, if the Vessel allows it, the Guide may control their toys.  The Vessel is always in charge of the off switch: hold a button to leave, switch the flashing light pulse and the toys off for good, and no Guide can start without being allowed.

<p align="center">
<img src="docs/images/hivesight/headset_view.png" width="480" alt="The Vessel's view in the headset: the DroneLab logo, a spiral and a few words, drawn once for each eye">
</p>

The Guide can be:

- **A person**, running a live session from a Linux or Windows computer, with a camera, videos, a microphone and a panel of controls: a partner in the same room, or a friend in the next room on the same network.
- **A recording**: a session someone made, which plays by itself on the Vessel's phone with no Guide and no network.  Record a session as you run it, edit it on a timeline, and share it with a QR code.  The recording is downloaded for offline playback.  Make experiences for other people, or sample theirs.
- **A script or an AI**, which can run a session live, or build a whole recording from an idea.

<p align="center">
<a href="docs/hivesight/guiding.md"><img src="docs/images/hivesight/guide_run.png" width="620" alt="The Guide's page: a preview of what the Vessel sees, with panels for sound, spiral and toys"></a>
</p>

[About HiveSight](docs/hivesight/README.md) · [Being guided](docs/hivesight/being-guided.md) · [Guiding](docs/hivesight/guiding.md) · [Recordings](docs/hivesight/recordings.md) · [AI guides](docs/hivesight/ai-guides.md)

## The display unit

The display unit attaches to compatible MSA Millenium gas masks.¹  It screws into the mask's voice port: a glowing 1.75" round touch screen.  It shows designation, images and animations, lights up as your drone speaks, and in the speaker model gives your drone a new voice: synthetic, robotic, or a collective of many.  It links to your phone with Bluetooth.  The hive may issue you "orders" that control what's displayed on the screen or played from the speaker.  It isn't strictly needed for HiveMind or HiveSight, but it makes both better.

### What it does

<table>
<tr>
<td width="190" align="center"><a href="docs/features/voice-effects.md"><img src="docs/images/screens/voice_effect.png" width="170" alt="The Voice Effect page"></a></td>
<td>
<h3>Voice Changing Effects</h3>
<p>The speaker model changes the wearer's voice on the display unit itself, in real time, and plays it out of a speaker in the housing.  Ten presets, from <i>Natural</i> and <i>Female</i> to <i>Android</i>, <i>Robot</i>, <i>Dalek</i>, <i>Drone</i> and <i>Borg</i>.  The unit hears its own speaker and cancels it out of its microphones, allowing speaker and microphone to coexist in such close proximity without feedback.</p>
<p><a href="docs/features/voice-effects.md">Voice effects →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/comms.md"><img src="docs/images/screens/comm_status.png" width="170" alt="The Comms status screen"></a></td>
<td>
<h3>HiveMind (Comms)</h3>
<p>The display unit is the hive's voice and face on the outside of the mask: it links to your phone over Bluetooth, and the display shows which drone is transmitting, with its avatar.  A cheap Bluetooth camera remote makes a talk button.</p>
<p>HiveMind can operate in two modes:</p>
    <ul><li><b>Cloud mode:</b> through the wearer's phone to the hive's <a href="https://www.mumble.info">Mumble</a> server, so distance doesn't matter.  People without a mask join from the DroneLab app or any Mumble app.  Set up your own Mumble server, or pay a third party for managed hosting.  The choice is yours.</li><li><b>Direct mode</b> <i>(experimental)</i>: unit to unit over the radio, with no server, internet or phone signal.  For demos, scenes and drones close together, across a room at most: the board's small built-in antenna doesn't reach far (<a href="docs/hardware/direct-mode-range.md">why</a>).  Encrypted channels, and relaying through the drones in between.</li></ul>
<p><a href="docs/features/comms.md">HiveMind (Comms) →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_halo.png" width="170" alt="The Halo visualizer"></a></td>
<td>
<h3>Sound Visualizers</h3>
<p>Seven animated displays of the wearer's voice and whatever the speaker is playing: KITT's voice box, a 3D spectrum terrain, an oscilloscope, a spinning halo, an aurora, orbits and ripples.</p>
<p>The simplest is the <a href="docs/features/voice-ring.md">voice ring</a>: a glowing ring around the edge of the display that pulses as the wearer speaks.</p>
<p><a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_kitt.png" width="88" alt="KITT" title="KITT"></a> <a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_terrain.png" width="88" alt="Terrain" title="Terrain"></a> <a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_scope.png" width="88" alt="Scope" title="Scope"></a> <a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_orbit.png" width="88" alt="Orbit" title="Orbit"></a> <a href="docs/features/visualizer.md"><img src="docs/images/screens/visualizer_ripples.png" width="88" alt="Ripples" title="Ripples"></a></p>
<p><a href="docs/features/visualizer.md">Sound Visualizer →</a> · <a href="docs/features/voice-ring.md">Voice Ring →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/toys.md"><img src="docs/images/screens/lovense_control.png" width="170" alt="The Toys Control page"></a></td>
<td>
<h3>HiveMind Control for Toys</h3>
<p>Take orders from the hive.  With your consent, other drones can run your toys from their phones, wherever they are: one drone, or a group of them.  You choose who has such control, and whether several people share it or take turns.  DroneLab's consent model puts you in control of how you want to be controlled.</p>
<p>Lovense toys are supported and tested.  Magic Motion has been tried with the Candy, and We-Vibe and Kiiroo toys should work too, but they're untested, so please <a href="docs/features/toys.md#does-yours-work">tell us whether yours does</a>.  Up to three run at once, straight from the unit over Bluetooth, with no manufacturer's app.  The <a href="docs/features/toys.md#supported-toys">full list, and the exceptions</a>, are on the toys page.  Support for additional toys of all kinds is in the works.  Toys run by channel, so every drone's toys can be different and still obey the same orders: levels, patterns (including your own), and reactions to your voice, movement or stillness.</p>
<p><a href="docs/features/toys.md">HiveMind Control for Toys →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/e-stim.md"><img src="docs/images/app/estim_find_limits.png" width="170" alt="Finding your limits: a step button, I FEEL IT and THIS IS MY LIMIT for each channel"></a></td>
<td>
<h3>HiveMind Control for E-stim</h3>
<p>Surrender the controls of your compatible E-stim box to the hive (if you like).  Set your limits with an easy calibration procedure.  You pick your minimum and maximum intensity.  All commands are then scaled to your calibrated range, so nothing exceeds your limits.  You choose who has this control: nobody can play your box until you allow them.  Multiple options (including physical buttons) for "emergency stop".  Currently supports the DG-LAB Coyote 3, with plans to support the MK-312BT in the future.</p>
<p>E-stim can hurt you if it's used carelessly, and some people must not use it at all.  Read all <a href="docs/app/e-stim-safety.md">safety notes</a> and understand the risks before using this feature.</p>
<p><a href="docs/features/e-stim.md">HiveMind Control for E-stim →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/images.md"><img src="docs/images/screens/images_katcorp.png" width="170" alt="The KatCorp logo on the display"></a></td>
<td>
<h3>Images</h3>
<p>Any picture or animated GIF, built in or from a micro SD card.</p>
<p><a href="docs/features/images.md">Images →</a></p>
</td>
</tr>
<tr>
<td width="190" align="center"><a href="docs/features/terminal.md"><img src="docs/images/screens/terminal.png" width="170" alt="The Terminal"></a></td>
<td>
<h3>Terminal</h3>
<p>Text typed on a phone appears on the display as a green-screen terminal, letter by letter.  Authorized handlers can send messages to it from the app.</p>
<p><a href="docs/features/terminal.md">Terminal →</a></p>
</td>
</tr>
</table>

#### Also on board

- **Remote operation:** the app runs the whole display unit from a phone over Bluetooth, so you don't need to see the screen to operate the unit.  While only Android, Linux and Windows are supported today, devices without the app (including iPhones) can access some functions through the display unit's own WiFi hotspot, in a web browser.  [The app's Remote](docs/app/remote.md) · [Hotspot remote](docs/features/phone-remote.md)

<p align="center">
<a href="docs/app/remote.md"><img src="docs/images/app_remote.png" width="270" alt="The DroneLab app's Remote tab, with the unit's sound and voice effect controls"></a>
</p>

- **Sound:** plays WAV, MP3 and FLAC files from the SD card through the speaker.  Send short sounds to play from other drones' speakers, and they can send sounds to yours, if you allow them.  [Sound](docs/features/sound.md)
- **Recording:** records voice effect output to the phone or a computer for videos, or feeds it to a video call or streaming software as a microphone.  [Voice Lab](docs/features/voice-lab.md)
- **All-day battery:** the speaker model runs about 13.5 hours on a charge, or about 9.5 with HiveMind comms on, and charges over USB-C without leaving the mask.

See [Features](docs/features/README.md) for everything it does.

### How it works

Each unit is built around one off-the-shelf board, the [Waveshare ESP32-S3-Touch-AMOLED-1.75](https://docs.waveshare.com/ESP32-S3-Touch-AMOLED-1.75).  It has the display, the processor, two microphones, a speaker amplifier, a micro SD card slot, WiFi, Bluetooth, a motion sensor and a battery charger, all on one round circuit board about the size of a coaster.  The DroneLab firmware runs on it.  A 3D printed housing holds it, with a battery and, in the speaker model, a speaker, and screws into the mask's voice port by the same thread as the original cover.

![How it works: the DroneLab unit hears your voice through the mask and plays the voice effect out of its speaker; over Bluetooth it runs Lovense toys and links to the DroneLab app on your phone, which plays the hive's voices in your headphones and connects to the hive's Mumble server in cloud mode; in direct mode, units talk to each other over the radio](docs/images/how_it_works.jpg)

#### The two models

[![The two models, to scale: the speaker model (left) and the low-profile model (right)](docs/images/housings_to_scale.png)](docs/build/README.md)

| | |
|---|---|
| [![The speaker model](docs/images/speaker_housing_1_75.png)](docs/build/speaker-housing.md) | **The speaker model** is the full upgrade: every feature, with a speaker facing out below the display for voice changing effects and sound, and a 2000 mAh battery for about 13.5 hours.  The display is held level by a turning collar while it's screwed in.  It stands about 33 mm out of the mask, and its sloped chin clears the filter mount below the port.  This is the recommended unit to build. |
| [![The low-profile model](docs/images/low_profile_housing_1_75.png)](docs/build/low-profile-housing.md) | **The low-profile model** is the entry-level unit: no speaker, so no voice effects or sound, but everything else, in a slim round housing that stands only about 23 mm out of the mask.  Fewer parts, a smaller battery for about 4.5-5.5 hours, and the quickest simplest build with the least amount of parts. |

#### Specifications

| | |
|---|---|
| Display | 1.75" round AMOLED, 466 x 466, capacitive touch |
| Processor | ESP32-S3, two cores at 240 MHz, 8 MB PSRAM, 16 MB flash |
| Audio | Two microphones with echo canceling; speaker amplifier (speaker model) |
| Wireless | WiFi, Bluetooth LE, ESP-NOW for direct-mode comms |
| Sensors | Motion sensor, for the built-in spirit level and motion reactions |
| Storage | Micro SD card for images and sounds |
| Battery | 2000 mAh (speaker model, about 13.5 h) or 700-850 mAh (low-profile, about 4.5-5.5 h), charged over USB-C |
| Fits | The voice port of compatible gas masks: made to fit the MSA Millennium's¹ |
| Apps | Android phone app, and a Linux and Windows computer app (iPhone users can run the unit with the WiFi hotspot remote) |

## Get started

Pick what you want to do.  Everything is free, and nothing needs soldering.

- **Join a hive, or be guided (live or recording).**  [Install the app](docs/app/installing.md) on an Android phone, join [a hive's server](docs/features/comms.md#setting-up-a-mumble-server), and talk, text and play recordings.  No display unit needed.
- **Guide someone.**  Install the app on a [Linux](docs/app/installing.md#on-a-linux-computer) or [Windows](docs/app/installing.md#on-a-windows-computer) computer and read [Guiding](docs/hivesight/guiding.md).
- **Wear a display unit.**  DroneLab isn't sold.  KatCorp's units are built by their owners, from parts anyone can buy and a 3D printed housing: your own printer, a makerspace's, or a [print service](docs/build/README.md#no-3d-printer).  No soldering, no electronics experience: the battery and speaker plug straight into the board.  If you can follow a recipe and use a screwdriver, you can build one.

The [**Build Guide**](docs/build/README.md) walks you through the unit, step by step:

1. **[Choose a model and order the parts](docs/build/README.md)**: the board, a battery, a speaker for the speaker model, screws and a few craft supplies.
2. **Print the housing**: PLA, plus a little TPU, or [have it printed](docs/build/README.md#no-3d-printer).  See the [speaker model](docs/build/speaker-housing.md#2-print-the-parts) or the [low-profile model](docs/build/low-profile-housing.md#2-print-the-parts).
3. **Put it together**: the [speaker model](docs/build/speaker-housing.md#3-put-it-together) or the [low-profile model](docs/build/low-profile-housing.md#3-put-it-together).
4. **[Install the firmware](docs/building-firmware.md)** over USB, straight from the browser with the [web installer](https://rcat3.github.io/DroneLab/).
5. **[Set it up](docs/build/first-start.md)**: rotation, leveling it in the mask, and your images and sounds on an SD card.
6. **[Install the app](docs/app/installing.md)** and pair it with the unit.

<p align="center"><a href="https://github.com/rcat3/DroneLab/releases/latest"><img src="docs/images/downloads/download_latest.png" width="520" alt="Download the latest release: app, firmware and 3D printed parts"></a></p>

## Documentation

**The app and the hive**

- **[Installing the App](docs/app/installing.md):** the DroneLab app for Android and Linux, from the [releases page](https://github.com/rcat3/DroneLab/releases/latest).
- **[Using the App](docs/app/README.md):** talking to the hive, texting, controlling others' toys, recording, the remote, permissions, and updating the unit.
- **[HiveMind](docs/features/comms.md):** how the hive's voice and commands work, and setting up a server.

**HiveSight**

- **[HiveSight](docs/hivesight/README.md):** what it is, what it needs, and staying safe.
- **[Being guided](docs/hivesight/being-guided.md)**, **[Guiding](docs/hivesight/guiding.md)**, **[Recordings](docs/hivesight/recordings.md)** and **[AI guides](docs/hivesight/ai-guides.md)**.

**The display unit**

- **[Build Guide](docs/build/README.md):** choosing a model, the parts, printing, assembly and setup.
- **[Installing the Firmware](docs/building-firmware.md):** the web installer, flashing a release by hand, or building it yourself.
- **[Using the Display](docs/using-the-display.md):** finding your way around, and turning it on and off.
- **[Features](docs/features/README.md):** each feature in detail.

**Under the hood**

- **[The board](docs/hardware/waveshare_esp32s3_touch_amoled_1_75.md):** technical notes on the ESP32-S3-Touch-AMOLED-1.75: power, audio and the echo canceller.
- **[Developing](docs/development/README.md):** how the firmware is put together, adding a feature or a board, the HiveSight recording format and API, and contributing.
- **[Hardware designs](hardware/README.md):** the housings' OpenSCAD designs, and how they're organized.
- **[Former Boards](docs/other-boards.md):** the other Waveshare displays the firmware used to run on, and the commits to build it from for them.

Questions, build reports, or a unit of your own to show off? Post them in [Discussions](https://github.com/rcat3/DroneLab/discussions). Found a bug? Open an [issue](https://github.com/rcat3/DroneLab/issues/new/choose).  Found a security or safety problem?  Please report it privately: see [Security](SECURITY.md).  What the app and unit do with your data is in [Privacy](docs/privacy.md).

## License

DroneLab is the realization of some fun ideas I've been thinking about for some time.  I'd love to see the community enjoy it.  The firmware, app and tools are licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE).  You're free to build them, flash them to your own boards, change them and share them, as long as it isn't for a commercial purpose, and as long as you pass on the license and the copyright notice with anything based on them.  Selling them, or devices running them, needs permission.  Third-party code keeps its own license (see [Third-party notices](THIRD_PARTY_NOTICES.md)), and the housings in `hardware/` have their own Creative Commons licenses, some of them based on other people's designs (see [`hardware/`](hardware/README.md#licenses)).

Contributions are welcome as pull requests.  Code you contribute is licensed to Rubber Cat under the MIT License (see [Contributing](docs/development/contributing.md)).

## About KatCorp

<img src="docs/images/katcorp_logo.png" width="360" alt="KatCorp Drone Systems Division">

KatCorp is fictional and is not a real company.  DroneLab is a hobby project by Rubber Cat.

## Trademarks

¹ MSA and Millennium are trademarks of MSA Safety Incorporated.  DroneLab is an independent project.  It isn't made, licensed, approved, sponsored or endorsed by MSA, and its housings aren't MSA products, parts or accessories.  The name is used only to say which mask's voice port the housings are made to fit: "compatible" means that, and nothing more.

**Not protective equipment.**  Fitting DroneLab puts a 3D printed part in the mask's voice port, so a mask with it fitted is a costume, not a respirator: don't rely on it for protection from anything.  Likewise, Waveshare, DG-LAB, Lovense, WeVibe, Magic Motion, Kiiroo, Mumble and the other product and company names here are trademarks of their owners.  They're used only to say what the project is built on or works with, and none of those companies makes, sponsors or endorses DroneLab.
