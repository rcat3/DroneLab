#!/usr/bin/python3
"""An MCP server for making HiveSight recordings from nothing, offline.

Where `hivesight_mcp.py` drives a live session, this one builds a recording
(.hivesight) a Vessel plays by itself: a start state, cues at times, and the
pictures, videos and sounds they use. No Guide, session or Vessel is needed. The
file is signed with the Guide's own key, like one made in the Guide's editor. It can also make a story (a recording
that branches: scenes, choices, loops; new_story and the tools around it), and run it with different facts.

NOTE: recordings are often adult. Hosted AI services forbid sexually explicit material and see everything this server hands
back to them (cue text, previews, pictures of media). Use a locally run AI for adult content: docs/hivesight/ai-guides.md.

    claude mcp add hivesight-author -- /usr/bin/python3 /path/to/hivesight_author_mcp.py

The environment (all optional):

    HIVESIGHT_MEDIA         folders the media may come from, `:` apart (default ~/Documents/HiveSight/media);
                            the sender's built-in videos are always there as builtin/...
    HIVESIGHT_OUT           where recordings are saved (default ~/Documents/HiveSight)
    HIVESIGHT_AUTHOR_DIR    where drafts are kept between runs
    HIVESIGHT_IDENTITY      the Guide's identity seed (default: the Linux app's)
    HIVESIGHT_AUTHOR_NAME   the name it signs with (default: the Guide's username)
    HIVESIGHT_TTS           a Piper server over Wyoming, host:port (no speech tools if unset)
    HIVESIGHT_TTS_VOICE     its default voice (default: the server's own)
    HIVESIGHT_GENERATORS    a JSON file of commands that make media (an image maker, a music maker...)
    HIVESIGHT_TOYS          1 (default) or 0: toys cues allowed
    HIVESIGHT_LIGHT_PULSE   0 (default) or 1: photic.* allowed (then held to 3 Hz)

Start with the `reference` tool. `preview` draws what the recording looks like (needs numpy and PIL;
ffmpeg for frames of a video). A refused call comes back as a tool error with
the reason, so the AI can fix it.
"""
from __future__ import annotations

import base64
import json
import re
import sys
from typing import Any, Callable

import assets
import authoring
import effects
import hivesight_mcp as base
import jobs
import speech
import story as storymod
from authoring import Draft, Options
from authoring_story import StoryDraft, open_file, recordings_folder_listing
from recording import RecordingError

DRAFT = {"type": "string", "description": "the draft's name (default: the one used last)"}
ONEND = {"type": "string", "enum": ["stop", "loop"], "description": "what it does at its end: stop (fade out and wait: the default) or loop (begin again at once, with no gap and no fade: make the end flow into the start)"}
T = {"type": "number", "minimum": 0, "description": "seconds from the start of the recording"}
SCENE = {"type": "string", "description": "the scene, for a story (can be left out only when it has one)"}
VARS = {"type": "object", "description": "the story's variables and what each starts as: {rounds: 0, mood: \"calm\"} (numbers, true/false, short text)"}
ACTION = {"type": "object", "description": "an action: {do: goto|gosub|loop|return|end|stop|continue, scene?, at? (seconds or a marker's name), "
          "cut? (true: stop everything and set the scene up fresh), transition? ({effect: cut|fade|dissolve|scene, s: 0..60, sound_s?: 0..60, toys_s?: 0..60}, how the "
          "picture arrives and how long sound and toys take to change over: goto, gosub and loop only), count? (loop), name? (end), then? (an action: after a loop's last "
          "time, or where a gosub's scene returns to)}"}


def obj(props: dict, required: list[str] | None = None) -> dict:
    s: dict[str, Any] = {"type": "object", "properties": props, "additionalProperties": False}
    if required:
        s["required"] = required
    return s


TOOLS: dict[str, tuple[str, dict]] = {
    "reference": ("READ THIS FIRST: how a recording is built, every cue type with its fields, every setting with its "
                  "range, what this server allows, and a short worked example.", obj({})),
    "new_draft": ("Start a recording (or replace a draft of the same name with an empty one).",
                  obj({"name": {"type": "string", "description": "a short name for the draft"},
                       "title": {"type": "string", "description": "the recording's title, shown to the person"},
                       "description": {"type": "string", "description": "a note the person reads before it plays (up to 2000 characters)"},
                       "on_end": ONEND},
                      ["name"])),
    "list_drafts": ("The drafts kept, with their size.", obj({})),
    "set_info": ("Change the draft's title, the note the person reads before it plays, or what it does at its end.",
                 obj({"draft": DRAFT, "title": {"type": "string"}, "description": {"type": "string"}, "on_end": ONEND})),
    "set_start": ("Set how the recording starts, before the first cue: {section.key: value}. A recording starts from "
                  "the defaults in `reference`, with the picture black.",
                  obj({"draft": DRAFT, "values": {"type": "object", "description": "{\"fx.fade\": 0, \"beats.on\": true}"}},
                      ["values"])),
    "list_library": ("The pictures, videos and sounds that may go in a recording, by name (the media folder and the "
                     "built-in logo videos).", obj({})),
    "add_media": ("Bring a file from the library into the draft. Its name in the recording is media/<name>; cues then use "
                  "that name. Only files that a cue uses end up in the saved file.",
                  obj({"draft": DRAFT, "file": {"type": "string", "description": "a name from list_library"},
                       "name": {"type": "string", "description": "its name in the recording (default: the file's own)"}},
                      ["file"])),
    "add_events": ("Add cues (any order; they are kept in time order). All are checked first: if one is wrong none go "
                   "in, and the reason names it. Cue shapes are in `reference`.",
                   obj({"draft": DRAFT, "events": {"type": "array", "items": {"type": "object", "properties": {
                       "t": T, "type": {"type": "string", "enum": list(authoring.EVENT_TYPES)}},
                       "required": ["t", "type"], "additionalProperties": True}}}, ["events"])),
    "list_events": ("The cues, with their index, optionally only those from from_t up to (not including) to_t.",
                    obj({"draft": DRAFT, "from_t": T, "to_t": T})),
    "remove_events": ("Remove cues by index (as list_events shows), or every cue from from_t up to to_t.",
                      obj({"draft": DRAFT, "indexes": {"type": "array", "items": {"type": "integer"}},
                           "from_t": T, "to_t": T})),
    "add_effect": ("Add an effect that lasts a while: a Spiral, a Dim or black out (the whole view fading, as a fade in from "
                   "black or out to black), Binaural beats, Background noise, Light pulse, Screen look, Volume and pan, or a Zoom and pan. It is "
                   "written the way the Guide's editor writes effects, so the editor shows it on its Effects track with the "
                   "settings, not as loose setting cues: use this and not set/ramp for these. `reference` says how to use each.",
                   obj({"draft": DRAFT, "effect": {"type": "string", "enum": list(effects.EFFECTS)}, "t": T,
                        "length": {"type": "number", "minimum": 0.05, "description": "seconds it lasts"},
                        "params": {"type": "object", "description": "its settings, {path: value}; the ones left out start at the effect's usual"},
                        "fade_in": {"type": "number", "minimum": 0, "description": "seconds its settings take to glide in"},
                        "fade_out": {"type": "number", "minimum": 0, "description": "seconds they take to glide back out at its end"}},
                       ["effect", "t", "length"])),
    "list_effects": ("The effects added, with their index.", obj({"draft": DRAFT})),
    "remove_effects": ("Remove effects by index (as list_effects shows).",
                       obj({"draft": DRAFT, "indexes": {"type": "array", "items": {"type": "integer"}}}, ["indexes"])),
    "state_at": ("What the recording shows and does at a moment: settings changed from their defaults (a glide part "
                 "way), the words on each layer, the picture, the music, the toys. Use it to check the result.",
                 obj({"draft": DRAFT, "t": T}, ["t"])),
    "preview": ("A picture of the recording at one or more moments (up to 12, as a sheet with the times on it): one "
                "eye, with the picture and its effects, the spiral, and the words as the Vessel lays them out. "
                "Give `times`, or from_t, to_t and count. It is for checking what is where and when, not the exact "
                "look: the light pulse is never drawn, nor the lens, a word's depth or its 3D motion. The notes say "
                "what it left out and which words run past the edge.",
                obj({"draft": DRAFT, "times": {"type": "array", "items": T, "maxItems": 12},
                     "from_t": T, "to_t": T, "count": {"type": "integer", "minimum": 2, "maximum": 12}})),
    "list_voices": ("The speech server's voices (name, language, and speakers for voices that have several), and the "
                    "default. Needs HIVESIGHT_TTS.", obj({"language": {"type": "string", "description": "e.g. en or en_GB"}})),
    "make_speech": ("Speak text into a sound file with the speech server, into the library, and add it to the draft. "
                    "The text is spoken a sentence at a time with a gap between (`[pause 2s]` in the text adds a longer "
                    "one). Returns the file's length and when each sentence starts and ends, so words cues can be timed to the voice. "
                    "Use it as a `voice` track: {type: audio, track: voice, file}. The same request again returns the file already made.",
                    obj({"draft": DRAFT, "text": {"type": "string", "description": "what to say (up to 6000 characters)"},
                         "voice": {"type": "string", "description": "a voice name from list_voices, or part of one (\"ryan\"); default if left out"},
                         "speaker": {"type": "string", "description": "for voices with several speakers"},
                         "speed": {"type": "number", "minimum": 0.5, "maximum": 2, "description": "1 normal, 0.85 slow"},
                         "gap_s": {"type": "number", "minimum": 0, "maximum": 10, "description": "seconds between sentences (default 0.4)"},
                         "name": {"type": "string", "description": "file name without extension (default: made from the request)"},
                         "add_to_draft": {"type": "boolean", "description": "default true"}}, ["text"])),
    "make_asset": ("Make a simple picture, video or sound with no outside tools, into the library, and add it to the draft. "
                   "kind is still:<solid|gradient|radial|noise|pattern|text_card>, video:<colorcycle|breathing> (loops that "
                   "join up) or sound:<drone|noise|silence>; `reference` lists each one's params. A still or video may take "
                   "layout: sbs to repeat the picture for both eyes. The same request again returns the file already made.",
                   obj({"draft": DRAFT, "kind": {"type": "string"}, "params": {"type": "object"},
                        "name": {"type": "string"}, "add_to_draft": {"type": "boolean"}}, ["kind"])),
    "list_generators": ("The generators set up for this server (commands that make pictures, music... with their params).", obj({})),
    "run_generator": ("Run one of the generators (see list_generators) with its params. The file goes in the library and is "
                      "added to the draft. A generator marked slow, or any with `background: true`, starts as a background "
                      "job and answers at once with a job id: carry on with other work and check it with job_status; "
                      "when it has finished its file is added to the draft.",
                      obj({"draft": DRAFT, "generator": {"type": "string"}, "params": {"type": "object"},
                           "name": {"type": "string"}, "add_to_draft": {"type": "boolean"},
                           "background": {"type": "boolean", "description": "default: true for a slow generator, else false"}},
                          ["generator"])),
    "job_status": ("Background jobs: one by id, or all of them (running first). Says whether each is running (with the "
                   "tail of what it has printed, and how long it has been going), done (with its file) or failed (with why). "
                   "Checking is also what puts a finished job's file in the draft.",
                   obj({"job": {"type": "string"}})),
    "cancel_job": ("Stop a running background job.", obj({"job": {"type": "string"}}, ["job"])),
    "describe_media": ("What a library file is: size, length, dimensions, a guess at its stereo layout, loudness of a sound, and "
                       "how it was made if it was generated here (with a speech file's sentence timings).",
                       obj({"file": {"type": "string", "description": "a name from list_library"}}, ["file"])),
    "look_at_media": ("See a library file: a picture as it is (all of it, so a side-by-side layout shows), a video as a sheet of "
                      "frames across it, a sound as its waveform.",
                      obj({"file": {"type": "string"}, "frames": {"type": "integer", "minimum": 1, "maximum": 9}}, ["file"])),
    "validate": ("Check the whole draft: errors that stop it being saved, and warnings. Also its length and what it uses.",
                 obj({"draft": DRAFT})),
    "list_recordings": ("The saved recordings and stories in the folder `save` writes to (and the Guide's editor saves to): "
                        "file name, title, whether it is a story, length, and whether you made it. Open one with open_story "
                        "or open_recording to change it.", obj({})),
    "open_recording": ("Open a saved recording (one scene) as a draft to change: its cues, effects (as effect clips again) and "
                       "pictures' moves come back as the editor reads them, and its media is copied out of the file. `save` then "
                       "writes a NEW file (never over the old one), signed with the Guide's key. Works on files made in the "
                       "Guide's editor or by this server.",
                       obj({"file": {"type": "string", "description": "a file name from list_recordings, e.g. Calm.hivesight"},
                            "name": {"type": "string", "description": "the draft's name (default: the file's)"},
                            "replace": {"type": "boolean", "description": "throw away a draft that has this name (default false)"}}, ["file"])),
    "open_story": ("Open a saved story as a draft to change, like open_recording: its scenes, exits, variables, cues and the map's "
                   "layout all come back, and `scene` tools work on its scenes. A story made in the Guide's story editor opens "
                   "here. `save` writes a NEW file.",
                   obj({"file": {"type": "string", "description": "a file name from list_recordings"},
                        "name": {"type": "string"}, "replace": {"type": "boolean"}}, ["file"])),
    # ---- stories: recordings that branch (a graph of scenes)
    "new_story": ("Start an interactive recording (a story): a graph of scenes, each an ordinary timeline, that branches on "
                  "choices. It starts with one scene (`entry`). Then add_scene, fill each scene with the usual tools (give "
                  "`scene` to add_events, set_start, add_effect, state_at, preview...), say how each is left with set_exit "
                  "and with jump/choice cues, check with validate and simulate, and save. `reference` has a Stories section.",
                  obj({"name": {"type": "string", "description": "a short name for the draft (a recording draft and a story can't share one)"},
                       "title": {"type": "string"}, "description": {"type": "string"},
                       "entry": {"type": "string", "description": "the first scene's name (default main)"},
                       "vars": VARS}, ["name"])),
    "add_scene": ("Add a scene to the story (empty, or a copy of another with copy_from, its exit too).",
                  obj({"draft": DRAFT, "scene": {"type": "string", "description": "the new scene's name: letters, digits, - and _"},
                       "copy_from": {"type": "string"}}, ["scene"])),
    "remove_scene": ("Take a scene out. Whatever still leads to it is then an error until pointed elsewhere (validate shows it); "
                     "the answer lists those scenes. The entry scene can't be removed.",
                     obj({"draft": DRAFT, "scene": {"type": "string"}}, ["scene"])),
    "rename_scene": ("Rename a scene, and every goto/gosub/loop/then and `visits.<scene>` condition that named it.",
                     obj({"draft": DRAFT, "scene": {"type": "string"}, "to": {"type": "string"}}, ["scene", "to"])),
    "set_story": ("Change the story's title, note, entry scene, variables (replaces them all) or where the story map editor "
                  "draws each scene (layout; leave it out and the editor places them itself).",
                  obj({"draft": DRAFT, "title": {"type": "string"}, "description": {"type": "string"},
                       "entry": {"type": "string"}, "vars": VARS,
                       "layout": {"type": "object", "description": "{scene: [x, y]}"}})),
    "set_exit": ("How a scene is left when it plays to its end (its `next`): an action, or null to make it wait there. "
                 "Actions and their fields are in `reference`. `continue` is only for cues. Cues that leave a scene "
                 "part way through are jump and choice cues, added with add_events.",
                 obj({"draft": DRAFT, "scene": {"type": "string"}, "do": ACTION}, ["scene"])),
    "story_map": ("The story as a graph: each scene's length, markers (places to jump to), exit, the cues that leave it, "
                  "what it leads to and where it is entered from, what it sets; the Ends, whether it loops for ever, and "
                  "the scenes nothing leads to.", obj({"draft": DRAFT})),
    "simulate": ("Play the story on a clock the way the player does, with the phone facts, variable values and visit counts "
                 "you give, and report each scene change, what each cue did, the End it reached (or that it stopped or "
                 "never ended), the scenes not visited, and the variables and visits at the end. Run it with different "
                 "facts (toy_count 0 and 2, battery low) to check every branch: this is the dry run. Refuses a story "
                 "with errors.",
                 obj({"draft": DRAFT,
                      "facts": {"type": "object", "description": "what the phone reports: " + ", ".join(storymod.FACT_NAMES) + "; e.g. {\"toy_count\": 2, \"battery\": 15}"},
                      "vars": {"type": "object", "description": "variables' starting values, to test a path directly"},
                      "visits": {"type": "object", "description": "{scene: times it counts as entered before the story starts}"},
                      "seconds": {"type": "number", "minimum": 1, "description": "how much story time to run (default 3600)"},
                      "notes": {"type": "boolean", "description": "list what each cue did (default true)"},
                      "viewer": {"type": "object", "description": "what the viewer does at each choice put to them (with `ask`): "
                                 "{\"scene@seconds\": \"label or icon of the option they look at\" | \"nothing\", \"*\": the same for every other}; "
                                 "unnamed ones pick the first option on offer. \"nothing\" lets the window run out so the default is taken"}})),
    "save": ("Check, sign (with the Guide's key) and write the recording, then read it back to make sure it opens. It "
             "never overwrites a file. Adds an `end` cue if there isn't one.",
             obj({"draft": DRAFT, "filename": {"type": "string", "description": "file name without .hivesight (default: the title)"}})),
}


def reference(o: Options) -> str:
    sets = {}
    for p, s in authoring.SETTINGS.items():
        sec = p.split(".")[0]
        if s["kind"] in ("number", "integer"):
            d = f"{p.split('.')[1]} {s['min']:g}..{s['max']:g} (default {s['default']:g})"
        elif s["kind"] == "bool":
            d = f"{p.split('.')[1]} true/false (default {str(s['default']).lower()})"
        elif s["kind"] == "choice":
            d = f"{p.split('.')[1]} {'|'.join(s['choices'])} (default {s['default']})"
        else:
            d = f"{p.split('.')[1]} \"#rrggbb\" (default #202020)"
        if s.get("doc"):
            d += f" - {s['doc']}"
        sets.setdefault(sec, []).append(d)
    lines = [
        "# Making a HiveSight recording",
        "",
        "A recording is a start state plus cues at times (seconds), and media files. A Vessel (a phone in a headset) plays it "
        "alone: no Guide. Work like this: new_draft, set_start, list_library + add_media for any pictures/videos/sound, "
        "add_events, then validate, look with `preview` (a picture of several moments at once) and `state_at` (the same in words), fix what is wrong, and save.",
        "",
        "Everything starts black and silent from the defaults below. Nothing moves unless a cue moves it, so say where "
        "things go: a picture cue to show something, `fx.fade` (0 black .. 1 full) to bring the picture in and out, "
        "`spiral.amount` for the spiral, and so on. The `end` cue fades to black and shows 'End of Recording'.",
        "",
        "## Cues (every cue has `t` and `type`)",
        "- set {path, value}: a setting changes at once.",
        "- ramp {path, to, s}: a number setting glides from where it is to `to` over `s` seconds "
        f"({authoring.RAMP_MIN_S}..{authoring.RAMP_MAX_S}). One ramp is smoother, and lighter, than many sets.",
        f"- words {{layer 0..{authoring.WORD_LAYERS - 1}, text, ...}}: show text (up to 600 chars) in the headset. Optional: "
        f"font {'|'.join(authoring.WORD_FONTS)}; color \"#rrggbb\"; mode {'|'.join(authoring.WORD_MODES)} (how it moves); "
        "bold italic underline outline crt cursor typing (true/false; `typing` types it out, type_speed 2..120 letters/s); "
        + "; ".join(f"{k} {lo:g}..{hi:g}" for k, (lo, hi) in authoring.WORD_NUM.items() if k != "type_speed")
        + f"; distort {'|'.join(authoring.WORD_DISTORT)}. A new words cue on a layer replaces what it showed (fading over `fade`, "
        "default 1 s); `update: true` changes a phrase already showing without fading it out and in.",
        "- words_append {layer, text, pause, newline}: type more onto a layer's phrase after `pause` seconds (default 2).",
        "- words_clear {layers?, fade?}: clear some layers (default all) over `fade` seconds.",
        "- picture {source, transition}: what is on the picture. source is {kind: black} | {kind: color, rgb: \"#rrggbb\"} | "
        "{kind: image, file, layout} | {kind: file, file, layout, from_s, loop} (a video). `file` is a name from add_media. "
        f"layout is how the file is laid out for the two eyes: {'|'.join(authoring.LAYOUTS)} (mono: the same in both; sbs/hsbs: "
        "left|right; tb/htb: top/bottom; eq: a 360 equirectangular video or photo, which the Vessel looks round with head tracking, starting with its action straight ahead (heading_yaw: degrees right of the file's middle where the action is, -180..180; heading_pitch: degrees up, -90..90; both 0 by default; carry_yaw: true keeps how far left or right of the last 360 picture's action the viewer was looking, instead of facing the action again (false by default); carry_pitch: true by default, keeps the up/down place so looking up is never taken as straight ahead; these four go in the source and only on a 360 picture); eqtb/eqsbs: a stereo 360 video, left eye on top/left; eq180/eq180tb/eq180sbs: the same for 180° (the front half of the sphere, a square frame per eye, black behind; made from a 360 file with tools/hivesight-sender/to180.py; heading and carry settings work as for 360); the exported MP4 and the preview look straight ahead). transition is {effect: cut|fade|dissolve, s}: fade goes out through black and in "
        "again in `s` seconds in all; dissolve crosses over with no dip. A new picture cue replaces the last. A still can "
        "move for as long as it shows: add `motion: {from: {zoom, x, y}, to: {zoom, x, y}}` to its picture cue (zoom 0.2..4, x and "
        "y -1..1, each left out is at rest: 1, 0, 0; x moves the picture left (-) or right (+), y up (-) or down (+), and they only have room when it is zoomed in), e.g. a slow push in is {to: {zoom: 1.2}}, a pan is {from: {zoom: 1.2, x: -0.6}, "
        "to: {zoom: 1.2, x: 0.6}}. Use this and not image.* settings: the editor shows it on the picture's clip.",
        "- video {paused | seek}: hold (true) or let go (false) the video on the picture, or jump it to `seek` seconds.",
        "- audio {track: music|voice, file, from_s, gain 0..1.5, fade_s}: play a sound file. Music is one at a time (a new "
        "one fades in over fade_s as the last fades out). `voice` is a spoken track (it follows mix.voice_vol and the pan). "
        "audio_stop {track: music, fade_s} fades the music out; audio_ctl {track: music, paused | seek}.",
        "A video's own sound plays with it, at mix.media_vol.",
        "- toys: vibration for the person's toys, V1..V6 at levels 0..20, e.g. {t, type: toys, levels: [8, 8]} or "
        "{levels: {\"V2\": 12}, pattern: \"Wave\", speed: 100}, and {stop: true} to stop the vibrating toys (the E-stim box has its own estim_stop). Patterns: "
        + ", ".join(authoring.BUILTIN_PATTERNS) + " (speed 25..300 %; a level is how high the pattern goes). A set names the "
        "channels it drives; channels it doesn't name keep what they had. Always end with a stop. The person must agree before "
        "the toys play, and their own limits apply.",
        "- toys, E-stim: {t, type: toys, estim: {a: 0..100, b: 0..100, preset: \"waves\" (a name or MK-312 mode number; leave out to keep "
        "the one playing), effect: 0..255}} and {estim_stop: true}. Levels are a share of what the wearer accepts: their own maximum, ramp "
        "limit and STOP still apply, and it only plays for a Vessel who ticked \"Use my toys\" AND has the author on their E-stim list "
        "with the box connected and calibrated; otherwise it silently does nothing. Always end with an estim_stop. A Vibe stop leaves the box alone and the wearer's own STOP stops everything and pauses the recording.",
        "- end {t}: the recording is over.",
        "",
        "## Media (pictures, videos, sound)",
        "Files come from the library (`list_library`); `describe_media` says what one is and `look_at_media` shows it. "
        "Make new ones, all into the library and (unless add_to_draft is false) added to the draft, then used by name:",
        "- Two kinds of name. A LIBRARY name is what list_library shows, e.g. `generated/calm.ogg`; only add_media takes it. "
        "A DRAFT name is what add_media (or a make_* tool with add_to_draft) returns as `media`, e.g. `media/calm.ogg`; "
        "cues use that (with or without `media/`). Anything made with add_to_draft is already in the draft: do not add_media it again. "
        "A `name` given to add_media needs the file's extension.",
        "- Made files never overwrite: if a name is taken (an `is already there` error), use another name or reuse that file.",
        "- make_asset: simple ones with no outside tools. " + "; ".join(f"{k}: {v}" for k, v in assets.ASSET_DOC.items())
        + ". Add `layout: sbs` to a still or video to repeat it for both eyes. Stills are 1920x1080 by default (width, height up to 3840x2160), "
        "videos 1280x720 (up to 1920x1080), 24 fps.",
        ("- make_speech: " + (f"a Piper voice, default {o.tts_voice or 'the one the server picks'}" if o.tts else "NOT set up here")
         + ". Text is spoken a sentence at a time with `gap_s` between (default 0.4 s); `[pause 2s]` in the text adds a longer one. "
           "It returns the file's length and each sentence's start and end, so time words cues to them (a words cue at the "
           "sentence's start_s, cleared at its end_s) and start the voice with {type: audio, track: voice, file}. `voice` takes a "
           "name from list_voices or part of one; `speed` 0.85 is slow. The voice follows mix.voice_vol (default 0.9)."),
        ("- generators: " + (", ".join(assets.load_generators(o.generators)) if o.generators else "none set up")
         + (" (list_generators, run_generator). One marked slow, or run with background: true, is a background job: the call "
            "answers with a job id at once; keep working, check job_status now and then (it shows what the command has "
            "printed), and when the job is done its file is in the draft. cancel_job stops one. A job goes on if this "
            "server is restarted." if o.generators else "")),
        "",
        "## Changing a saved file",
        "`list_recordings` shows the recordings and stories in the folder `save` writes to (the Guide's editor saves there too); "
        "`open_recording` and `open_story` read one into a draft (media copied out, effects as clips again) so you can add, "
        "remove or change cues and save it as a NEW file. The original is never touched. Someone else's file would be saved signed as you.",
        "",
        "## Stories (a recording that branches)",
        "A story is a graph of scenes, like a choose-your-own-adventure book. Each scene is an ordinary timeline (everything above "
        "works in it: give `scene` to add_events, set_start, add_effect, state_at, preview); the story says which scene starts and how "
        "each one is left. `new_story`, then `add_scene`, fill the scenes, `set_exit` for how each ends, jump and choice cues for "
        "leaving part way, `validate`, `simulate` (different facts, to take every branch), `save`. `story_map` shows the graph.",
        "- A scene is left in two ways: when it plays to its end (`set_exit`), or when a cue is reached. An ACTION is "
        "{do, ...}: goto {scene, at?, cut?, transition?} go to another scene (`at` is seconds or a marker's name); "
        "gosub {scene, at?, cut?, transition?, then?} play a scene and come back to where the call was made (or to `then`, "
        "which a call made at a scene's end needs); return leaves a called scene; loop {scene?, count?, transition?, then?} go "
        "round again (this scene by default) until this exit has been reached `count` times, then `then`; with no count, for "
        "ever, and the story has no end (the Vessel leaves when they want to); end {name?} The End (a story can have several, named); "
        "stop waits where it is (a scene with no exit does that); continue {} keeps the scene playing as it is, and is only "
        "for a choice or a jump cue (say `toy_count == 0` should do nothing).",
        "- Jumps CARRY ON by default: sound, toys, settings and glides go on from where they were and the new scene's cues change "
        "what they say, so one scene flows into the next. `cut: true` stops them and sets the target up as if it had played from "
        "the start (use it when the target should look as authored whatever came before). A jump to a place (`at` after 0) brings "
        "up the target's earlier state cues first (its words, picture, sound, toys, settings at that point) without stopping what "
        "they say nothing about; a scene's `start` is applied only on a cut or for the entry scene.",
        "- `transition {effect: cut|fade|dissolve, s: 0..60}` on a goto, gosub or loop says how the target's first PICTURE comes "
        "in: it replaces the transition of the picture cue the scene shows at the arrival point (the last picture cue at or "
        "before `at`); none means that cue's own. A fade goes out through black and in; a dissolve mixes with nothing black. "
        "`effect: scene` leaves the picture to the scene's own cue. `sound_s` / `toys_s` (default 0 = the scene's own cues decide) "
        "give sound and toys time to change over: the music crosses over to the arriving scene's (on a cut with none, the old "
        "sound fades out), and toys glide to the toys cue at the arrival point (on a cut with none, down to nothing); settings are "
        "`cut`'s business. Other actions have no transition. Videos "
        "get ready 2.5 s before the exit so a cut shows no black gap.",
        "- Story cues, at a time like any cue: marker {name} (a place to jump to, nothing happens); set_var {name, value | add} "
        "(a variable set, or a number added to it); jump {do: action} (take the action when the cue is reached); choice {options: "
        "[{when: \"condition\", do: action, set?: {name, value | add}}, ...], default: action, ask?} (an option's `set` sets a "
        "variable, as a set_var cue would, when that option is taken; the first option whose condition holds is taken, "
        "else the default, which is required: silence must not stall it. With `ask: {window?: 8, dwell?: 2, layout?: row|stack|grid, yaw?, pitch?, size?, question?}` the "
        "choice is put to the viewer instead: every option whose condition holds is shown (give each a `label` up to 32 letters "
        "and/or an `icon` from " + ", ".join(storymod.STORY_ICONS) + "; at most 4 options; `yaw`/`pitch` degrees move one) and the "
        "layout is side by side, one above another or a two-across grid; `yaw`/`pitch` (degrees, up to 90/45, negative is left/down) move the "
        "whole group and `size` (0.5 to 1.5) scales it, e.g. a grid with pitch -30 sits below a character in front of the viewer; the "
        "viewer picks by looking at it for `dwell` seconds (`question`, up to 200 letters, is shown above the options and stays with them; {{variables}} are filled in as in words: leave it out when a character in the picture asks); if nothing is picked in `window` seconds, or the scene ends, the default "
        "is taken. The scene plays on meanwhile; with no head sensor the default is taken at once). "
        "Cues that only run the story (set_var, jump, choice) never run again when a jump brings a scene's earlier state up.",
        "- Conditions: `toy_count >= 2 and battery > 20`, `visits.intro == 0`, `not charging`, `name contains \"a\"`; and, or, not "
        "(&&, ||, !), == != < <= > >= contains, parentheses, numbers, \"text\", true false null. Facts: " + ", ".join(storymod.FACT_NAMES)
        + " (weekday 1 is Monday; battery and toy_level are missing when unknown; vibe_count / estim_count / has_vibe / has_estim say what the Guide could drive on the wearer's phone now: connected and allowed, estim_count is 0 or 1, and a recording played without \"Use my toys\" has none); the story's own variables; `visits.<scene>` "
        "(how many times it was entered). A missing value fails every comparison except != and == null; text ignores case.",
        "- Variables are declared with their starting values (new_story / set_story `vars`); a name may not be a fact or start with "
        "`visits`. A loop's `count` is how many times the exit is reached before `then`. A call may nest up to 16 deep.",
        "- A scene's `end` cue only sets how long it is (save writes one at its length); the story's exits say where it goes. "
        "A scene may leave its picture to carry on from the last scene (no picture cue); the first scene should set one up.",
        "- 360 scenes: set the picture's heading_yaw/heading_pitch per scene so each starts facing its action, and carry_yaw: true on "
        "cuts between views of the same place, so the viewer keeps where they were looking.",
        "- LIMITS HOLD whatever a branch does. Each scene is checked as a recording is (settings a recording may set, toys, media, "
        "the look's rate of change); the light pulse is held to 3 Hz in every scene AND across jumps (if any scene turns it on, no "
        "scene may set photic.hz or beats.beat_hz above the limit, because a carry-on jump keeps it running); the phone applies "
        "the settings limits, the light-pulse consent and the toy permissions to every scene regardless. A scene that can end the "
        "story with toys running is warned: add a stop cue.",
        "",
        "## Effects (add_effect)",
        "For a Spiral, a fade in from black or out to black, binaural beats, the screen's look, the levels or a zoom, use "
        "`add_effect` (not set/ramp cues): it lasts `length` seconds from `t`, its settings are set as it starts (gliding in "
        "over `fade_in` if they fade) and put back as it ends (gliding out over `fade_out`), and the Guide's editor shows it as "
        "an effect clip. Effects: "
        + "; ".join(f"{k} ({v['label']}: " + ", ".join(p[0] for p in v['params'] if not p[5]) + ")" for k, v in effects.EFFECTS.items())
        + ". `dim` is the whole view fading (picture, spiral and words together; fx.fade, 1 is full) and the sound with it (mix.master): a fade IN from black is "
        "{effect: dim, t: 0, length: 3, params: {\"fx.fade\": 0}, fade_out: 3} (it starts black and glides back to full over its "
        "fade_out); a fade OUT to black is {effect: dim, t: 57, length: 6, params: {\"fx.fade\": 0}, fade_in: 3} (glides to black "
        "over fade_in, then stays black until it ends). Start a fade-in recording with fx.fade 0 (set_start) or the first frame "
        "shows. A new effect's own settings can be left out; give only what you change. Binaural beats are `add_effect beats` (length, fade_in, "
        "fade_out; params beats.beat_hz, beats.carrier_hz, mix.beats_vol), not beats.* in set_start: set that way the editor can't show "
        "them or fade them. Engine hum or other noise without beats is `add_effect noise` (mix.noise_vol, beats.bg_color, "
        "beats.bg_tone). a `dim` fades the sound too (it also sets mix.master, as `Sound left`); give params mix.master 1 for the picture alone.",
        "",
        "## Settings (set, ramp, set_start)",
    ]
    for sec, items in sets.items():
        lines.append(f"- {sec}: " + "; ".join(items))
    lines += [
        "",
        "## What this server allows",
        f"- toys: {'allowed' if o.toys else 'OFF (toys cues are refused)'}",
        ("- light pulse (photic.*): allowed, held to 3 Hz (when photic.sync is on it follows beats.beat_hz)"
         if o.light_pulse else "- light pulse (photic.*): OFF on this server; those settings are refused"),
        f"- the look (fx, spiral, color, image, photic) may change at most {authoring.VISUAL_PER_S} times a second; use ramps for smooth moves",
        "- media only from the library (list_library), never a path of your own",
        "",
        "## Craft notes",
        "- A person watches this in a headset, alone: give things time. Fade the picture in at the start (`fx.fade` 0 -> 1) and "
        "out before the `end`; hold words long enough to read slowly (about 0.3 s a word plus a few seconds).",
        "- Put a note in `description` saying what it is and what it uses; the person reads it first.",
        "- `on_end` (new_draft / set_info): `stop` (the default) fades out at the end and waits; `loop` begins again at once, with "
        "no fade and no gap, so make the end flow into the start (end on the picture and look it starts with, and don't fade "
        "out). Settings are put back to the start state each time round. A person can also set their own phone to loop a "
        "recording that stops, after a gap of their choosing.",
        "- Look before saving: preview a sheet of moments across the piece, and the moment just before the end. The preview is "
        "one eye drawn the way the Vessel does it, so words that run past its edge, a picture too small or too big, or a spiral "
        "that swamps the words show up there.",
        "",
        "## Example",
        json.dumps([
            {"t": 0, "type": "set", "path": "fx.fade", "value": 0},
            {"t": 0, "type": "picture", "source": {"kind": "color", "rgb": "#103040"}},
            {"t": 1, "type": "ramp", "path": "fx.fade", "to": 1, "s": 4},
            {"t": 2, "type": "ramp", "path": "spiral.amount", "to": 0.6, "s": 20},
            {"t": 6, "type": "words", "layer": 0, "text": "Breathe in", "mode": "breathe", "fade": 3},
            {"t": 40, "type": "ramp", "path": "fx.fade", "to": 0, "s": 6},
            {"t": 47, "type": "end"}]),
    ]
    return "\n".join(lines)


STORY_ONLY = {"add_scene", "remove_scene", "rename_scene", "set_story", "set_exit", "story_map", "simulate"}


class Author:
    """The drafts and the tools over them."""

    def __init__(self, o: Options):
        self.o = o
        self.drafts: dict[str, Draft] = {}
        self.last: str | None = None
        self._voices: speech.Voices | None = None
        self._gens: dict[str, assets.Generator] | None = None
        self._jobs: jobs.Jobs | None = None

    def jobs(self) -> jobs.Jobs:
        if self._jobs is None:
            self._jobs = jobs.Jobs(self.o, on_done=self._job_done)
        return self._jobs

    def _job_done(self, job: dict) -> None:
        """A job has finished: what it made goes into the draft it was started for."""
        if job.get("draft"):
            last = self.last
            try:
                job["media"] = self.get(job["draft"]).add_media(job["result"]["file"])["name"]
            except RecordingError:
                pass
            self.last = last                            # this isn't the AI turning to that draft

    def voices(self) -> speech.Voices:
        if not self.o.tts:
            raise RecordingError("no speech server is set up (HIVESIGHT_TTS=host:port, a Piper server over Wyoming)")
        if self._voices is None:
            host, port = speech.parse_url(self.o.tts)
            self._voices = speech.Voices(host, port, self.o.tts_voice)
        return self._voices

    def generators(self) -> dict[str, assets.Generator]:
        if self._gens is None:
            self._gens = assets.load_generators(self.o.generators)
        return self._gens

    def _draft_or_none(self, a: dict) -> Draft | None:
        if a.get("add_to_draft") is False:
            return None
        try:
            return self.get(a.get("draft"))
        except RecordingError:
            return None

    def _added(self, a: dict, result: dict) -> dict:
        """Adds a made file to the draft (unless asked not to) and says its name in the recording."""
        d = self._draft_or_none(a)
        if d is not None:
            result["media"] = d.add_media(result["file"])["name"]
            result["added_to_draft"] = d.name
        else:
            result["added_to_draft"] = None
        return result

    def get(self, name: str | None) -> Draft | StoryDraft:
        name = name or self.last
        if not name:
            raise RecordingError("no draft yet: new_draft (or new_story) first")
        if name not in self.drafts:
            for kind in (Draft, StoryDraft):
                try:
                    self.drafts[name] = kind.load(name, self.o)
                    break
                except (OSError, ValueError, KeyError):
                    continue
            else:
                raise RecordingError(f"no draft called {name!r} (list_drafts)") from None
        self.last = name
        return self.drafts[name]

    def _free_name(self, name: str, kind: type) -> None:
        """A recording draft and a story can't share a name (the other kind would be asked for by mistake)."""
        other = StoryDraft if kind is Draft else Draft
        mem = self.drafts.get(name)
        if (mem is not None and not isinstance(mem, kind)) or name in other.names(self.o):
            raise RecordingError(f"there is already a {'story' if other is StoryDraft else 'recording draft'} called {name!r}; "
                                 f"use another name")

    def make_speech(self, a: dict) -> dict:
        o = self.o
        voices = self.voices()
        text = a.get("text")
        if not isinstance(text, str):
            raise RecordingError("text is what to say")
        speed, gap = float(a.get("speed", 1.0)), float(a.get("gap_s", 0.4))
        voice, speaker = voices.resolve(a.get("voice"), a.get("speaker"))
        key = assets.param_key("speech", {"text": text, "voice": voice, "speaker": speaker, "speed": speed, "gap": gap})
        name = a.get("name")
        if not name:                                       # the same request again: the file already made
            cached = assets.generated_dir(o) / f"speech-{key}.ogg"
            info = assets.read_info(cached) if cached.exists() else None
            if info and "timings" in info:
                return {"file": assets.rel(o, cached), "kind": "sound", "reused": True, "duration_s": info["duration_s"],
                        "voice": info["voice"], "timings": info["timings"]}
        path = assets.new_path(o, name or f"speech-{key}", "ogg", bool(name))
        res = speech.speak(text, voices, path, voice, speaker, speed, gap)
        assets.write_info(path, {"generator": "speech", "text": text, "speed": speed, "gap_s": gap, **res})
        return {"file": assets.rel(o, path), "kind": "sound", **res}

    def _story_tool(self, st: StoryDraft, tool: str, a: dict) -> Any:
        """The tools that are about the story and not a scene (None: it is a scene's, the caller carries on with that scene)."""
        if tool == "set_info":
            if a.get("on_end") is not None:
                raise RecordingError("a story has no on_end: end a scene with an action (loop to go round again)")
            st.set_story(title=a.get("title"), description=a.get("description"))
            return st.summary()
        if tool == "set_story":
            st.set_story(a.get("title"), a.get("description"), a.get("entry"), a.get("vars"), a.get("layout"))
            return st.summary()
        if tool == "add_scene":
            st.add_scene(a.get("scene"), a.get("copy_from"))
            return {"scenes": list(st.scenes), "entry": st.entry}
        if tool == "remove_scene":
            left = st.remove_scene(a.get("scene"))
            return {"scenes": list(st.scenes), "still_lead_to_it": left}
        if tool == "rename_scene":
            n = st.rename_scene(a.get("scene"), a.get("to"))
            return {"scenes": list(st.scenes), "references_changed": n}
        if tool == "set_exit":
            return {"scene": a.get("scene"), "exit": st.set_exit(a.get("scene"), a.get("do"))}
        if tool == "story_map":
            return st.story_map()
        if tool == "simulate":
            return st.simulate(a.get("facts"), a.get("vars"), a.get("visits"), a.get("seconds", 3600), a.get("notes", True), a.get("viewer"))
        if tool == "add_media":
            return st.add_media(a.get("file"), a.get("name"))
        if tool == "validate":
            return st.summary()
        if tool == "save":
            return st.save(a.get("filename"))
        return None

    def call(self, tool: str, a: dict) -> Any:
        o = self.o
        if o.generators and tool != "job_status":
            self.jobs().refresh()                       # jobs that have finished since: their files go to their drafts
        if tool == "reference":
            return reference(o)
        if tool == "new_draft":
            name = a.get("name")
            if not isinstance(name, str) or not name.strip():
                raise RecordingError("a draft needs a name")
            self._free_name(name.strip(), Draft)
            d = Draft(name.strip(), o, a.get("title") or name.strip())
            self.drafts[d.name] = d
            self.last = d.name
            d.set_info(a.get("title"), a.get("description"), a.get("on_end"))
            return d.summary()
        if tool == "list_recordings":
            return recordings_folder_listing(o)
        if tool in ("open_story", "open_recording"):
            kind = StoryDraft if tool == "open_story" else Draft
            stem = a.get("name") or str(a.get("file", "")).removesuffix(".hivesight")
            stem = re.sub(r"[^A-Za-z0-9._-]", "_", stem)[:60]
            self._free_name(stem, kind)
            d, notes = open_file(o, a.get("file"), a.get("name"), "story" if tool == "open_story" else "recording",
                                 bool(a.get("replace")), lambda n: n in self.drafts or n in Draft.names(o) or n in StoryDraft.names(o))
            self.drafts[d.name] = d
            self.last = d.name
            return {**notes, "draft": d.name, **d.summary()}
        if tool == "new_story":
            name = a.get("name")
            if not isinstance(name, str) or not name.strip():
                raise RecordingError("a story needs a name")
            self._free_name(name.strip(), StoryDraft)
            st = StoryDraft(name.strip(), o, a.get("title") or name.strip())
            st.add_scene(a.get("entry") or "main")
            self.drafts[st.name] = st
            self.last = st.name
            st.set_story(description=a.get("description"), vars=a.get("vars"))
            return st.summary()
        if tool == "list_drafts":
            return ([{"draft": n, "kind": "recording", "current": n == self.last} for n in Draft.names(o)]
                    + [{"draft": n, "kind": "story", "current": n == self.last} for n in StoryDraft.names(o)])
        if tool == "list_library":
            return authoring.Library(o).listing()
        if tool == "list_voices":
            return self.voices().listing(a.get("language"))
        if tool == "list_generators":
            return assets.describe_generators(self.generators())
        if tool == "describe_media":
            return assets.describe_media(authoring.Library(o), a.get("file"))
        if tool == "look_at_media":
            data, text = assets.look_at_media(authoring.Library(o), a.get("file"), int(a.get("frames", 4)))
            return {"image": data, "text": text}
        if tool == "make_asset":
            return self._added(a, assets.make_asset(o, a.get("kind", ""), a.get("params") or {}, a.get("name")))
        if tool == "run_generator":
            gens = self.generators()
            plan = assets.plan_generator(o, gens, a.get("generator", ""), a.get("params") or {}, a.get("name"))
            if "reused" in plan:
                return self._added(a, plan["reused"])
            if a.get("background", plan["gen"].slow):
                d = self._draft_or_none(a)
                return self.jobs().start(plan, d.name if d else None)
            return self._added(a, assets.run_generator(o, gens, a.get("generator", ""), a.get("params") or {}, a.get("name")))
        if tool == "job_status":
            self.generators()
            return self.jobs().status(a.get("job"))
        if tool == "cancel_job":
            return self.jobs().cancel(a.get("job", ""))
        if tool == "make_speech":
            return self._added(a, self.make_speech(a))
        d = self.get(a.get("draft"))
        if tool in STORY_ONLY and not isinstance(d, StoryDraft):
            raise RecordingError(f"{d.name!r} is a recording draft, not a story: new_story makes one")
        if isinstance(d, StoryDraft):
            done = self._story_tool(d, tool, a)
            if done is not None:
                return done
            d = d.scene(a.get("scene"))
        if tool == "set_info":
            d.set_info(a.get("title"), a.get("description"), a.get("on_end"))
            return d.summary()
        if tool == "set_start":
            return d.set_start(a.get("values"))
        if tool == "add_media":
            return d.add_media(a.get("file"), a.get("name"))
        if tool == "add_events":
            at = d.add_events(a.get("events"))
            return {"added": len(at), "at_index": at, "cues": len(d.events)}
        if tool == "list_events":
            return d.list_events(a.get("from_t"), a.get("to_t"))
        if tool == "remove_events":
            return {"removed": d.remove_events(a.get("indexes"), a.get("from_t"), a.get("to_t")), "cues": len(d.events)}
        if tool == "add_effect":
            at = d.add_effect(a.get("effect"), a.get("t"), a.get("length"), a.get("params"), a.get("fade_in", 0), a.get("fade_out", 0))
            return {"effect": d.list_effects()[at], "effects": len(d.effects)}
        if tool == "list_effects":
            return d.list_effects()
        if tool == "remove_effects":
            return {"removed": d.remove_effects(a.get("indexes")), "effects": len(d.effects)}
        if tool == "state_at":
            return d.state_at(float(a["t"]))
        if tool == "preview":
            times = a.get("times")
            if times is None and a.get("from_t") is not None and a.get("to_t") is not None:
                n = int(a.get("count", 6))
                lo, hi = float(a["from_t"]), float(a["to_t"])
                times = [round(lo + (hi - lo) * i / max(1, n - 1), 2) for i in range(n)]
            if not times:
                raise RecordingError("say when: `times`, or from_t, to_t and count")
            data, notes = d.preview([float(x) for x in times])
            return {"image": data, "text": "\n".join(notes) or "ok (nothing left out beyond the usual: see the tool's description)"}
        if tool == "validate":
            return d.summary()
        if tool == "save":
            return d.save(a.get("filename"))
        raise RecordingError(f"no tool {tool!r}")


for _n in ("set_start", "add_events", "list_events", "remove_events", "add_effect", "list_effects", "remove_effects",
           "state_at", "preview"):
    TOOLS[_n][1]["properties"]["scene"] = SCENE
TOOLS["add_events"][1]["properties"]["events"]["items"]["properties"]["type"]["enum"] += list(authoring.STORY_EVENT_TYPES)
TOOLS["add_events"] = (TOOLS["add_events"][0] + " In a story's scene the story cues are allowed too (marker, set_var, jump, "
                       "choice), and `scene` says which scene.", TOOLS["add_events"][1])
TOOLS["list_drafts"] = ("The drafts and stories kept.", TOOLS["list_drafts"][1])
TOOLS["validate"] = (TOOLS["validate"][0] + " For a story: every scene's checks and the story's own (a goto to a scene or "
                     "marker that isn't there, a choice with no default, a bad condition, the light pulse across jumps).", TOOLS["validate"][1])
TOOLS["save"] = (TOOLS["save"][0] + " A story is saved the same way (scenes get an `end` cue at their length, as the editor writes).",
                 TOOLS["save"][1])


def available(o: Options) -> list[str]:
    """The tools this server offers: speech and generators only when they are set up."""
    gone = set()
    if not o.tts:
        gone |= {"list_voices", "make_speech"}
    if not o.generators:
        gone |= {"list_generators", "run_generator", "job_status", "cancel_job"}
    return [n for n in TOOLS if n not in gone]


def tools_list(o: Options) -> list[dict]:
    return [{"name": n, "description": TOOLS[n][0], "inputSchema": TOOLS[n][1]} for n in available(o)]


def handle(msg: dict, author: Author) -> dict | None:
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None

    def ok(result):
        return {"jsonrpc": "2.0", "id": mid, "result": result}

    if method == "initialize":
        return ok({"protocolVersion": (msg.get("params") or {}).get("protocolVersion", base.PROTOCOL),
                   "capabilities": {"tools": {}}, "serverInfo": {"name": "hivesight-author", "version": "1"},
                   "instructions": "Make a HiveSight recording offline. Call `reference` first: it has the cue types, "
                                   "every setting with its range, and what this server allows."})
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": tools_list(author.o)})
    if method == "tools/call":
        p = msg.get("params") or {}
        name = p.get("name", "")
        if name not in available(author.o):
            return ok(base._text(f"no tool {name!r}", True))
        try:
            res = author.call(name, p.get("arguments") or {})
            if isinstance(res, dict) and isinstance(res.get("image"), bytes):
                return ok({"content": [{"type": "image", "data": base64.b64encode(res["image"]).decode(), "mimeType": "image/jpeg"},
                                       {"type": "text", "text": res["text"]}], "isError": False})
            return ok(base._text(res))
        except RecordingError as e:
            return ok(base._text(str(e), True))
        except (TypeError, ValueError, KeyError) as e:
            return ok(base._text(f"bad arguments: {e}", True))
        except OSError as e:
            return ok(base._text(f"{type(e).__name__}: {e}", True))
    return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"unknown method {method}"}}


def serve(author: Author, inp=sys.stdin, out=sys.stdout, log: Callable[[str], None] | None = None):
    for line in inp:
        line = line.strip()
        if not line:
            continue
        try:
            reply = handle(json.loads(line), author)
        except Exception as e:
            if log:
                log(f"bad message: {e}")
            continue
        if reply is not None:
            out.write(json.dumps(reply) + "\n")
            out.flush()


def main() -> int:
    o = Options.from_env()
    print(f"hivesight-author: media {', '.join(map(str, o.media_dirs))}; toys {'on' if o.toys else 'off'}; "
          f"light pulse {'on' if o.light_pulse else 'off'}; speech {o.tts or 'off'}"
          f"{' (' + o.tts_voice + ')' if o.tts and o.tts_voice else ''}; "
          f"generators {o.generators or 'none'}; saving to {o.out_dir}", file=sys.stderr, flush=True)
    try:
        serve(Author(o), log=lambda s: print(f"hivesight-author: {s}", file=sys.stderr, flush=True))
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
