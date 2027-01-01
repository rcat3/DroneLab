# Guiding

You're the **Guide**: you decide what a Vessel sees and hears.  The Guide runs in the DroneLab app for [Linux](../app/installing.md#on-a-linux-computer) or [Windows](../app/installing.md#on-a-windows-computer), on a computer on the same network as the Vessel.  Back to [HiveSight](README.md).

## Setting up

1. **Install the app** for [Linux](../app/installing.md#on-a-linux-computer) or [Windows](../app/installing.md#on-a-windows-computer), and open it.  Tap the **HiveSight** tab in the bottom bar, then **Start a live session**.  The window grows to fit.  (**Create and manage recordings** is under it.)
2. **Install what it asks for.**  On Windows the app carries everything the Guide needs, so there is nothing to install: go on to *Start sender*.  On Linux, the Guide's *sender*, the part that makes the picture and sound, uses Python with GStreamer and a few more packages.  If something's missing, the Guide lists it and offers **Set up this computer**, which installs it for you after asking for your password (or **Copy the commands instead**, to run in a terminal yourself).  See [installing](../app/installing.md#on-a-linux-computer).  Then *Start sender*.
3. **Pick your inputs.**  The Session panel's *Sender* tab has the *Media* and *Music* folders your videos, pictures and tracks are in (`~/Videos` and `~/Music` to begin with).  *Send my voice* and the *Microphone* to use (the computer's, or your display unit's if it's connected) are under *Sound → Voice*.  A camera is chosen under *Picture → Source*.  Once one is chosen, the sliders button in the top bar opens its own settings (power line frequency, exposure, brightness, saturation and whatever else that camera offers), which change live.  None of it is needed: a session can run on videos, pictures and words alone.
4. **Get the Vessel on the same network.**  A router, with or without the internet, or a phone's hotspot (if it's the Vessel's phone, the computer joins it).  Start the session after you've joined it, so the invitation carries the right addresses.  The display unit's own WiFi hotspot is too slow for the picture.

## Starting a session and inviting the Vessel

In the **Session** panel, *Start a session*.  Then:

- **Invite…** sends the Vessel an invitation as a text, with a Join button, in a conversation with them or a channel (see [Being guided](being-guided.md#joining-a-live-session)).  It works over the server, or over direct comms between two units.
- **Show code** shows a QR code the Vessel scans from the HiveSight page.  It needs no server or display unit.

A session stays open for 12 hours, shown beside it ("Open until...").  The *Vessels* tab lists who's joined, with how their connection is doing (frames a second, bit rate, lost packets and delay), their battery, and whether they allow the light pulse, and removes anyone.  **End** closes the session for everyone.  The Vessel has the last word: they can always leave, whatever you do.

Only Vessels who've allowed you can join, and each says yes to you the first time.  What you can't do is anything they've turned off: the light pulse if they ignore it, and toys if they ignore those.  Before the view opens a Vessel is also told what you could do with their toys, can allow you a kind you're not on the list for, and can join without them, so a Vessel's toys can be unavailable for one session only.

## Playing 360° pictures and videos live

A 360° video or picture has to be played in a **360° session**: turn on *360° session* in the Session panel's *Sender* tab.  (If you play a 2:1 file in an ordinary session, the Guide offers to switch.)  Switching restarts the sender, so the Vessels drop and reconnect by themselves within a minute or so.  In a 360 session a 2:1 video or picture is a 360° one, a square one is a stereo pair of them (only one eye is shown), and ordinary and 3D video and pictures still play, in a corner of the frame.  The Vessel looks around with the phone's motion, and a double tap recenters.  *Action: left / right* and *up / down* (Picture → Source) turn their view as you move them; 0° puts the middle of the file in front and its edges behind.  Each new picture is aimed at wherever they're looking when it comes up, and *Bring the action in front of them now* does the same at any time.  The picture's *Shown as* setting is *Guess* to begin with: if a picture looks stretched or has a seam, check it isn't set to a stereo layout.  A 360 session uses a bigger picture, so it needs a faster network (the bit rate defaults to 20 Mb/s).

## The Guide's page

<img src="../images/hivesight/guide_setup.png" alt="The Guide's page in the Setup layout: the session with a Vessel's picture, and the Session, Picture and Sound panels">

The window is built to stay open for a whole session, and everything important is always there:

**Always on screen**

- **The top bar**: the session's status, **BLACKOUT** (takes everything off the Vessel's view at once), the **microphone** (mute, a level meter and push-to-talk), **STOP TOYS** for every Vessel, **RECORD**, the **recordings** menu (the pencil), **SCRIPTS** (see [AI guides](ai-guides.md)), and the **Layout** menu.
- **The preview**: what the Vessel sees, as it's sent.  With more than one Vessel it follows one of them, the first to join until you pick another with the eye beside their name; *Listen* follows the same one.
- **Quick controls** under it: *Fade*, *Master* volume, your scenes, and the words' *Previous*, *Next* and *Clear*, with the phrase on screen.

<img src="../images/hivesight/guide_run.png" alt="The Run layout: the preview on the left, with the Sound, Visuals and Toys panels">

**The panels**, in columns across the rest of the window.  Each column has a drop-down to pick which panel it shows, so you can arrange the screen to suit the session.  The layouts *Setup*, *Run* and *Words* are in the Layout menu, and you can save your own.

| Panel | What's in it |
|---|---|
| **Session** | *Session* (start, invite, end), *Vessels*, *Sender* (folders, 360°, restart) and *Calibrate* (see below). |
| **Picture** | *Source*: what's on air (a 360° video or picture too: see below), with a next one cued.  Black, Camera, Color, Image, File and Built-in (a test pattern, the KatCorp and DroneLab logos), with a Fade or a dissolve between them, and a file's play, pause and seek.  *Look*: color treatment and dimming.  *Screen and video*: the stereo layout and quality. |
| **Sound** | *Mix*: the levels and left–right balance.  *Voice*: *Send my voice*, the microphone, and your voice through a voice effect preset or your own adjustments (pitch, formant, robot, echo, reverb), with noise suppression.  *Music*: tracks from a folder, crossfaded.  *Noise*: binaural beats, with buttons for the brain wave bands, and background noise (engine hum, brown, pink or white) that plays with or without them.  *Listen*, under the preview (on a computer), plays here what a Vessel hears; use headphones, or your microphone picks it up. |
| **Visuals** | *Spiral*: how much, how fast, how many arms, its color.  *Light pulse*: rate, depth and color, off by default and shown only to Vessels who allow it. |
| **Words** | *Cues*: phrase lists you step through; *Phrase*: how one looks and moves (typed out like a terminal, drifting, fading, pulsing), with where it floats in depth, and what should come next after a pause. |
| **Toys** | A Vessel's toys by channel (V1–V6): levels or patterns, speed, and STOP. |
| **Scenes** | Everything at once (voice, mix, beats, spiral, light pulse), saved and brought back with one click. |

**Words** work from lists of phrases you step through with *Previous* and *Next*, each with its own look: a plain still, a green terminal that types itself out, drifting, whispered or shouted.  A phrase can carry on typing after a pause.

<img src="../images/hivesight/guide_words.png" alt="The Words layout: the cue list with Obey showing, the phrase's look, and the Visuals panel">

Each panel shows its main controls, and keeps the rest in sections that fold open.  Sliders and presets can be kept: a changed setting says *Changed from Natural*, with *Revert* and *Save as preset*.

## Calibrating the headset

The *Calibrate* tab sets how the picture is drawn for the Vessel's headset: **lens spacing** and **height**, the **distortion** of the lenses, **zoom**, **convergence** and **vertical** alignment of the two eyes.  The settings are saved on the Vessel's phone, so you only need to do it once for a headset.  *Grid* draws a grid to line things up by, and *Stats on the Vessel* shows the connection's numbers in their view.  With several Vessels, every phone takes the same values.

### Lining up a stereo camera's eyes

A stereo USB camera's two lenses are never quite level with each other, and the difference makes the picture hard to look at in the headset.  The sender can measure it once and then crop the eyes to line up, by itself, every time that camera is used.  It needs OpenCV (on Debian or Ubuntu, `sudo apt install python3-opencv`) and the checkerboard in `tools/hivesight-sender/checkerboard/`, printed at 100% on A4 or US Letter and stuck flat on something stiff.  Measure the 100 mm bar printed under it: if it isn't 100 mm, give the real size of a square with `--square-mm`.

1. `tools/hivesight-sender/calibrate_stereo.py capture POSES --device /dev/v4l/by-id/...-video-index0` opens the camera's picture and keeps a frame each time the board is seen in both eyes, held still, in a pose unlike the ones kept.  Move the board about, near and far, tilted every way and towards the edges, until it chimes (about 20 poses).
2. `calibrate_stereo.py solve POSES --install` works out how far each eye has to move and saves it where the sender looks.  If it names a pose with a badly found corner, leave that one out with `--skip` and solve again.
3. `calibrate_stereo.py verify POSES` says how far apart vertically the eyes' corners are before and after.  Some is left for a board close to the camera and off to the side; that is the lenses' distortion, not a fault.

The correction belongs to that camera, so it is only needed once.

## Voice

Your voice goes to the Vessel through the effect you pick, made on your computer.  The effects include the display unit's own presets (Natural, Female, Robot, Dalek and the rest, the same sound as on a mask), with more you can shape in the *Adjust* section.  Whichever microphone you choose, the Vessel hears you through the effect, and *Mic live* and *Push-to-talk* in the top bar control when you're heard.

## Toys

The Vessel's toys run through their display unit, nearby and on, or, with no unit, from their phone, under the permissions they've set.  Pick a Vessel in the Toys panel, then a level per channel or a pattern with a speed.  Toys stop when the session ends, the Vessel leaves, or the link drops, and **STOP TOYS** stops every Vessel's at once.  See [Toys](../features/toys.md) for the channels.

**E-stim.**  If the Vessel has an E-stim box, the Toys panel has an *E-stim* section for it: two levels (A and B), a preset, an effect, and STOP.  The levels are a *share* of what the Vessel accepts, never a strength: 100 % is the most they've set for themselves, and it climbs at their own ramp limit.  The same rules apply as for a preset sent in HiveMind: E-stim is off until the Vessel turns it on, *Anyone* only means they're asked, and you have to be on their E-stim list.  When the section is greyed out it says why (the box isn't connected, they haven't set their limits, you aren't on their list...).  While you hold a level above zero the app sends it again every couple of seconds, and if you go quiet for a few seconds (the sender stops, the link drops, you leave) the box stops by itself.

**STOP.**  *STOP* in a Vessel's Toys section stops one kind of toy: Vibe's stops the vibrating toys, E-stim's stops the box.  **STOP TOYS** stops both, for every Vessel.  When the *Vessel* presses their own STOP, everything stops, a recording they're playing pauses, and you can't start anything again until they allow commands.

**Batteries.**  If the Vessel allows you their toys, the Toys panel lists each one with its channels and battery, and the E-stim section shows the box's.  A toy that doesn't report a battery isn't listed (of those the phone runs itself, only Lovense ones do).  Without permission you're told nothing.

**Only you.**  While a HiveSight view is open, nobody else's HiveMind commands play on that Vessel's toys, and HiveMind Control is paused until the view closes.

## Recording what you do

**RECORD** keeps everything you set, show and say from that moment, with the media you used.  Stop, and the Guide asks for a title and a note for whoever plays it, and saves a signed `.hivesight` recording, by default in `~/Documents/HiveSight`.  See [Recordings](recordings.md).  A recording can branch on choices too: see [Stories](stories.md).

## Variables in your words

A phrase can carry the Vessel's own details: *Hello {{name}}* shows the name they gave their identity.  The Vessel's phone fills the variables in, so the words never tell the Guide what they filled in, and a recording reads a little differently to whoever plays it.  They keep up while the phrase is on screen (a clock ticks, a toy that connects appears).  *Variables* under the phrase box lists them and puts one at the cursor; your own preview shows made-up values.

| Write | Shows |
|---|---|
| `{{name}}`, `{{guide}}` | The Vessel's name, yours |
| `{{date}}`, `{{time}}`, `{{now}}`, `{{weekday}}`, `{{greeting}}` | The Vessel's date and time (*Good {{greeting}}*: morning, afternoon, evening, night) |
| `{{date:%A %-d %B}}`, `{{time:%-I:%M %p}}` | Your own format, with the usual `date` tokens (`%A %a %B %b %d %e %H %I %l %M %S %p %Y %y %j %F %T %R` and more; `-` after the `%` drops the padding, `^` makes capitals) |
| `{{NAME}}`, `{{DATE:%A}}`, `{{toys[0]}}` in capitals | A name in capitals gives its result in capitals (ALEX, MONDAY), its fallback too; the format keeps its own letters.  Only all lower case or all capitals is a variable |
| `{{session_time}}`, `{{elapsed}}`, `{{remaining}}` | Time here, into a recording, left in it: `12:05`; `:m` or `:s` for whole minutes or seconds |
| `{{toys}}`, `{{toys[0]}}`, `{{toys[1:3]}}`, `{{toys[-1]}}` | Their connected toys by name (*Lush*, not a model number): all, the first, a slice, the last |
| `{{toy_count}}`, `{{toy_level}}` | How many, and how hard they are running (0 to 100) |
| `{{battery}}`, `{{charging}}` | Their phone's battery in percent, and "charging" |
| `{{recording_title}}`, `{{author}}` | In a recording |

Add a fallback after a bar for when there is nothing to say: `{{name|friend}}`, `{{toys[0]|your toy}}`.  With no fallback, the variable shows nothing.  Toys don't show when the Vessel has *Ignore toys* on.  A recording that uses variables can't be opened by an older app, which asks to be updated.
