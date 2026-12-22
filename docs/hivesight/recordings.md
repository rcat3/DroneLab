# Recordings

A recording is a HiveSight session that plays by itself.  The Vessel opens it on their phone, puts the phone in the headset, and it runs from the first fade-in to the end: the picture, the words, the sound, and, if they say yes, their toys.  No Guide is needed, and no network.  Back to [HiveSight](README.md).

A recording is one file ending in `.hivesight`.  It holds a timeline of what to show and when, the pictures, videos and sounds it uses, and its author's signature.  It can be a few kilobytes (words and settings only) or several gigabytes (a feature-length video).

## Playing one

See [Being guided](being-guided.md#playing-a-recording): import the file or scan its code, check who made it, tap it, and agree to what it uses.  Leaving part way keeps your place, and playing it again offers to carry on.

## Making one

There are three ways, and they combine: record a live session, edit one on a timeline, or have a script or AI build it.

### Record a live session

In a [Guide session](guiding.md), press **RECORD** in the top bar and run the session as you like.  The Guide keeps everything you do: the settings, the words, the pictures and videos you put on, the music you play, your voice as the Vessel heard it (with its effect and mute), and what you did with the toys.  A camera you put on air is kept as a video of what the Vessel saw.

Press it again to stop.  The Guide gets the recording ready, then asks for:

- a **title**, and
- a **note**, which whoever plays it reads first: what it is, what it uses, how to settle in.

It also offers to **keep only the part used** of each video you played: if you used 30 seconds of a two-hour video, the recording holds those 30 seconds and not the whole video.  Then it signs the recording with your key and saves it in `~/Documents/HiveSight`.

### Edit one

The pencil in the top bar opens **My recordings**, which lists the recordings in your folder.  For each one: open it in the editor, share it with a code, change its title and note, trim its videos, show it in the folder, export it as a video, delete it.  Its top bar has **New recording** (starts from black) and **Open recording…** (takes any `.hivesight` file).

<img src="../images/hivesight/guide_editor.png" alt="The timeline editor: the media panel at the top left, the clip's settings beside it, the preview at the top right with its transport, and the timeline below with tracks for Picture, Words, Effects, Music, Voice, Toys and Settings">

The editor works like a video editor.  The **media** panel has your files and the kinds of cue you can add; the **preview** plays what the Vessel would see in one eye; the **inspector** shows the selected clip's settings; and the **timeline** across the bottom has a track for each of *Picture*, *Words*, *Effects*, *Music*, *Voice*, *Toys* and *E-stim*.

- Drag a clip to move it and its edges to resize it.  Overlapping two pictures makes a fade or a dissolve between them; overlapping two tracks of music crossfades them.  Select several clips with Shift or Ctrl, or by drawing a box over them.
- Split at the playhead, duplicate, delete, undo and redo.
- Drag files in from the media panel, or *Add files* to bring in pictures, videos and sounds.  A video can be watched in a source monitor, and the part you mark with `[` and `]` is what goes in.
- - An **E-stim** clip plays on the Vessel's own E-stim box: *Level A* and *Level B* (a share of the most they accept), a *preset* and an *effect*.  When the clip ends, the levels let down to zero at the Vessel's own ramp, or go back to the set of the longer clip it sat inside.  The E-stim lane shows once it has a clip: use *Add a track → E-stim track* or the *E-stim* template.  It only plays if the Vessel has put you on their E-stim list.
- The *Effects* track holds the spiral, binaural beats, the light pulse, the screen's look, dimming, volume and pan and zoom.  Each one is a clip that sets a setting when it starts, glides it in, and puts it back when it ends.

The preview is an approximation: binaural beats and the typing sounds are made up for it, and the motion of words, the light pulse, toys (E-stim included), panning and voice effects aren't shown.  The light pulse is never flashed in the editor.  The real thing is drawn on the Vessel's phone, so play it there before you share it.

**Save** writes a new recording signed with your key.  The recording is yours from then on, even if someone else made the first version.

### Stories (recordings that branch)

A recording can be a graph of scenes that goes one way or another on a choice: how many toys are connected, the battery, the time, or what has happened so far.  **New story** and **Make interactive…** in the recordings manager start one, and a map shows how the scenes connect.  See [Stories](stories.md).

### 360° videos and pictures

A video or a picture can be a **360° (equirectangular) one**, such as from a 360 camera.  The Vessel shows the part of the sphere the phone is facing, so they look around by turning their head; a double tap makes where they're facing the front again.  Each 360 picture has an **action**: where in the picture the thing to look at is, set as *Action: left / right* (-180° to 180°, from the middle of the file) and *Action: up / down* on its clip.  When the picture appears it is turned so that the action is straight ahead of the viewer, wherever they were facing in the room, so every viewer starts looking at the same thing.  Two switches change that for a picture that follows another 360 one: *Keep where they were looking, sideways* leaves the viewer as far to the left or right of the action as they were in the last 360 picture (so a cut to another view of the same scene doesn't snap them round), and *Keep where they were looking, up and down* does the same for up and down.  The up and down one is on unless you turn it off, so looking up or down is never taken as the new straight ahead.  The place is remembered through flat pictures and black in between.  Set the clip's *Made for* to **360°** (a 2:1 picture is guessed to be one), or to **Stereo 360°, top / bottom** or **side by side** if it holds a picture for each eye (a square file is guessed to be a top-bottom pair).  Pictures and videos of a different kind can be mixed in the same recording.

360 files are large, and a phone decodes about 3840 × 1920 (mono) or 2880 × 2880 (a stereo pair) smoothly.  A bigger source is fine to import, but scale it down first for a long recording.  Importing a multi-gigabyte file takes a while before it shows up.

The editor's preview and an ordinary exported video show a flat view of the sphere, facing the front.  To export the sphere itself, see below.

`tools/mono2stereo` can make a 3D 360 video from a mono one (`mono2stereo.py --equirect FILE`).  The depth is estimated, so it is a mild effect and ragged at the edges of near things; it is worth trying on a short clip first.  The file it writes is marked as a 360 video, so YouTube and VR players treat it as one too.

### 180° pictures: shooting 360, keeping the front

A 360 camera sees everything, so there is nowhere to stand, no lights and no crew out of shot.  A **180° picture** is the front half of the sphere: put the crew and the lights behind the camera, shoot as usual, and keep only the half in front.  The Vessel shows it like a 360 picture, so the viewer can still look around within the half, and behind it is black.  The edge fades out over a few degrees so it is never a hard cut.

`tools/hivesight-sender/to180.py IN OUT --yaw DEG` makes one from an equirectangular (2:1) file such as an Insta360 Studio export.  `--yaw` is how many degrees to the right of the file's middle the front is (the camera's front lens is the middle of the file, so often 0, but you can choose after the shoot).  `--pitch` tilts the front up and `--roll` levels a tilted camera.  A stacked or side-by-side stereo 360 file stays stereo.  Videos keep their sound.  Photos work too.  The size is one eye's width and height (2880 for a mono picture, 1920 for a stereo one); 2880 pixels across 180° is 1.5 times the sharpness of the 3840 pixels across 360° that the phone plays, so shoot and export at the camera's highest resolution.  The file is marked as the front half of a sphere, so VR players treat it as VR180 too.

A file from a VR180 camera is already 180°.  Camera files are often bigger than the phone plays smoothly, so shrink one with `to180.py IN OUT --resize --size 1920` (one eye's width and height; it never enlarges and doesn't turn the picture).  Side by side VR180 files are *Stereo 180°, side by side*, a square one is *180°*.  Raw fisheye files straight off a camera need the maker's software to turn them into half-equirectangular first.

Set the clip's *Made for* to **180°** (or **Stereo 180°, top / bottom** or **side by side**).  A 180 file is square, so it is not guessed: the layout has to be chosen.  Action and keep-where-they-were-looking settings work as for 360.

Shooting tips: lock the camera's exposure, white balance and ISO by hand, because automatic exposure measures both lenses and a bright light behind the camera, outside the 180, would still darken or tint the front half.  Point one lens at the action so the subject is away from the stitch lines, which end up where the 180 ends.  Record sound separately or with an external microphone, because the camera hears the crew.  A tripod or a stick still shows in the bottom of the picture.  In a live 360 session a 180 picture is put in the middle of the frame and its edge is cut off without the fade.

### Have a script or an AI make it

An AI can build a recording from an idea, check it, preview it and save it, with no Guide window open.  It can make a [story](stories.md) too, and run it with different facts to check every branch.  See [AI guides](ai-guides.md).

### Export a video

A recording can be exported as an ordinary MP4 video, for sharing where there's no headset: **both eyes (3D)**, side by side, or **left eye only**.  It's in the recordings manager.  It can take a while for a long one.  Export is only in the Linux app for now: the Windows app hides the button.

Tick **A 360° video** to export the whole sphere instead of a flat view: a 2:1 MP4 (1920 × 960 up to 3840 × 1920 for each eye) marked as 360, which YouTube and VR players let you look round.  360 pictures and videos fill the frame as they are, in stereo too (top and bottom, or side by side).  What a viewer sees locked to their head in the Vessel, such as flat pictures, words, the spiral and the vignette, is placed on the sphere straight ahead, in the middle of the frame, since a file can't follow a head.  Words in a 360 file are large and fixed in place, so check how they look.

## Sharing

A recording is a file, so share it however you share files.  The app can also hand one over in person with a **QR code**:

- **From a phone**: *HiveSight → Recordings →* the recording's menu → *Share with a code*.  The phone serves that one file over the Wi-Fi to whoever scans the code, for as long as the box is open.  Nothing else on the phone can be reached.
- **From the Guide**: the recordings manager's *Share with a code*, the same way.
- **From a link**: *Make a code from a link* turns the address of a file hosted anywhere (a web server, a cloud drive's direct link) into a code, for posting where people can scan it.  The host needs to let the app read the file in parts.

The other person scans it with *HiveSight → Get a recording from a code*.  Before anything is downloaded, the app looks at the start of the file and shows them who made it, how long it is, how big, and what it uses, and they choose to download it or not.  Downloading doesn't play anything: playing always asks, as usual.

## Trust and safety

- **Every recording is signed** by its author's identity key (the same one that makes their [identity](../app/connecting.md#3-identity) in HiveMind).  If the file has been changed since, the phone refuses it.  The signature says who made it, not that they're trustworthy: a recording from someone you don't know is marked as such.
- **A recording can't do more than you've allowed.**  It can only use the light pulse if you haven't chosen *Ignore light pulses*, and only run Vibe toys if you say *Use my toys* and haven't chosen *Ignore toys*.  It can only run your E-stim box if its author is on your E-stim list, which ticking *Use my toys* never does.  All of this is shown before it plays.  If you press STOP while it plays, it pauses, and nothing runs again until you allow commands.  Pausing, skipping or resuming never restarts the E-stim box on its own.
- **You can always leave**: long-press for the menu and tap Leave, or press Back. The volume buttons are the phone's volume.
- **The author's note is theirs.**  It's their description.  The list of what a recording uses (words, video, toys, light pulse) comes from the recording's own signed record, and it's shown above their note.

For what's in the file and how it's made, see [the recording format](../development/hivesight-recordings.md).
