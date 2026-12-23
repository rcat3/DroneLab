"""HiveSight recordings (.hivesight): writing, reading and checking them.

A recording is a zip with nothing compressed (media is compressed already,
and a stored file can be played where it lies):

    manifest.json   who made it, what it is, what it uses, a hash of every
                    other file
    manifest.sig    the author's Ed25519 signature over manifest.json's bytes
                    (hex), made with RECORDING_DOMAIN in front
    timeline.json   the start state and the timed events
    media/...       pictures and sound the timeline points at (later steps)

The signature covers the manifest's exact bytes, so there is nothing to
canonicalise; the manifest's hashes tie the rest to it. The app's Dart side
(lib/comm/hivesight_recording.dart) reads and checks the same format; the
format is described in docs/development/hivesight-recordings.md.
"""
from __future__ import annotations

import hashlib
import json
import shutil
import time
import zipfile
from pathlib import Path

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey, Ed25519PublicKey

import story

FORMAT = 1
RECORDING_DOMAIN = b"dronelab-hivesight-recording-v1\0"

# Settings a recording may set: the Vessel ignores everything else
SETTING_SECTIONS = ("mix", "beats", "fx", "spiral", "photic", "image", "color")
EVENT_TYPES = ("set", "ramp", "words", "words_append", "words_clear", "picture", "audio", "audio_stop", "audio_ctl", "video", "toys", "end")
AUDIO_TRACKS = ("voice", "music")
PICTURE_KINDS = ("file", "image", "color", "black")
LAYOUTS = ("mono", "sbs", "hsbs", "tb", "htb", "eq", "eqtb", "eqsbs", "eq180", "eq180tb", "eq180sbs")
TRANSITIONS = ("cut", "fade", "dissolve")
STORY_EVENT_TYPES = ("marker", "set_var", "jump", "choice")   # only in a story's scenes (docs/development/hivesight-interactive.md)
STORY_REQUIREMENT = "branching"
ON_END = ("stop", "loop")   # the timeline's `on_end`: wait at the end (the default), or begin again at once
MAX_PHOTIC_HZ = 30.0
MAX_DESCRIPTION = 2000     # shown before it plays


class RecordingError(Exception):
    """A recording that can't be used, in words for the person."""


def _hash(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def key_hex(private: Ed25519PrivateKey) -> str:
    from cryptography.hazmat.primitives import serialization
    return private.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw).hex()


def requires_of(timeline: dict) -> list[str]:
    """What a player must be able to do to play the timeline as meant (the manifest's `requires`): words
    with {{variables}} need a player that fills them in; an older one would show the braces."""
    for e in timeline.get("events", []):
        if str(e.get("type", "")).startswith("words") and "{{" in str(e.get("text", "")):
            return ["variables"]
    return []


ESTIM_STOP, ESTIM_SET = 0x50, 0x51   # others.h: the wearer's E-stim box; a set is levelA, levelB (0-100), preset, effect


def toys_command(e: dict) -> bytes:
    """The command bytes of a toys cue, or b"" if it doesn't read."""
    import base64
    try:
        return base64.b64decode(str(e.get("v", "")), validate=True)
    except Exception:
        return b""


def is_estim_cue(e: dict) -> bool:
    """A toys cue that is for the E-stim box (0x50 stop, 0x51 set)."""
    b = toys_command(e) if e.get("type") == "toys" else b""
    return bool(b) and b[0] in (ESTIM_STOP, ESTIM_SET)


def features_of(timeline: dict) -> list[str]:
    """What the timeline uses, for the manifest (and the Vessel's consent step)."""
    used: set[str] = set()
    sets = [(e.get("path"), e.get("value")) for e in timeline.get("events", []) if e.get("type") == "set"]
    sets += [(e.get("path"), e.get("to")) for e in timeline.get("events", []) if e.get("type") == "ramp"]
    start = timeline.get("start", {})
    if start.get("photic", {}).get("on") is True:
        used.add("light_pulse")
    for path, value in sets:
        if path == "photic.on" and value is True:
            used.add("light_pulse")
    if any(e.get("type", "").startswith("words") for e in timeline.get("events", [])):
        used.add("words")
    for e in timeline.get("events", []):
        if e.get("type") == "picture":
            kind = (e.get("source") or {}).get("kind")
            if kind == "file":
                used.add("video")
            elif kind == "image":
                used.add("images")
        if e.get("type") == "audio":
            used.add(e.get("track", ""))
        if e.get("type") == "toys":
            used.add("estim" if is_estim_cue(e) else "toys")   # E-stim has its own consent, apart from Vibe toys
    return sorted(used)


def length_of(timeline: dict) -> float:
    ends = [float(e.get("t", 0)) + (float(e.get("s", 0)) if e.get("type") == "ramp" else 0)
            for e in timeline.get("events", [])]
    return max(ends, default=0.0)


def check_timeline(timeline: dict, story: bool = False) -> None:
    """Raises RecordingError for a timeline the Vessel couldn't play. [story]: it's one scene of a story."""
    if timeline.get("format") != FORMAT:
        raise RecordingError("timeline: unknown format")
    events = timeline.get("events")
    if not isinstance(events, list):
        raise RecordingError("timeline: events missing")
    if timeline.get("on_end", "stop") not in ON_END:
        raise RecordingError(f"timeline: on_end is one of {', '.join(ON_END)}")
    last = 0.0
    for n, e in enumerate(events):
        if e.get("type") not in EVENT_TYPES + (STORY_EVENT_TYPES if story else ()):
            raise RecordingError(f"event {n}: unknown type {e.get('type')!r}")
        t = e.get("t")
        if not isinstance(t, (int, float)) or t < last:
            raise RecordingError(f"event {n}: times must not go backwards")
        last = float(t)
        if e["type"] == "picture":
            check_picture(n, e)
        if e["type"] in ("audio", "audio_stop", "audio_ctl"):
            check_audio(n, e)
        if e["type"] in ("video", "audio_ctl"):
            check_control(n, e)
        if e["type"] == "toys" and not (isinstance(e.get("v"), str) and 0 < len(e["v"]) <= 400):
            raise RecordingError(f"event {n}: a toys cue carries a command (v, base64)")
        if is_estim_cue(e):
            b = toys_command(e)
            if not (b == bytes([ESTIM_STOP]) or (b[0] == ESTIM_SET and len(b) == 5 and b[1] <= 100 and b[2] <= 100)):
                raise RecordingError(f"event {n}: an E-stim cue is 0x50 (stop) or 0x51 + level A, level B (0-100), preset, effect")
        if e["type"] in ("set", "ramp") and str(e.get("path", "")).split(".")[0] not in SETTING_SECTIONS:
            raise RecordingError(f"event {n}: {e.get('path')!r} can't be set by a recording")


def check_picture(n: int, e: dict) -> None:
    src = e.get("source")
    if not isinstance(src, dict) or src.get("kind") not in PICTURE_KINDS:
        raise RecordingError(f"event {n}: a picture needs a source of {', '.join(PICTURE_KINDS)}")
    if src["kind"] in ("file", "image"):
        name = src.get("file")
        if not isinstance(name, str) or not name.startswith("media/") or ".." in name:
            raise RecordingError(f"event {n}: a picture's file lives under media/")
        if src.get("layout", "mono") not in LAYOUTS:
            raise RecordingError(f"event {n}: unknown layout {src.get('layout')!r}")
    if src["kind"] == "color" and (isinstance(src.get("rgb"), bool) or not isinstance(src.get("rgb"), int) or not 0 <= src["rgb"] <= 0xFFFFFF):
        raise RecordingError(f"event {n}: a colour picture's rgb is a whole number, 0 to 0xFFFFFF (0x802020), not text")
    tr = e.get("transition") or {}
    if tr.get("effect", "cut") not in TRANSITIONS or not 0 <= float(tr.get("s", 0)) <= 60:
        raise RecordingError(f"event {n}: unknown transition")


def check_audio(n: int, e: dict) -> None:
    if e.get("track") not in AUDIO_TRACKS:
        raise RecordingError(f"event {n}: unknown sound track {e.get('track')!r}")
    if e["type"] == "audio":
        name = e.get("file")
        if not isinstance(name, str) or not name.startswith("media/") or ".." in name:
            raise RecordingError(f"event {n}: sound lives under media/")


def check_control(n: int, e: dict) -> None:
    if not (isinstance(e.get("paused"), bool) or (isinstance(e.get("seek"), (int, float)) and e["seek"] >= 0)):
        raise RecordingError(f"event {n}: {e['type']} needs paused (true/false) or seek (seconds)")


def build(path, *, title: str, author: Ed25519PrivateKey, author_name: str, timeline: dict,
          description: str = "", media: dict[str, bytes | Path] | None = None,
          created: float | None = None, origin: str = "hand") -> dict:
    """Writes the recording to [path] and returns its manifest. [media] maps
    names inside the zip (media/...) to bytes or a file."""
    if len(description) > MAX_DESCRIPTION:
        raise RecordingError(f"the description is over {MAX_DESCRIPTION} characters")
    timeline = dict(timeline, format=FORMAT)
    check_timeline(timeline)
    timeline_bytes = json.dumps(timeline, separators=(",", ":"), ensure_ascii=False).encode()
    files = {"timeline.json": {"kind": "timeline", "size": len(timeline_bytes), "sha256": _hash(timeline_bytes)}}
    payloads = _add_media(files, media)
    features = features_of(timeline)
    manifest = {
        "format": FORMAT,
        "id": _hash(timeline_bytes + title.encode())[:16],
        "title": title,
        "description": description,
        "author": {"key": key_hex(author), "name": author_name},
        "created": int(created if created is not None else time.time()),
        "origin": origin,           # "hand", "live" or "script"
        "length_s": round(length_of(timeline), 3),
        "features": features,
        "files": files,
    }
    if requires_of(timeline):
        manifest["requires"] = requires_of(timeline)
    _write(path, author, manifest, {"timeline.json": timeline_bytes}, payloads)
    return manifest


def _add_media(files: dict, media) -> dict:
    """Adds [media] (name -> bytes or a file) to the manifest's [files] with their hashes; returns what to write."""
    payloads: dict[str, bytes | str | Path] = {}
    for name, src in (media or {}).items():
        if not name.startswith("media/") or ".." in name:
            raise RecordingError(f"{name}: media files live under media/")
        # A file is read in pieces (a video can be gigabytes), never held whole
        h = hashlib.sha256()
        if isinstance(src, bytes):
            h.update(src)
            size = len(src)
        else:
            size = 0
            with open(src, "rb") as f:
                while chunk := f.read(1 << 20):
                    h.update(chunk)
                    size += len(chunk)
        files[name] = {"kind": "media", "size": size, "sha256": h.hexdigest()}
        payloads[name] = src
    return payloads


def _write(path, author: Ed25519PrivateKey, manifest: dict, texts: dict[str, bytes], payloads: dict) -> None:
    """Signs [manifest] and writes the zip: the manifest, its signature, the small files [texts], then the media."""
    manifest_bytes = json.dumps(manifest, indent=1, ensure_ascii=False).encode()
    sig = author.sign(RECORDING_DOMAIN + manifest_bytes).hex()
    with zipfile.ZipFile(path, "w", zipfile.ZIP_STORED, allowZip64=True) as z:
        z.writestr("manifest.json", manifest_bytes)
        z.writestr("manifest.sig", sig)
        for name, data in texts.items():
            z.writestr(name, data)
        for name, src in payloads.items():
            if isinstance(src, bytes):
                z.writestr(name, src)
            else:
                with open(src, "rb") as f, z.open(zipfile.ZipInfo(name), "w", force_zip64=True) as out:
                    shutil.copyfileobj(f, out, 1 << 20)


def build_story(path, *, title: str, author: Ed25519PrivateKey, author_name: str, graph: dict, scenes: dict[str, dict],
                description: str = "", media: dict[str, bytes | Path] | None = None,
                created: float | None = None, origin: str = "hand") -> dict:
    """Writes an interactive recording to [path] and returns its manifest. [graph] is graph.json's content with
    each scene's `next` only (`{"entry": "a", "vars": {}, "scenes": {"a": {"next": {...}}}}`); [scenes] maps each
    scene's id to its timeline, which is written as scenes/<id>.json."""
    if len(description) > MAX_DESCRIPTION:
        raise RecordingError(f"the description is over {MAX_DESCRIPTION} characters")
    if graph.get("entry") not in scenes or set(graph.get("scenes", {})) != set(scenes):
        raise RecordingError("the graph's scenes and the timelines don't match, or the entry scene is missing")
    try:
        checked = story.Graph.from_json(
            {"entry": graph["entry"], "vars": graph.get("vars"), "scenes": {sid: {"next": g.get("next")} for sid, g in graph["scenes"].items()}},
            {sid: {"events": tl.get("events", []), "start": tl.get("start")} for sid, tl in scenes.items()})
    except story.StoryError as e:
        raise RecordingError(f"story: {e}") from None
    problems = [str(i) for i in checked.validate() if i.error]
    if problems:
        raise RecordingError("story: " + "; ".join(problems))
    out_graph = {"format": FORMAT, "entry": graph["entry"]}
    if graph.get("vars"):
        out_graph["vars"] = graph["vars"]
    out_graph["scenes"] = {sid: {"timeline": f"scenes/{sid}.json", **({"next": checked.scenes[sid].next} if checked.scenes[sid].next else {})}
                           for sid in graph["scenes"]}
    layout = {sid: [float(x), float(y)] for sid, (x, y) in (graph.get("layout") or {}).items() if sid in scenes}
    if layout:
        out_graph["layout"] = layout        # where the story map editor draws each scene; players ignore it
    graph_bytes = json.dumps(out_graph, separators=(",", ":"), ensure_ascii=False).encode()
    files = {"graph.json": {"kind": "story", "size": len(graph_bytes), "sha256": _hash(graph_bytes)}}
    texts = {"graph.json": graph_bytes}
    ident = bytearray(graph_bytes)
    features: set[str] = set()
    requires = {STORY_REQUIREMENT}
    length = 0.0
    for sid in sorted(scenes):
        tl = dict(scenes[sid], format=FORMAT)
        try:
            check_timeline(tl, story=True)
        except RecordingError as e:
            raise RecordingError(f"scene {sid}: {e}") from None
        data = json.dumps(tl, separators=(",", ":"), ensure_ascii=False).encode()
        name = f"scenes/{sid}.json"
        files[name] = {"kind": "timeline", "size": len(data), "sha256": _hash(data)}
        texts[name] = data
        ident += data
        features.update(features_of(tl))
        requires.update(requires_of(tl))
        length += length_of(tl)
    payloads = _add_media(files, media)
    manifest = {
        "format": FORMAT,
        "id": _hash(bytes(ident) + title.encode())[:16],
        "title": title,
        "description": description,
        "author": {"key": key_hex(author), "name": author_name},
        "created": int(created if created is not None else time.time()),
        "origin": origin,
        "length_s": round(length, 3),   # the scenes added up: what a story plays depends on its choices
        "features": sorted(features),
        "requires": sorted(requires),
        "files": files,
    }
    _write(path, author, manifest, texts, payloads)
    return manifest


def verify(path) -> tuple[dict, dict]:
    """Reads and checks a recording: returns (manifest, timeline). Raises
    RecordingError if it is damaged, altered, or not signed by its author."""
    try:
        with zipfile.ZipFile(path) as z:
            names = set(z.namelist())
            story = "graph.json" in names
            for need in ("manifest.json", "manifest.sig", "graph.json" if story else "timeline.json"):
                if need not in names:
                    raise RecordingError(f"{need} is missing")
            manifest_bytes = z.read("manifest.json")
            sig = bytes.fromhex(z.read("manifest.sig").decode().strip())
            manifest = json.loads(manifest_bytes)
            if manifest.get("format") != FORMAT:
                raise RecordingError("a newer kind of recording than this knows")
            try:
                Ed25519PublicKey.from_public_bytes(bytes.fromhex(manifest["author"]["key"])).verify(
                    sig, RECORDING_DOMAIN + manifest_bytes)
            except (InvalidSignature, ValueError, KeyError):
                raise RecordingError("the signature doesn't match: it has been altered") from None
            for name, info in manifest["files"].items():
                if name not in names:
                    raise RecordingError(f"{name} is missing")
                data = z.read(name)
                if len(data) != info["size"] or _hash(data) != info["sha256"]:
                    raise RecordingError(f"{name} has been altered")
            if story:
                timeline = json.loads(z.read("graph.json"))   # a story's "timeline" is its graph
                scenes = [json.loads(z.read(s["timeline"])) for s in timeline["scenes"].values()]
            else:
                timeline = json.loads(z.read("timeline.json"))
    except (zipfile.BadZipFile, json.JSONDecodeError, ValueError, KeyError) as e:
        raise RecordingError(f"damaged ({e})") from None
    if story:
        for sc in scenes:
            check_timeline(sc, story=True)
    else:
        check_timeline(timeline)
    return manifest, timeline
