#!/usr/bin/python3
"""Runs the shared cases for taking turns (app/test/share_cases.json and share_host_cases.json) on the unit's
C (core/app/turns.c), the same files the app's Dart runs (app/test/share_cases_test.dart,
share_host_cases_test.dart), so the two can't drift apart.

    python3 platforms/host/tests/turns_test.py

It builds the C with the system's cc into a temporary folder. A case is a list of script lines; see the
`about` of each file for what a line does.
"""
from __future__ import annotations

import ctypes
import json
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
CASES = ROOT / "app" / "test"

CLASSES = {"vibe": 2, "estim": 3, "display": 1, "sounds": 6}
MODES = {"open": 0, "leave": 1, "timed": 2}
STANDING = ["open", "yours", "free", "locked", "stopped", "denied"]
VERDICT = ["ok", "locked"]
ALL = [2, 3, 1, 6]


def build(out: Path) -> ctypes.CDLL:
    so = out / "libturns_test.so"
    subprocess.run(["cc", "-O1", "-g", "-fPIC", "-shared", "-Wall", "-Wextra", "-Wno-unused-parameter",
                    "-I", str(ROOT / "core"), "-o", str(so), str(ROOT / "core/app/turns.c"),
                    str(HERE / "turns_shim.c")], check=True)
    lib = ctypes.CDLL(str(so))
    u8p, u32p = ctypes.POINTER(ctypes.c_uint8), ctypes.POINTER(ctypes.c_uint32)
    c = ctypes
    lib.s_rule.argtypes = [c.c_int] * 4
    lib.s_all.argtypes = [c.c_int] * 3
    lib.s_onerule.argtypes = [c.c_int]
    lib.s_stopfrom.argtypes = [c.c_int]
    lib.s_yields.argtypes = [c.c_int]
    lib.s_cmd.argtypes = [c.c_char_p, c.c_int, c.c_int, c.c_int, c.c_uint32]
    lib.s_cmd.restype = c.c_int
    lib.s_arb_watch.argtypes = [c.c_char_p, u8p, c.c_int, c.c_uint32]
    lib.s_arb_unwatch.argtypes = [c.c_char_p, c.c_uint32]
    lib.s_remove.argtypes = [c.c_char_p]
    lib.s_holders.argtypes = [c.c_int, c.c_uint32, c.c_char_p]
    lib.s_standing.argtypes = [c.c_char_p, c.c_int, c.c_uint32]
    lib.s_standing.restype = c.c_int
    lib.s_local.argtypes = [c.c_char_p]
    lib.s_mirror.argtypes = [c.c_char_p, c.c_uint32, c.c_char_p]
    lib.s_host_watch.argtypes = [c.c_char_p, u8p, u32p, c.c_int, u8p, c.c_int, u8p, c.c_int, c.c_uint32]
    lib.s_record.argtypes = [c.c_int, u8p, c.c_int, c.c_char_p, c.c_uint32]
    lib.s_apply.argtypes = [c.c_int, u8p, c.c_int, c.c_char_p, c.c_uint32]
    lib.s_tick.argtypes = [c.c_uint32]
    lib.s_sent_n.restype = c.c_int
    lib.s_sent.argtypes = [c.c_int, c.c_char_p, u8p]
    lib.s_sent.restype = c.c_int
    for f in (lib.s_estim_body, lib.s_vibe_body):
        f.argtypes = [u8p, c.c_int, u8p, c.c_int, u8p]
        f.restype = c.c_int
    return lib


def buf(data: bytes):
    return (ctypes.c_uint8 * max(len(data), 1))(*data)


def unhex(s: str) -> bytes:
    return b"" if s == "-" else bytes.fromhex(s)


def hexs(b: bytes) -> str:
    return b.hex() if b else "-"


class Sent:
    def __init__(self, who: str, what: bytes):
        self.who, self.what = who, what


def sent_list(lib) -> list[Sent]:
    out = []
    for i in range(lib.s_sent_n()):
        who, what = ctypes.create_string_buffer(16), (ctypes.c_uint8 * 200)()
        n = lib.s_sent(i, who, what)
        out.append(Sent(who.value.decode(), bytes(what[:n])))
    return out


def parse_state(w: bytes):
    return dict(cls=w[1], rev=int.from_bytes(w[2:6], "little"),
                kind="snapshot" if w[6] & 1 else "echo" if w[6] & 2 else "plain", body=w[7:])


def parse_access(w: bytes):
    n, at, names = w[7], 8, []
    for _ in range(n):
        names.append(w[at + 1:at + 1 + w[at]].decode())
        at += 1 + w[at]
    return dict(cls=w[1], rev=int.from_bytes(w[2:6], "little"), standing=STANDING[w[6]], holders=names)


def run_case(lib, case) -> str | None:
    """None if it passes, else what went wrong."""
    lib.s_init()
    now = 0
    last = None
    ended = ""
    for line in case["script"]:
        w = line.split()
        op = w[0]

        def fail(msg):
            return f"{line!r}: {msg}"

        if op == "rule":
            lib.s_rule(CLASSES[w[1]], MODES[w[2]], int(w[3]), int(w[4]))
        elif op == "onerule":
            lib.s_onerule(1 if w[1] == "on" else 0)
        elif op == "all":
            lib.s_all(MODES[w[1]], int(w[2]), int(w[3]))
        elif op == "stopfrom":
            lib.s_stopfrom(1 if w[1] == "on" else 0)
        elif op == "yields":
            lib.s_yields(1 if w[1] == "on" else 0)
        elif op == "at":
            now = int(w[1])
        elif op in ("cmd", "stop", "channelcmd", "channelstop"):
            last = VERDICT[lib.s_cmd(w[1].encode(), CLASSES[w[2]], 1 if op in ("stop", "channelstop") else 0, 1 if op in ("channelcmd", "channelstop") else 0, now)]
        elif op == "watch":
            cl = [CLASSES[n] for n in w[2:]]
            lib.s_arb_watch(w[1].encode(), buf(bytes(cl)), len(cl), now)
        elif op == "unwatch":
            lib.s_arb_unwatch(w[1].encode(), now)
        elif op == "wearerstop":
            lib.s_wearerstop()
        elif op == "allow":
            lib.s_allow()
        elif op == "remove":
            lib.s_remove(w[1].encode())
        elif op == "mirror":
            out = ctypes.create_string_buffer(256)
            lib.s_mirror(w[1].encode(), now, out)
            ended = out.value.decode()
        elif op == "expect":
            if last != w[1]:
                return fail(f"got {last}")
        elif op == "holders":
            out = ctypes.create_string_buffer(256)
            lib.s_holders(CLASSES[w[1]], now, out)
            if out.value.decode() != w[2]:
                return fail(f"got {out.value.decode()}")
        elif op == "local":
            out = ctypes.create_string_buffer(256)
            lib.s_local(out)
            if out.value.decode() != w[1]:
                return fail(f"got {out.value.decode()}")
        elif op == "evicted":
            if (ended or "-") != w[1]:
                return fail(f"got {ended or '-'}")
        elif op == "standing":
            got = STANDING[lib.s_standing(w[1].encode(), CLASSES[w[2]], now)]
            if got != w[3]:
                return fail(f"got {got}")
        # ----- the host -----
        elif op == "hostwatch":
            spec = [] if w[2] == "-" else [p.split("=") for p in w[2].split(",")]
            cl = [CLASSES[p[0]] for p in spec]
            have = [int(p[1]) if len(p) > 1 else 0 for p in spec]
            allowed = answers = ALL
            for extra in w[3:]:
                if extra.startswith("allowed="):
                    allowed = [CLASSES[n] for n in extra[8:].split(",") if n]
                elif extra.startswith("answers="):
                    answers = [CLASSES[n] for n in extra[8:].split(",") if n]
            lib.s_host_watch(w[1].encode(), buf(bytes(cl)), (ctypes.c_uint32 * max(len(have), 1))(*have), len(cl),
                             buf(bytes(allowed)), len(allowed), buf(bytes(answers)), len(answers), now)
        elif op in ("record", "apply"):
            body = unhex(w[2])
            who = w[4].encode() if len(w) > 4 and w[3] == "from" else None
            (lib.s_record if op == "record" else lib.s_apply)(CLASSES[w[1]], buf(body), len(body), who, now)
        elif op == "tick":
            lib.s_tick(now)
        elif op == "clear":
            lib.s_clear_sent()
        elif op == "nosent":
            if sent_list(lib):
                return fail(f"{len(sent_list(lib))} sent")
        elif op == "state":
            got = [parse_state(s.what) for s in sent_list(lib) if s.who == w[1] and s.what[0] == 0x59
                   and s.what[1] == CLASSES[w[2]]]
            if not got:
                return fail("no state sent")
            g = got[-1]
            if (w[3] != "*" and g["rev"] != int(w[3])) or g["kind"] != w[4] or hexs(g["body"]) != w[5]:
                return fail(f"got rev {g['rev']} {g['kind']} {hexs(g['body'])}")
        elif op == "statecount":
            n = len([1 for s in sent_list(lib) if s.who == w[1] and s.what[0] == 0x59 and s.what[1] == CLASSES[w[2]]])
            if n != int(w[3]):
                return fail(f"got {n}")
        elif op == "access":
            got = [parse_access(s.what) for s in sent_list(lib) if s.who == w[1] and s.what[0] == 0x5A
                   and s.what[1] == CLASSES[w[2]]]
            if not got:
                return fail("no access sent")
            g = got[-1]
            if g["standing"] != w[3] or ",".join(g["holders"] or ["-"]) != w[4]:
                return fail(f"got {g['standing']} {g['holders']}")
        elif op == "noaccess":
            n = len([1 for s in sent_list(lib) if s.who == w[1] and s.what[0] == 0x5A and s.what[1] == CLASSES[w[2]]])
            if n:
                return fail(f"{n} sent")
        elif op == "bytes":
            mine = [s.what for s in sent_list(lib) if s.who == w[1]]
            if not mine or hexs(mine[-1]) != w[2]:
                return fail(f"got {hexs(mine[-1]) if mine else 'nothing'}")
        elif op in ("estimbody", "vibebody"):
            prev, what = unhex(w[1]), unhex(w[2])
            out = (ctypes.c_uint8 * 200)()
            f = lib.s_estim_body if op == "estimbody" else lib.s_vibe_body
            n = f(buf(prev), len(prev), buf(what), len(what), out)
            if hexs(bytes(out[:n])) != w[3]:
                return fail(f"got {hexs(bytes(out[:n]))}")
        else:
            return fail("unknown step")
    return None


def main() -> int:
    failed = total = 0
    with tempfile.TemporaryDirectory() as tmp:
        lib = build(Path(tmp))
        for name in ("share_cases.json", "share_host_cases.json"):
            for case in json.loads((CASES / name).read_text())["cases"]:
                total += 1
                why = run_case(lib, case)
                if why:
                    failed += 1
                    print(f"FAIL {name}: {case['name']}\n     {why}")
    print(f"{total - failed} of {total} cases pass")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
