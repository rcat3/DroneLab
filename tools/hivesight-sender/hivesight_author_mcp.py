#!/usr/bin/python3
"""An MCP server for making HiveSight recordings from nothing, offline.

Where `hivesight_mcp.py` drives a live session, this one builds a recording
(.hivesight) a Vessel plays by itself: a start state, cues at times, and the
pictures, videos and sounds they use. No Guide, session or Vessel is needed. The
file is signed with the Guide's own key, like one made in the Guide's editor.

    claude mcp add hivesight-author -- /usr/bin/python3 /path/to/hivesight_author_mcp.py

The environment (all optional):

    HIVESIGHT_MEDIA         folders the media may come from, `:` apart (default ~/Documents/HiveSight/media);
                            the sender's built-in videos are always there as builtin/...
    HIVESIGHT_OUT           where recordings are saved (default ~/Documents/HiveSight)
    HIVESIGHT_AUTHOR_DIR    where drafts are kept between runs
    HIVESIGHT_IDENTITY      the Guide's identity seed (default: the Linux app's)
    HIVESIGHT_AUTHOR_NAME   the name it signs with (default: the Guide's username)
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

import authoring
import hivesight_mcp as base
from authoring import Draft, Options
from recording import RecordingError

DRAFT = {"type": "string", "description": "the draft's name (default: the one used last)"}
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
                       "description": {"type": "string", "description": "a note the person reads before it plays (up to 2000 characters)"}},
                      ["name"])),
    "list_drafts": ("The drafts kept, with their size.", obj({})),
    "set_info": ("Change the draft's title or the note the person reads before it plays.",
                 obj({"draft": DRAFT, "title": {"type": "string"}, "description": {"type": "string"}})),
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
        "left|right; tb/htb: top/bottom). transition is {effect: cut|fade|dissolve, s}: fade goes out through black and in "
        "again in `s` seconds in all; dissolve crosses over with no dip. A new picture cue replaces the last.",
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

    def call(self, tool: str, a: dict) -> Any:
        o = self.o
        if tool == "reference":
            return reference(o)
        if tool == "new_draft":
            name = a.get("name")
            if not isinstance(name, str) or not name.strip():
                raise RecordingError("a draft needs a name")
            d = Draft(name.strip(), o, a.get("title") or name.strip())
            self.drafts[d.name] = d
            self.last = d.name
            d.set_info(a.get("title"), a.get("description"))
            return d.summary()
        if tool == "list_drafts":
            return [{"draft": n, "current": n == self.last} for n in Draft.names(o)]
        if tool == "list_library":
            return authoring.Library(o).listing()
        d = self.get(a.get("draft"))
        if tool == "set_info":
            d.set_info(a.get("title"), a.get("description"))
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


def tools_list() -> list[dict]:
    return [{"name": n, "description": doc, "inputSchema": schema} for n, (doc, schema) in TOOLS.items()]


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
        return ok({"tools": tools_list()})
    if method == "tools/call":
        p = msg.get("params") or {}
        name = p.get("name", "")
        if name not in TOOLS:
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
          f"light pulse {'on' if o.light_pulse else 'off'}; saving to {o.out_dir}", file=sys.stderr, flush=True)
    try:
        serve(Author(o), log=lambda s: print(f"hivesight-author: {s}", file=sys.stderr, flush=True))
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
