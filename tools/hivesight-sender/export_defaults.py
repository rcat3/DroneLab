#!/usr/bin/python3
"""Writes the sender's settings tree for the app's own (Dart) sender, app/assets/hivesight/sender_defaults.json:
every setting's default, the voice presets, which voice settings are the microphone's own, which sections a scene keeps,
and the commands (their fields and scopes, for the Guide API).

    /usr/bin/python3 export_defaults.py          # writes the file
    /usr/bin/python3 export_defaults.py --check  # says whether it is up to date (tests/defaults_test.py)

The Dart sender (app/lib/comm/sender/) reads it instead of keeping a second copy of the tree. Run this after changing
DEFAULT_STATE, VOICE_MIC_KEYS, SCENE_SECTIONS or presets.json."""
from __future__ import annotations

import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
OUT = HERE.parents[1] / "app" / "assets" / "hivesight" / "sender_defaults.json"


def content() -> str:
    sys.path.insert(0, str(HERE))
    import hivesight_sender as s
    from dispatcher import Dispatcher
    # The commands, without a running sender: register them on one that was never started
    stub = object.__new__(s.Sender)
    stub.dispatcher = Dispatcher()
    stub._register_commands()
    doc = {
        "defaults": s.DEFAULT_STATE,
        "presets": json.loads((HERE / "presets.json").read_text()),
        "voice_mic_keys": sorted(s.VOICE_MIC_KEYS),
        "scene_sections": list(s.SCENE_SECTIONS),
        # What a script may send (the Guide API's /api/describe, and the Dart sender's cue checks)
        "commands": stub.dispatcher.describe(),
    }
    return json.dumps(doc, indent=1, sort_keys=False) + "\n"


if __name__ == "__main__":
    text = content()
    if "--check" in sys.argv:
        ok = OUT.exists() and OUT.read_text() == text
        print("up to date" if ok else "OUT OF DATE: run export_defaults.py")
        sys.exit(0 if ok else 1)
    OUT.write_text(text)
    print("wrote", OUT)
