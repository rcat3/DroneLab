#!/usr/bin/python3
"""An MCP server for making HiveSight recordings from nothing, offline.

Where `hivesight_mcp.py` drives a live session, this one builds a recording
(.hivesight) a Vessel plays by itself: a start state, cues at times, and the
pictures, videos and sounds they use. No Guide, session or Vessel is needed. The
file is signed with the Guide's own key, like one made in the Guide's editor.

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
import sys
from typing import Any, Callable

import assets
import authoring
import effects
import hivesight_mcp as base
import jobs
import speech
from authoring import Draft, Options
from recording import RecordingError

DRAFT = {"type": "string", "description": "the draft's name (default: the one used last)"}
ONEND = {"type": "string", "enum": ["stop", "loop"], "description": "what it does at its end: stop (fade out and wait: the default) or loop (begin again at once, with no gap and no fade: make the end flow into the start)"}
T = {"type": "number", "minimum": 0, "description": "seconds from the start of the recording"}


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
                   "black or out to black), Binaural beats, Light pulse, Screen look, Volume and pan, or a Zoom and pan. It is "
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
        "left|right; tb/htb: top/bottom; eq: a 360 equirectangular video or photo, which the Vessel looks round with head tracking, starting with its action straight ahead (heading_yaw: degrees right of the file's middle where the action is, -180..180; heading_pitch: degrees up, -90..90; both 0 by default; carry_yaw: true keeps how far left or right of the last 360 picture's action the viewer was looking, instead of facing the action again (false by default); carry_pitch: true by default, keeps the up/down place so looking up is never taken as straight ahead; these four go in the source and only on a 360 picture); eqtb/eqsbs: a stereo 360 video, left eye on top/left; the exported MP4 and the preview look straight ahead). transition is {effect: cut|fade|dissolve, s}: fade goes out through black and in "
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
        "{levels: {\"V2\": 12}, pattern: \"Wave\", speed: 100}, and {stop: true} to stop all. Patterns: "
        + ", ".join(authoring.BUILTIN_PATTERNS) + " (speed 25..300 %; a level is how high the pattern goes). A set names the "
        "channels it drives; channels it doesn't name keep what they had. Always end with a stop. The person must agree before "
        "the toys play, and their own limits apply.",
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
        "them or fade them. a `dim` fades the sound too (it also sets mix.master, as `Sound left`); give params mix.master 1 for the picture alone.",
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

    def get(self, name: str | None) -> Draft:
        name = name or self.last
        if not name:
            raise RecordingError("no draft yet: new_draft first")
        if name not in self.drafts:
            try:
                self.drafts[name] = Draft.load(name, self.o)
            except (OSError, ValueError, KeyError):
                raise RecordingError(f"no draft called {name!r} (list_drafts)") from None
        self.last = name
        return self.drafts[name]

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
            d = Draft(name.strip(), o, a.get("title") or name.strip())
            self.drafts[d.name] = d
            self.last = d.name
            d.set_info(a.get("title"), a.get("description"), a.get("on_end"))
            return d.summary()
        if tool == "list_drafts":
            return [{"draft": n, "current": n == self.last} for n in Draft.names(o)]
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
