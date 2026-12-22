# AI guides

A Guide doesn't have to be a person at a keyboard.  A script, or an AI, can run a session, or make a whole recording from an idea and have it ready to play.  Back to [HiveSight](README.md).

> **Read this first: keep adult content away from hosted AI services.**  HiveSight experiences are often intimate or
> explicit, and so can be what you ask an AI to write, look at or generate.  The mainstream hosted AI services forbid
> sexually explicit material in their acceptable-use policies, and almost certainly count it as a violation, which can get
> your account restricted or closed.  Everything you type to such an assistant, and everything these servers hand back to it
> (the text of cues and descriptions, pictures from the previews and from looking at media, what a live session is showing),
> is sent to the service's computers.
>
> - Don't ask a hosted assistant to write, look at or generate explicit material, and don't let it see explicit pictures
>   or video.
> - For adult material use an AI that runs on your own computer, with picture, video and speech models you run yourself.
> - The DroneLab app sends nothing to anyone (other than the users involved in the session): it is the AI client you connect to that talks to its provider.
> - Policies change.  Read your provider's current one; this isn't legal advice.

There are two ways, and they suit different things:

| | |
|---|---|
| **A live guide**: the Guide's *Scripts* | Drives a session that's running, a cue at a time, with a Vessel in the headset.  A script paces a breathing exercise to the second; an AI watches what you tell it and decides what's next. |
| **An authoring guide**: the authoring server | Builds a recording with no session at all, then checks it and saves it to be played.  An AI turns "a ten minute descent, warm colors, slow words" into a file, and previews it for you before it's saved. |

Both are for people who are comfortable with a command line and an AI tool such as [Claude Code](https://claude.com/claude-code), or a script of their own.  A live guide works with the Guide in the Linux or Windows app: the scripts and the MCP server are in the `hivesight-sender` folder (in the Linux app's folder, or in the project's `tools/` folder, which is where to take them from for a Windows Guide), and run on the Guide's computer or, in *Network* mode, on another one.  The authoring server is tried on Linux only.

## Guiding live

In the Guide's top bar, **SCRIPTS** decides who may connect.  It's off every time the sender starts:

- **Off**: nothing can connect.
- **This computer**: only programs on the Guide's own computer.
- **Network**: also other computers, over an encrypted connection that a client must check the fingerprint of.

<p align="center"><img src="../images/hivesight/guide_scripts.png" width="480" alt="The Scripts box: Off, This computer or Network, who's connected, and the tokens"></p>

A program needs a **token**: *New token…* makes one with the things it may do (change settings, show words, put pictures on, play music, run toys, use the camera, flash the light pulse, look at the preview), and for how long.  Camera and light pulse are off in a new token unless you check them.  Deleting a token, or turning scripts off, sends the program away at once.  The Guide keeps a log of **what scripts did**.

Whatever a script asks for is held to limits on the Guide's side (twenty cues a second at most, the picture's look can change only six times a second so a script can't strobe it, and its light pulse can't go above 3 Hz), and to the Vessel's own permissions, so it can't do anything the Vessel hasn't allowed.  If a script drops out part way through, the session fades out and waits for you to take it back.

The folder has two examples to read and run:

- `breathing_pace.py` paces a breath: the picture brightens as you breathe in and falls as you breathe out, and the breaths a minute glide from one rate to another, with the words *Breathe in* and *Breathe out* if you like.
- `ai_director.py` hands a brief to Claude, which runs the session for the time you give it.

Or point an AI client at the **MCP server** `hivesight_mcp.py`, and ask for what you want:

    claude mcp add hivesight -e HIVESIGHT_TOKEN=hs_... -- /usr/bin/python3 /path/to/DroneLab/hivesight-sender/hivesight_mcp.py

The details, the scopes and the limits are in [the Guide API](../development/hivesight-api.md) and its [examples](../development/hivesight-examples.md).

## Making a recording from an idea

The **authoring server** lets an AI build a recording from nothing, on the computer, with no Vessel or session.  It can write the timeline of cues, make pictures and tones, speak phrases aloud in a synthetic voice, add videos and music from your folders, check it all against the same rules as the Guide's editor and the Vessel's limits, preview it, and save it, signed with your key.  Ask for what you'd like, and look at the result in the [timeline editor](recordings.md#edit-one).

    claude mcp add hivesight-author -- /usr/bin/python3 /path/to/DroneLab/hivesight-sender/hivesight_author_mcp.py

It can make a [story](stories.md), a recording that branches: `new_story`, `add_scene`, `set_exit` and the jump and choice cues build the graph, `story_map` shows it, `simulate` runs it with the facts you choose (to take every branch), and the checks are the editor's, including the light pulse and toy limits across jumps.  It can also open a recording or story you made in the editor (`list_recordings`, `open_story`, `open_recording`) to change it; it saves the result as a new file and leaves yours as it was.  Its `reference` tool explains the story format to the AI.

It never connects to a session, so it can't send anything to a Vessel.  See [Making recordings offline](../development/hivesight-authoring.md) for how it works and what it can make.

## What's safe

An AI isn't a person watching the Vessel.  So:

- **Give it only what it needs.**  Leave the camera, light pulse and toys out of a token unless the session needs them.
- **The Vessel's own rules still hold.**  No script or recording can turn on a light pulse or run toys the Vessel has switched off.
- **Check a recording before you give it to anyone.**  Play it yourself.  The preview in the editor never flashes the light pulse, so look at what it says it uses.
- **A recording says who made it.**  An AI's recording is saved under your key, so it's yours, and the person who plays it sees your name on it.
