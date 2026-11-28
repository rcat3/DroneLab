#!/usr/bin/python3
"""Makes small test recordings (.hivesight) to import on a phone.

    /usr/bin/python3 tools/hivesight-sender/make_test_recordings.py OUT_DIR

Signed with a test author (named "Test Author", a fixed key, so the same
person every time you make them). Three recordings:

  breathing    settings only: the spiral swells and fades, beats come in
  words        words typed on and cleared over a slow glow
  light pulse  the same with the light pulse in it, to try the consent step
"""
from __future__ import annotations

import hashlib
import sys
from pathlib import Path

from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

import recording

TEST_AUTHOR = Ed25519PrivateKey.from_private_bytes(hashlib.sha256(b"hivesight test author").digest())


def word(t, layer, text, **kw):
    return {"t": t, "type": "words", "layer": layer, "text": text, "fade": 2.0, **kw}


def breathing():
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          {"t": 0.0, "type": "set", "path": "beats.on", "value": True}]
    t = 2.0
    for _ in range(6):
        ev.append({"t": t, "type": "ramp", "path": "spiral.amount", "to": 0.8, "s": 4.0})
        ev.append({"t": t + 5.0, "type": "ramp", "path": "spiral.amount", "to": 0.1, "s": 5.0})
        t += 10.0
    ev.append({"t": t, "type": "end"})
    return {"start": {"spiral": {"amount": 0.0, "speed": 0.2, "arms": 3}, "beats": {"beat_hz": 6.0},
                      "mix": {"beats_vol": 0.3}}, "events": ev}


def words_glow(pulse: bool):
    ev = [{"t": 0.0, "type": "set", "path": "fx.fade", "value": 1.0},
          {"t": 0.0, "type": "ramp", "path": "spiral.amount", "to": 0.5, "s": 6.0},
          word(3.0, 0, "Breathe in", size=0.14, mode="still"),
          {"t": 8.0, "type": "words_clear", "layers": [0], "fade": 2.0},
          word(10.0, 0, "Breathe out", size=0.14),
          {"t": 15.0, "type": "words_clear", "layers": [0], "fade": 2.0},
          word(17.0, 1, "Let go", size=0.2, color="#ff80c0"),
          {"t": 24.0, "type": "words_clear", "fade": 3.0}]
    if pulse:
        ev.insert(2, {"t": 1.0, "type": "set", "path": "photic.on", "value": True})
        ev.append({"t": 27.0, "type": "set", "path": "photic.on", "value": False})
    ev.append({"t": 30.0, "type": "end"})
    start = {"spiral": {"amount": 0.0, "speed": 0.15}}
    if pulse:
        start["photic"] = {"hz": 8.0, "depth": 0.4, "amount": 0.2, "sync": False}
    return {"start": start, "events": ev}


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else ".")
    out.mkdir(parents=True, exist_ok=True)
    for name, title, tl, about in (
        ("breathing", "Breathing", breathing(),
         "A minute of slow breathing: a spiral that swells and fades, and soft beats underneath. Nothing flashes."),
        ("words", "Words on a glow", words_glow(False),
         "Three short phrases to breathe to, over a slow glow. Settle in before it starts."),
        ("light-pulse", "Words with a light pulse", words_glow(True),
         "The same words with a flashing light pulse. Not for anyone sensitive to flashing lights."),
    ):
        p = out / f"{name}.hivesight"
        m = recording.build(p, title=title, author=TEST_AUTHOR, author_name="Test Author", timeline=tl,
                            description=about, origin="script")
        print(f"{p}: {m['length_s']:.0f} s, uses {', '.join(m['features']) or 'settings only'}")


if __name__ == "__main__":
    main()
