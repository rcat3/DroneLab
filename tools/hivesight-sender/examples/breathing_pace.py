#!/usr/bin/python3
"""A breathing pace: the picture rises and falls with the breath, and slows down.

    HIVESIGHT_TOKEN=hs_... /usr/bin/python3 breathing_pace.py --minutes 5 --from 6 --to 4

Each breath is two ramps of `fx.fade` (in, then out), so the Guide records two
smooth moves a breath rather than hundreds of sets. The breaths per minute glide
from --from to --to over the run. --words puts "Breathe in" / "Breathe out" up
(needs the token's words scope). The token needs the settings scope.

Start a session in the Guide first. Ctrl-C ends the script with a goodbye, so
the session stays as it is; a script that is killed drops, and the session
fades out.
"""
import argparse
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from hivesight_client import CueRefused, Guide  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", default=os.environ.get("HIVESIGHT_URL", "127.0.0.1"))
    ap.add_argument("--token", default=None)
    ap.add_argument("--fingerprint", default=None)
    ap.add_argument("--minutes", type=float, default=5.0)
    ap.add_argument("--from", dest="start", type=float, default=6.0, help="breaths a minute at the start")
    ap.add_argument("--to", dest="end", type=float, default=4.0, help="breaths a minute at the end")
    ap.add_argument("--low", type=float, default=0.35, help="fx.fade at the bottom of a breath (0 to 1)")
    ap.add_argument("--high", type=float, default=1.0, help="fx.fade at the top")
    ap.add_argument("--inhale", type=float, default=0.4, help="share of a breath spent breathing in")
    ap.add_argument("--words", action="store_true", help="show Breathe in / Breathe out")
    a = ap.parse_args()

    total = a.minutes * 60
    try:
        with Guide(a.url, a.token, a.fingerprint) as g:
            g.set("fx.fade", a.low)
            t0 = time.monotonic()
            while (t := time.monotonic() - t0) < total:
                bpm = a.start + (a.end - a.start) * t / total
                breath = 60.0 / bpm
                inhale, exhale = breath * a.inhale, breath * (1 - a.inhale)
                if a.words:
                    g.words(layer=0, text="Breathe in", size=60)
                g.ramp("fx.fade", a.high, inhale)
                g.wait(inhale)
                if a.words:
                    g.words(layer=0, text="Breathe out", size=60)
                g.ramp("fx.fade", a.low, exhale)
                g.wait(exhale)
            if a.words:
                g.words_clear()
    except (CueRefused, ConnectionError, ValueError) as e:
        print(f"breathing_pace: {e}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
