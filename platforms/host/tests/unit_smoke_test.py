#!/usr/bin/python3
"""Smoke test for the virtual unit: the firmware's core/ built for Linux
(platforms/host), started headless, and spoken to the way the app does, over
its loopback TCP port. It can't tell you the ESP32 build works (the board's HAL is
not here), but it runs the same comm, rules, remote API and UI code.

    cmake -S platforms/host -B build-host && cmake --build build-host -j
    platforms/host/tests/unit_smoke_test.py [--binary build-host/dronelab-unit]

It needs a display for the unit's window: it starts the unit under xvfb-run
(sudo apt install xvfb), or on DISPLAY if there's no xvfb-run. It's a unit of its own (--unit 9), with a
folder of its own for the endpoint file, the settings and the SD card, so it leaves
a unit you're running, and your settings, alone.

Framing, from hal_peer.c and board_protocol.dart: every message follows its
length, 2 bytes little-endian. A request is [0x03][id][flags][piece of
"GET /path\\n"], and its answer the same, in pieces (flags 1 first, 2 last)
of "200\\n" and the JSON.
"""
from __future__ import annotations

import argparse
import base64
import json
import os
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[3]
UNIT = 9
MSG_STATUS, MSG_REQUEST = 0x02, 0x03

RESULTS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = "") -> bool:
    RESULTS.append((name, ok, detail))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f": {detail}" if detail else ""))
    return ok


class Link:
    """One connection to the unit's port: its endpoint file says "PORT TOKEN", and the token goes first."""

    def __init__(self, path: str, timeout: float = 15.0):
        port, token = Path(path).read_text().split()
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.settimeout(timeout)
        self.sock.connect(("127.0.0.1", int(port)))
        self.sock.sendall(token.encode())
        self.buf = b""
        self.next_id = 1
        self.others: list[bytes] = []      # what came that wasn't an answer: status and the like

    def message(self) -> bytes:
        while True:
            if len(self.buf) >= 2:
                n = struct.unpack("<H", self.buf[:2])[0]
                if len(self.buf) >= 2 + n:
                    msg, self.buf = self.buf[2:2 + n], self.buf[2 + n:]
                    return msg
            chunk = self.sock.recv(65536)
            if not chunk:
                raise ConnectionError("the unit closed the link")
            self.buf += chunk

    def send(self, msg: bytes) -> None:
        self.sock.sendall(struct.pack("<H", len(msg)) + msg)

    def request(self, method: str, target: str, body: bytes = b"") -> tuple[int, bytes]:
        """Ask and wait for the whole answer: (status, body)."""
        rid = self.next_id
        self.next_id = self.next_id % 250 + 1
        text = f"{method} {target}\n".encode() + body
        first = True
        pieces = [text[i:i + 150] for i in range(0, len(text), 150)] or [b""]
        for i, piece in enumerate(pieces):
            flags = (1 if i == 0 else 0) | (2 if i == len(pieces) - 1 else 0)
            self.send(bytes([MSG_REQUEST, rid, flags]) + piece)
        answer = b""
        while True:
            msg = self.message()
            if len(msg) >= 3 and msg[0] == MSG_REQUEST and msg[1] == rid:
                if msg[2] & 1 and not first:
                    answer = b""
                first = False
                answer += msg[3:]
                if msg[2] & 2:
                    break
            else:
                self.others.append(msg)
        head, _, rest = answer.partition(b"\n")
        return int(head), rest

    def get_json(self, target: str):
        status, body = self.request("GET", target)
        if status != 200:
            raise RuntimeError(f"GET {target}: {status}")
        return json.loads(body)

    def close(self) -> None:
        self.sock.close()


def start_unit(binary: Path, tmp: Path) -> tuple[subprocess.Popen, str, Path]:
    runtime = tmp / "run"
    runtime.mkdir(mode=0o700)
    home = tmp / "home"
    sdcard = tmp / "sdcard"
    home.mkdir()
    sdcard.mkdir()
    env = dict(os.environ, XDG_RUNTIME_DIR=str(runtime), HOME=str(home),
               XDG_DATA_HOME=str(home / ".local" / "share"), SDL_AUDIODRIVER="dummy")
    cmd = [str(binary), "--unit", str(UNIT), "--sdcard", str(sdcard), "--no-mic", "--no-speaker"]
    # a screen of its own when there's xvfb, so a run here doesn't put a window on yours
    xvfb = shutil.which("xvfb-run")
    if xvfb:
        cmd = [xvfb, "-a", "-s", "-screen 0 1024x768x24"] + cmd
    elif not env.get("DISPLAY"):
        sys.exit("no DISPLAY, and no xvfb-run to make one (sudo apt install xvfb)")
    log = open(tmp / "unit.log", "w")
    # a session of its own, so xvfb-run and the unit under it can be stopped together
    proc = subprocess.Popen(cmd, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    return proc, str(runtime / "dronelab-units" / f"unit-{UNIT}.ep"), tmp / "unit.log"


def stop(proc: subprocess.Popen) -> int | None:
    """Ask it to stop (SIGTERM), and its exit status; a kill if it won't."""
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        return proc.poll()
    try:
        return proc.wait(timeout=15)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
        return None


def screen_pixels(link: Link) -> tuple[int, int, bytes]:
    """The whole screen snapshot, RGB565, from its pieces."""
    first = link.get_json("/api/screen?p=0")
    pieces = [first["d"]]
    for p in range(1, first["n"]):
        pieces.append(link.get_json(f"/api/screen?p={p}")["d"])
    return first["w"], first["h"], b"".join(base64.b64decode(d) for d in pieces)


MSG_HEARD, MSG_COMMAND, MSG_RULES = 0x0F, 0x0B, 0x10
MSG_SHARE, MSG_STOP, MSG_TURNS = 0x21, 0x22, 0x23
ALICE, BOB = b"A" * 32, b"B" * 32
_counter = [1000]


def command(who: str, key: bytes, what: bytes) -> bytes:
    """A command from the server, as the phone passes it on (0x0B): to this unit alone, numbered."""
    _counter[0] += 1
    header = bytes([3]) + key + _counter[0].to_bytes(6, "little") + bytes([2])
    return bytes([MSG_COMMAND, 0x01, len(who)]) + who.encode() + header + what


def rules_doc(off: tuple[int, ...] = ()) -> bytes:
    """Every class open to anyone; Vibe is one turn of 60 s, the rest open; STOP from others on."""
    classes = b"".join(bytes([c, 0 if c in off else 2, 0, 0]) for c in (1, 2, 3, 6))
    rule = lambda mode, secs, n: bytes([mode, secs & 255, secs >> 8, n])      # noqa: E731
    sharing = bytes([2]) + rule(0, 60, 1) + b"".join(
        bytes([c]) + (rule(2, 60, 1) if c == 2 else rule(0, 60, 1)) for c in (2, 3, 1, 6))
    sections = [(1, classes), (5, sharing)]
    return bytes([1, len(sections)]) + b"".join(bytes([i]) + len(b).to_bytes(2, "little") + b for i, b in sections)


def drain(link: Link, seconds: float = 0.4) -> list[bytes]:
    """Everything the unit says for a little while."""
    got, end = [], time.time() + seconds
    link.sock.settimeout(0.1)
    try:
        while time.time() < end:
            try:
                got.append(link.message())
            except socket.timeout:
                pass
    finally:
        link.sock.settimeout(15.0)
    return got


def turns_scenario(link: Link) -> None:
    """Taking turns, as the app drives them: the wearer's rules, a sender's watch relayed by the phone, commands
    from two senders, and the wearer's STOP."""
    doc = rules_doc()
    link.send(bytes([MSG_RULES, 3]) + doc)
    drain(link, 0.3)

    # alice watches Vibe: she is told what it's doing, and that nobody holds a turn
    link.send(command("alice", ALICE, bytes([0x58, 1, 2, 0, 0, 0, 0])))
    told = drain(link)
    shares = [m for m in told if m[0] == MSG_SHARE and m[1:33] == ALICE]
    state = [m[33:] for m in shares if m[33] == 0x59]
    access = [m[33:] for m in shares if m[33] == 0x5A]
    check("a sender's watch is answered with the state, a snapshot",
          len(state) == 1 and state[0][1] == 2 and state[0][6] & 1, f"{[m.hex() for m in state]}")
    check("and with who may send: free, nobody holds",
          len(access) == 1 and access[0][6] == 2 and access[0][7] == 0, f"{[m.hex() for m in access]}")

    def heard_done(msgs: list[bytes]) -> list[bool]:
        return [bool(m[1] & 0x02) for m in msgs if m[0] == MSG_HEARD]

    vibe_set = bytes([0x41, 1, 5, 100, 0, 0, 0])
    link.send(command("alice", ALICE, vibe_set))
    first = drain(link, 1.2)
    check("a Vibe command from the first sender is done", heard_done(first) == [True], "")
    check("the phone is told a toy is set to do something", any(m[0] == MSG_STOP and m[1] & 2 for m in first),
          f"{[m.hex() for m in first if m[0] == MSG_STOP]}")
    link.send(command("bob", BOB, vibe_set))
    check("one from a second sender, while the first holds a turn, is not", heard_done(drain(link)) == [False], "")
    link.send(command("bob", BOB, bytes([0x40])))
    check("a STOP from the second sender is done: it takes nothing", heard_done(drain(link)) == [True], "")
    link.send(command("bob", BOB, bytes([0x58, 1, 2, 0, 0, 0, 0])))
    told = drain(link)
    access = [m[33:] for m in told if m[0] == MSG_SHARE and m[1:33] == BOB and m[33] == 0x5A]
    check("the second sender's watch says they're locked out, and by whom",
          len(access) == 1 and access[0][6] == 3 and b"alice" in access[0], f"{[m.hex() for m in access]}")

    # ending a sender's turn from the phone's command log
    link.send(bytes([MSG_STOP, 3]) + ALICE)
    drain(link, 0.2)
    link.send(command("bob", BOB, vibe_set))
    check("ending the first sender's turn lets the second take it", heard_done(drain(link)) == [True], "")

    # the wearer's STOP on the phone: every turn ends, and commands stay out until allowed
    link.send(bytes([MSG_STOP, 1, 1]))
    told = drain(link)
    check("the wearer's STOP is told back as on", bytes([MSG_STOP, 1]) in told, f"{[m.hex() for m in told][:6]}")
    link.send(command("alice", ALICE, vibe_set))
    check("a command is ignored while it's on", heard_done(drain(link)) == [False], "")
    link.send(command("bob", BOB, bytes([0x40])))
    check("a STOP is still done", heard_done(drain(link)) == [True], "")
    link.send(bytes([MSG_STOP, 2]))
    told = drain(link)
    check("allowing is told back as off", bytes([MSG_STOP, 0]) in told, "")
    link.send(command("bob", BOB, vibe_set))
    check("and the turns start over: the second sender may take it", heard_done(drain(link)) == [True], "")

    # one rule for all: who holds turns is told to the phone, and the phone's holders count here
    link.send(bytes([MSG_TURNS, 3, 0]))
    drain(link, 0.2)
    sharing = bytes([3]) + bytes([2, 60, 0, 1]) + b"".join(bytes([c, 0, 60, 0, 1]) for c in (2, 3, 1, 6))
    one_rule = bytes([1, 2]) + b"".join(bytes([i]) + len(b).to_bytes(2, "little") + b for i, b in
                                       [(1, b"".join(bytes([c, 2, 0, 0]) for c in (1, 2, 3, 6))), (5, sharing)])
    link.send(bytes([MSG_RULES, 3]) + one_rule)
    drain(link, 0.2)
    link.send(bytes([MSG_TURNS, 3, 1]) + ALICE + bytes([5]) + b"alice")      # alice holds E-stim on the phone
    drain(link, 0.2)
    link.send(command("bob", BOB, vibe_set))
    check("with one rule for all, a turn held on the phone locks the others out here",
          heard_done(drain(link)) == [False], "")
    link.send(command("alice", ALICE, vibe_set))
    told = drain(link, 1.2)
    check("and the one who holds it may send here too", heard_done(told) == [True], "")
    holders = [m for m in told if m[0] == MSG_TURNS]
    check("who holds a turn here is told to the phone", any(ALICE in m for m in holders), f"{len(holders)} messages")

    # a class the wearer doesn't allow is told to the sender as denied; E-stim isn't the unit's to answer for
    link.send(bytes([MSG_RULES, 3]) + rules_doc(off=(6, 3)))
    drain(link, 0.3)
    link.send(command("alice", ALICE, bytes([0x58, 3, 6, 0, 0, 0, 0, 3, 0, 0, 0, 0, 2, 0, 0, 0, 0])))
    told = drain(link, 1.5)      # a push to a watcher is held to about one a second
    access = {m[34]: m[33:] for m in told if m[0] == MSG_SHARE and m[1:33] == ALICE and m[33] == 0x5A}
    check("a sender is told a class isn't allowed them yet", 6 in access and access[6][6] == 5, f"{access}")
    check("and the unit says nothing of E-stim, which is the phone's", 3 not in access, f"{list(access)}")
    check("while the class they may have is watched as usual", 2 in access and access[2][6] != 5, f"{access.get(2)}")


def scenario(link: Link, sock_path: str, proc: subprocess.Popen) -> None:
    status, body = link.request("GET", "/version")
    version = json.loads(body) if status == 200 else {}
    check("/version answers, with the firmware and the comm version",
          status == 200 and isinstance(version.get("firmware"), str) and isinstance(version.get("comm"), int),
          f"{status} {version}")

    info = link.get_json("/api/info")
    check("/api/info: the same firmware as /version, and its patterns",
          info.get("firmware") == version.get("firmware") and len(info.get("patterns", [])) > 0,
          f"{info.get('firmware')}, {len(info.get('patterns', []))} patterns")

    for path in ("/api/state", "/api/about", "/api/rules", "/api/comm", "/api/storage", "/api/hotspot",
                 "/api/tracks", "/api/chime"):
        try:
            doc = link.get_json(path)
            check(f"{path} answers with JSON", isinstance(doc, (dict, list)), type(doc).__name__)
        except Exception as e:      # noqa: BLE001: whatever went wrong is the failure
            check(f"{path} answers with JSON", False, str(e))

    status, _ = link.request("GET", "/api/no-such-thing")
    check("an unknown path is a 404", status == 404, str(status))

    rules = link.get_json("/api/rules")
    again = link.get_json("/api/rules")
    check("the rules read back the same twice", rules == again, "")

    w, h, px = screen_pixels(link)
    distinct = len(set(px[i:i + 2] for i in range(0, len(px), 2 * 7)))
    check("the screen snapshot is the whole screen, and isn't blank",
          w > 0 and h > 0 and len(px) == w * h * 2 and distinct > 8, f"{w}x{h}, {distinct} colours sampled")

    check("the unit sent status messages to the app",
          any(m and m[0] == MSG_STATUS for m in link.others), f"{len(link.others)} other messages")

    turns_scenario(link)

    check("it's still running after all that", proc.poll() is None, "")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--binary", default=str(REPO / "build-host" / "dronelab-unit"))
    ap.add_argument("--keep-log", action="store_true", help="print the unit's own log even when everything passed")
    args = ap.parse_args()
    binary = Path(args.binary)
    if not binary.exists():
        sys.exit(f"{binary} isn't built: cmake -S platforms/host -B build-host && cmake --build build-host -j")

    tmp = Path(tempfile.mkdtemp(prefix="dronelab-unit-smoke-"))
    proc = None
    link = None
    log = tmp / "unit.log"
    try:
        proc, sock_path, log = start_unit(binary, tmp)
        deadline = time.time() + 40
        while time.time() < deadline and not os.path.exists(sock_path) and proc.poll() is None:
            time.sleep(0.2)
        if not check("it starts and listens on its port", os.path.exists(sock_path), sock_path):
            return report(log, True)
        link = Link(sock_path)
        scenario(link, sock_path, proc)
        link.close()
        link = None
        code = stop(proc)
        proc = None
        check("it stops when told to, and takes its endpoint file away", code is not None and not os.path.exists(sock_path),
              f"exit {code}")
    except Exception as e:      # noqa: BLE001
        check("the test ran to the end", False, f"{type(e).__name__}: {e}")
    finally:
        if link:
            link.close()
        if proc is not None:
            stop(proc)
    failed = any(not ok for _, ok, _ in RESULTS)
    code = report(log, failed or args.keep_log)
    shutil.rmtree(tmp, ignore_errors=True)
    return code


def report(log: Path, show_log: bool) -> int:
    failed = sum(1 for _, ok, _ in RESULTS if not ok)
    if show_log and log.exists():
        print("---- the unit's log, its last 80 lines ----")
        print("\n".join(log.read_text(errors="replace").splitlines()[-80:]))
        print("---- end of the unit's log ----")
    print(f"\n{len(RESULTS) - failed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
