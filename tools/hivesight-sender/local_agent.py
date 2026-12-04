#!/usr/bin/env python3
"""A local chat model that drives HiveSight: a small CLI between Ollama and the MCP servers.

    local_agent.py                       chat (type /help)
    local_agent.py -p "make a 2 minute calm recording"     one request, then exit

It speaks to an Ollama server (any host, set in the config or OLLAMA_HOST) and
starts the stdio MCP servers named in the config (the authoring server, and the
live Guide one) as child processes, so the model gets the same tools any MCP
client gets, with the same limits: a refused cue or a bad argument goes back to the
model as the tool's error text.

Planning is optional: /plan before a request makes the model plan only (look things up, write the scenes) until you say
"go"; /build drops it; "plan_first": true in the config always plans; --plan does it for -p.

Sessions are saved after every step in ~/.local/state/hivesight-local-agent/sessions. `--resume` (latest), `--resume ID`
or `--resume DRAFT` carries one on after a restart (for a draft with no saved conversation it starts a new one that
continues the draft). Every request ends with a summary: why it stopped, what the draft looks like now, and how to
go on. Steps print as one line each; Ctrl-O while a request runs shows them in full, /log N afterwards.

Keys (with prompt_toolkit installed, as in the conda python; otherwise plain readline):
Enter sends; Ctrl-J, or a backslash then Enter, makes a newline; a paste keeps its lines; Ctrl-C drops what
you typed (or interrupts a running request); Ctrl-D leaves. Slash commands: /status /log /resume /clear /model /tools /help /quit.

Config: ~/.config/hivesight-author/local-agent.json (outside the repo, since it
holds addresses and tokens), for example

    {
      "ollama": "http://HOST:11434",
      "model": "qwen3:30b-a3b-instruct-2507-q4_K_M",
      "num_ctx": 32768,
      "servers": {
        "author": {"command": ["/usr/bin/python3", "/path/to/hivesight_author_mcp.py"],
                   "env": {"HIVESIGHT_TTS": "HOST:10200"}},
        "live":   {"command": ["/usr/bin/python3", "/path/to/hivesight_mcp.py"],
                   "env": {"HIVESIGHT_TOKEN": "hs_..."}, "enabled": false}
      }
    }

Servers with "enabled": false are skipped unless named with --servers. The model's system prompt includes each server's instructions and its
`reference` tool's output. The model
cannot see pictures (preview and look_at_media images are replaced by a note).
"""
import argparse
import json
import os
import re
import select
import subprocess
import sys
import threading
import time
import types
import urllib.error
import urllib.request

try:
    import readline  # noqa: F401  (line editing and history for input())
except ImportError:
    pass

CONFIG = os.path.expanduser("~/.config/hivesight-author/local-agent.json")
MAX_RESULT = 12000          # characters of one tool result kept in the conversation
MAX_STEPS = 60              # tool rounds for one request

SYSTEM = """You are an assistant that makes and runs HiveSight sessions through tools. HiveSight is an immersive \
3D video, sound and toy experience that the user designs and has consented to; you build it for them.

Rules of work:
- The server's reference (cue types, every setting with its range, what the server allows) is included below. \
Follow it exactly; do not guess names, fields or ranges.
- A good recording: start state, a picture (fx.fade ramped in from black), words timed to the speech's timings, \
sound under it, effects and toys only if asked, then fx.fade back to 0 and an `end` cue. Make speech and assets \
first, so you know their real lengths, then place cues at those times.
- Work in small steps. Add a few events, validate, then continue. Call `validate` and `preview` before you save, and \
fix every problem they report.
- For a live session, call get_status first, change things a little at a time, and use ramps for smooth moves. Never \
stack cues faster than the session can show them.
- Add cues in small batches (2-3 per add_events call, one scene at a time), so one bad cue does not block the rest and the error names the cue to fix.
- Words that are typed out use `typing: true` (a flag), never a `mode` of typing.
- Do not call preview or state_at after every scene: you cannot see the picture, and each call costs context. Check once at \
the end (validate, then one preview).
- Only use cue types the user's request needs. Do not add video, audio_ctl, audio_stop or effect cues unless asked: a `picture` \
cue starts a video, an `audio` cue starts a sound, and fx.fade handles fades.
- When a tool returns an error, read it, change your call and try again. Do not repeat the same call unchanged.
- Long generators run as background jobs: start them, then use job_status instead of waiting in a loop.
- You cannot see pictures. Judge visuals from the numbers, the preview notes and describe_media.
- Reply briefly. Say what you did and where the result was saved."""


class Mcp:
    """One stdio MCP server (newline-delimited JSON-RPC) as a child process."""

    def __init__(self, name: str, command: list[str], env: dict[str, str]):
        self.name = name
        self.proc = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                     text=True, env={**os.environ, **env}, bufsize=1,
                                     start_new_session=True)      # so Ctrl-C at the terminal does not reach it
        self.next_id = 1
        self.lock = threading.Lock()
        init = self.request("initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                                    "clientInfo": {"name": "hivesight-local-agent", "version": "1"}})
        self.instructions = init.get("instructions", "")
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})

    def _send(self, msg: dict) -> None:
        self.proc.stdin.write(json.dumps(msg) + "\n")
        self.proc.stdin.flush()

    def request(self, method: str, params: dict | None = None) -> dict:
        with self.lock:
            mid = self.next_id
            self.next_id += 1
            self._send({"jsonrpc": "2.0", "id": mid, "method": method, "params": params or {}})
            while True:
                line = self.proc.stdout.readline()
                if not line:
                    raise RuntimeError(f"MCP server {self.name} exited")
                try:
                    reply = json.loads(line)
                except ValueError:
                    continue
                if reply.get("id") != mid:
                    continue
                if "error" in reply:
                    raise RuntimeError(f"{self.name}: {reply['error'].get('message')}")
                return reply["result"]

    def tools(self) -> list[dict]:
        return self.request("tools/list")["tools"]

    def call(self, tool: str, args: dict) -> str:
        res = self.request("tools/call", {"name": tool, "arguments": args})
        parts = []
        for c in res.get("content", []):
            if c.get("type") == "text":
                parts.append(c["text"])
            else:
                parts.append(f"[{c.get('type', 'binary')} omitted: you cannot see pictures]")
        text = "\n".join(parts)
        if len(text) > MAX_RESULT:
            text = text[:MAX_RESULT] + f"\n[cut: {len(text) - MAX_RESULT} more characters]"
        return ("ERROR: " if res.get("isError") else "") + text

    def close(self) -> None:
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=3)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()


def load_config(path: str) -> dict:
    try:
        with open(path) as f:
            return json.load(f)
    except FileNotFoundError:
        sys.exit(f"local_agent: no config at {path}; see the top of this file for the format")


TTY = sys.stderr.isatty()


def style(code: str, text: str) -> str:
    return f"\033[{code}m{text}\033[0m" if TTY else text


class Working:
    """Shows 'thinking... 12s' on the terminal while the model works, so a long wait does not look like a hang."""

    def __init__(self, label: str = "thinking"):
        self.label, self.stop, self.th = label, threading.Event(), None

    def __enter__(self):
        if TTY:
            t0 = time.monotonic()

            def run():
                while not self.stop.wait(0.25):
                    sys.stderr.write(f"\r{style('2', f'  {self.label}... {time.monotonic() - t0:.0f}s  (Ctrl-C to interrupt)')}\033[K")
                    sys.stderr.flush()
            self.th = threading.Thread(target=run, daemon=True)
            self.th.start()
        return self

    def done(self) -> None:
        """Stop the status line (safe to call twice)."""
        if self.th:
            self.stop.set()
            self.th.join()
            self.th = None
            sys.stderr.write("\r\033[K")
            sys.stderr.flush()

    def __exit__(self, *exc):
        self.done()


# ---------------------------------------------------------------- the input box
HISTORY = os.path.expanduser("~/.local/state/hivesight-local-agent/history")


def make_reader():
    """A function that reads one request. prompt_toolkit if there is one (Enter sends, Ctrl-J or `\\` + Enter makes a
    newline, pastes keep their lines, wrapped lines edit properly, history); otherwise plain readline."""
    if sys.stdin.isatty():
        try:
            from prompt_toolkit import PromptSession
            from prompt_toolkit.history import FileHistory
            from prompt_toolkit.key_binding import KeyBindings
        except ImportError:
            PromptSession = None
        if PromptSession:
            os.makedirs(os.path.dirname(HISTORY), exist_ok=True)
            kb = KeyBindings()

            @kb.add("enter")
            def _send(event):
                buf = event.current_buffer
                if buf.document.current_line_before_cursor.endswith("\\"):      # backslash + Enter: a newline
                    buf.delete_before_cursor(1)
                    buf.insert_text("\n")
                else:
                    buf.validate_and_handle()

            @kb.add("c-j")
            @kb.add("escape", "enter")
            def _newline(event):
                event.current_buffer.insert_text("\n")

            session = PromptSession(history=FileHistory(HISTORY), multiline=True, key_bindings=kb,
                                    prompt_continuation=lambda width, line, wrap: " " * width)
            return lambda: session.prompt("> ").strip()

    def plain() -> str:
        lines = [input("> ")]
        while True:
            if lines[-1].endswith("\\"):
                lines[-1] = lines[-1][:-1]
                lines.append(input("... "))
            elif select.select([sys.stdin], [], [], 0.05)[0]:
                more = sys.stdin.readline()
                if not more:
                    break
                lines.append(more.rstrip("\n"))
            else:
                break
        return "\n".join(lines).strip()
    return plain


# ---------------------------------------------------------------- sessions
STATE_DIR = os.path.expanduser("~/.local/state/hivesight-local-agent")
SESSIONS = os.path.join(STATE_DIR, "sessions")
READ_ONLY = {"validate", "preview", "state_at", "list_drafts", "list_library", "list_voices", "list_effects",
             "list_events", "list_generators", "reference", "describe_media", "look_at_media", "job_status", "save"}


# what the model may use while it is only planning: look-ups, nothing that makes or changes a draft
PLAN_TOOLS = {"reference", "list_library", "describe_media", "look_at_media", "list_voices", "list_effects",
              "list_events", "list_generators", "list_drafts", "job_status"}
APPROVE = {"go", "yes", "y", "ok", "okay", "approved", "approve", "build", "yep", "yeah", "sure", "proceed"}
FILLER = {"go", "ahead", "it", "please", "now", "build", "and", "do", "that", "this", "yes", "ok", "okay", "thanks", "the", "plan", "looks", "good", "great"}

PLAN_ASK = """PLANNING STEP. Do not build anything yet and do not call tools that make or change a draft. You may look things up \
(list_library, describe_media, list_voices, list_generators). Then reply with a plan I can read in under a minute:
- the total length and a one-line idea of the whole piece;
- numbered scenes with start-end seconds: the picture (a library file by name, or what to generate and with which \
generator), the words, the sound or voice, effects or camera moves;
- the assets that do not exist yet, and how each will be made;
- anything you are unsure about, as a question.
Keep it under 40 lines. End with: "Shall I build this?" and stop."""

PLAN_REVISE = "PLANNING STEP (still planning; build nothing). Revise the plan as asked, show the whole new plan, and end with \"Shall I build this?\"."


def approval(line: str) -> str | None:
    """None if the line is not a go-ahead; otherwise the changes that came after the go-ahead ('' if none)."""
    parts = line.strip().split(None, 1)
    if not parts or parts[0].lower().strip(",.!:;") not in APPROVE:
        return None
    rest = parts[1] if len(parts) > 1 else ""
    words = rest.lower().replace(",", " ").replace("!", " ").replace(".", " ").split()
    if all(w in FILLER for w in words):
        return ""
    return rest.lstrip(",.:; ")


class Session:
    """A conversation plus the steps it took, kept on disk after every step so a restart can carry on."""

    def __init__(self, model: str, system: str):
        self.id = time.strftime("%Y%m%d-%H%M%S")
        self.model, self.title, self.draft = model, "", None
        self.saved: str | None = None       # the last successful save, as text
        self.dirty = False                  # the draft has changed since it was last saved
        self.steps: list[dict] = []
        self.used = 0                       # tokens in the last model turn (prompt + answer)
        self.phase = "build"                # "plan": the model may only look things up and write a plan for approval
        self.note: str | None = None        # said to the model with the next request
        self.messages: list[dict] = [{"role": "system", "content": system}]

    @property
    def path(self) -> str:
        return os.path.join(SESSIONS, self.id + ".json")

    def save(self) -> None:
        os.makedirs(SESSIONS, exist_ok=True)
        body = {"id": self.id, "model": self.model, "title": self.title, "draft": self.draft, "saved": self.saved,
                "dirty": self.dirty, "phase": self.phase, "steps": self.steps, "used": self.used, "updated": time.time(),
                "messages": self.messages[1:]}
        tmp = self.path + ".part"
        with open(tmp, "w") as f:
            json.dump(body, f)
        os.replace(tmp, self.path)

    @staticmethod
    def load(path: str, system: str) -> "Session":
        with open(path) as f:
            d = json.load(f)
        x = Session(d.get("model", ""), system)
        x.id, x.title, x.draft, x.saved = d["id"], d.get("title", ""), d.get("draft"), d.get("saved")
        x.dirty, x.steps, x.used = d.get("dirty", False), d.get("steps", []), d.get("used", 0)
        x.phase = d.get("phase", "build")
        x.messages += d.get("messages", [])
        return x

    @staticmethod
    def recent(n: int = 8) -> list[dict]:
        out = []
        try:
            names = sorted(os.listdir(SESSIONS), reverse=True)
        except OSError:
            return out
        for f in names:
            if not f.endswith(".json"):
                continue
            try:
                with open(os.path.join(SESSIONS, f)) as fh:
                    d = json.load(fh)
            except (OSError, ValueError):
                continue
            out.append({k: d.get(k) for k in ("id", "title", "draft", "dirty", "saved", "updated")} | {"steps": len(d.get("steps", []))})
            if len(out) >= n:
                break
        return out


def find_session(what: str, system: str) -> "Session | None":
    """'last', a session id (or its start), or a draft name (the newest session that worked on it)."""
    recent = Session.recent(200)
    for r in recent:
        if what == "last" or r["id"].startswith(what) or (r["draft"] and r["draft"] == what):
            return Session.load(os.path.join(SESSIONS, r["id"] + ".json"), system)
    return None


# ---------------------------------------------------------------- reporting
def summarise(out: str, width: int = 110) -> str:
    """One short line about a tool result."""
    if out.startswith("ERROR"):
        return out[:width].replace("\n", " ")
    if "\nLEFT OUT" in out:
        head, _, tail = out.partition("\nLEFT OUT")
        left = tail.count("\n- ")
        return f"{summarise(head, width - 20)} · {left} left out"
    try:
        d = json.loads(out)
    except ValueError:
        d = None
    if isinstance(d, list):
        first = d[0] if d else None
        name = first.get("draft") or first.get("name") if isinstance(first, dict) else None
        return f"{len(d)} items" + (f", first {name}" if name else "")
    if isinstance(d, dict):
        bits = []
        for k in ("added", "removed", "draft", "file", "name", "cues", "length_s", "duration_s", "saved", "path", "t"):
            v = d.get(k)
            if isinstance(v, (str, int, float)) and not isinstance(v, bool) and len(str(v)) < 50:
                bits.append(f"{k} {v}")
        for k in ("errors", "warnings"):
            if isinstance(d.get(k), list) and d[k]:
                bits.append(f"{len(d[k])} {k}")
        if bits:
            return ", ".join(bits[:5])[:width]
    if isinstance(d, dict) and d:
        return "{" + ", ".join(list(d)[:6]) + "}"
    first = next((ln.strip() for ln in out.splitlines() if ln.strip() and ln.strip() not in ("{", "}", "[", "]")), "")
    return first[:width]


def step_line(st: dict) -> str:
    mark = style("32", "✓") if st["ok"] else style("31", "✗")
    return f"{st['n']:>4} {mark} {style('1', st['tool'].ljust(14))} {style('2', summarise(st['out']))}"


def brief(args: dict, width: int = 110) -> str:
    """arg=value, ... in one short line."""
    parts = []
    for k, v in args.items():
        t = json.dumps(v, ensure_ascii=False)
        parts.append(f"{k}={t if len(t) <= 40 else t[:37] + '...'}")
    t = ", ".join(parts)
    return t if len(t) <= width else t[:width - 3] + "..."


def draft_facts(env, sess: Session) -> str | None:
    """What the draft looks like now (asks the server to validate it)."""
    if not sess.draft or "validate" not in env.routes:
        return None
    server, real = env.routes["validate"]
    try:
        d = json.loads(server.call(real, {"draft": sess.draft}))
    except (RuntimeError, ValueError):
        return None
    if not isinstance(d, dict) or "cues" not in d:
        return None
    errs = len(d.get("errors") or [])
    state = ("saved" if sess.saved and not sess.dirty else "NOT saved" if sess.dirty else "not saved yet")
    return (f"draft {sess.draft}: {d['cues']} cues, reaches {d.get('length_s', 0):g} s, "
            f"{errs} error{'s' if errs != 1 else ''}, {state}")


def status_lines(env, sess: Session) -> list[str]:
    errs = sum(1 for x in sess.steps if not x["ok"])
    pct = f", context {100 * sess.used // env.num_ctx}% full" if sess.used else ""
    out = [f"session {sess.id} · step {len(sess.steps)} · {errs} failed{pct}"]
    f = draft_facts(env, sess)
    if f:
        out.insert(0, f)
    return out


def footer(env, sess: Session, reason: str, detail: str = "") -> None:
    head = {"done": "done", "interrupted": "interrupted",
            "repeat": f"stopped: the model repeated {detail} 5 times with the same result",
            "steps": f"stopped: {MAX_STEPS} tool rounds in one request",
            "error": f"stopped: {detail}"}[reason]
    if reason == "done" and sess.phase == "plan":
        print(style("1", "─ plan ready: nothing has been built yet"), file=sys.stderr)
        print(style("2", "  reply with changes to revise it, or say \"go\" (add changes after it if you like) to build it"),
              file=sys.stderr)
        return
    print(style("1" if reason == "done" else "33", f"─ {head}"), file=sys.stderr)
    for ln in status_lines(env, sess):
        print(style("2", f"  {ln}"), file=sys.stderr)
    if reason in ("repeat", "error") and sess.steps and not sess.steps[-1]["ok"]:
        print(style("2", f"  blocked on: {summarise(sess.steps[-1]['out'], 170)}"), file=sys.stderr)
    if reason != "done":
        print(style("2", f"  to go on: say \"continue\" here (or tell it what to change), or later: "
                         f"local_agent.py --resume {sess.id}"), file=sys.stderr)
    elif sess.dirty:
        print(style("2", "  the draft has changes that are not saved: ask it to save"), file=sys.stderr)
    if sess.used > 0.9 * env.num_ctx:
        print(style("33", "  context is nearly full: older results are shortened; /clear after saving, then --resume the draft"),
              file=sys.stderr)


def recap(env, sess: Session) -> None:
    print(style("1", f"resumed {sess.id}") + style("2", f"  {sess.title[:90]!r}"), file=sys.stderr)
    for st in sess.steps[-5:]:
        print(step_line(st), file=sys.stderr)
    for ln in status_lines(env, sess):
        print(style("2", f"  {ln}"), file=sys.stderr)


def show_log(sess: Session, arg: str) -> None:
    """/log: every step as one line; /log N: step N in full; /log errors: the failed ones."""
    if arg.strip().isdigit():
        n = int(arg)
        st = next((x for x in sess.steps if x["n"] == n), None)
        if not st:
            print(style("31", f"no step {n}"), file=sys.stderr)
            return
        print(step_line(st), file=sys.stderr)
        print(style("2", "  call: ") + json.dumps(st["args"], ensure_ascii=False, indent=2), file=sys.stderr)
        print(style("2", "  result:"), file=sys.stderr)
        print(st["out"], file=sys.stderr)
        return
    rows = [x for x in sess.steps if not (arg.strip() == "errors" and x["ok"])]
    for st in rows[-60:]:
        print(step_line(st), file=sys.stderr)
    if len(rows) > 60:
        print(style("2", f"  (+{len(rows) - 60} earlier; /log N shows one in full)"), file=sys.stderr)
    elif rows:
        print(style("2", "  /log N shows step N in full"), file=sys.stderr)
    else:
        print(style("2", "  no steps yet"), file=sys.stderr)


class Keys:
    """While a request runs, Ctrl-O switches between one line per step and the full call and result."""

    def __init__(self, env):
        self.env, self.th, self.stop = env, None, threading.Event()

    def __enter__(self):
        if sys.stdin.isatty() and TTY:
            import termios
            import tty
            self.fd = sys.stdin.fileno()
            self.old = termios.tcgetattr(self.fd)
            tty.setcbreak(self.fd)

            def run():
                while not self.stop.is_set():
                    if select.select([self.fd], [], [], 0.2)[0]:
                        if b"\x0f" in os.read(self.fd, 64):
                            self.env.expanded = not self.env.expanded
                            sys.stderr.write("\r\033[K" + style("2", "  [steps: " + ("full" if self.env.expanded else "one line each") + "]") + "\n")
                            sys.stderr.flush()
            self.th = threading.Thread(target=run, daemon=True)
            self.th.start()
            print(style("2", "  (Ctrl-O shows each step in full · /log N later)"), file=sys.stderr)
        return self

    def __exit__(self, *exc):
        if self.th:
            import termios
            self.stop.set()
            self.th.join()
            termios.tcsetattr(self.fd, termios.TCSADRAIN, self.old)


# ---------------------------------------------------------------- the model
def chat(env, messages: list[dict], tools: list[dict]) -> tuple[dict, int]:
    """One model turn, streamed: the words appear as they are made. Returns the message and the tokens used."""
    body = {"model": env.model, "messages": messages, "tools": tools, "stream": True,
            "options": {"num_ctx": env.num_ctx, "temperature": 0.6, "num_predict": 6000}}
    req = urllib.request.Request(env.host.rstrip("/") + "/api/chat", json.dumps(body).encode(),
                                 {"Content-Type": "application/json"})
    text: list[str] = []
    calls: list[dict] = []
    used = 0
    spin = Working().__enter__()
    try:
        with urllib.request.urlopen(req, timeout=900) as r:
            for line in r:
                if not line.strip():
                    continue
                d = json.loads(line)
                if d.get("error"):
                    raise RuntimeError(f"Ollama: {d['error']}")
                m = d.get("message") or {}
                if m.get("content"):
                    spin.done()
                    sys.stdout.write(m["content"])
                    sys.stdout.flush()
                    text.append(m["content"])
                calls += m.get("tool_calls") or []
                if d.get("done"):
                    used = int(d.get("prompt_eval_count") or 0) + int(d.get("eval_count") or 0)
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"Ollama {e.code}: {e.read().decode(errors='replace')[:300]}")
    except OSError as e:
        raise RuntimeError(f"cannot reach Ollama at {env.host}: {e}")
    finally:
        spin.done()
    content = "".join(text)
    if content and not content.endswith("\n"):
        print()
    return {"role": "assistant", "content": content, **({"tool_calls": calls} if calls else {})}, used


def shrink(messages: list[dict], keep: int = 8) -> int:
    """Shorten old tool results (the model keeps the gist, the window gets room). Returns how many."""
    n = 0
    for m in messages[1:-keep]:
        if m.get("role") == "tool" and len(m["content"]) > 400:
            m["content"] = m["content"][:300] + "\n[older result shortened to save context]"
            n += 1
    return n


def track(sess: Session, name: str, args: dict, out: str) -> None:
    ok = not out.startswith("ERROR")
    if isinstance(args.get("draft"), str):
        sess.draft = args["draft"]
    if name == "new_draft" and ok and isinstance(args.get("name"), str):
        sess.draft = args["name"]
    if ok and name == "save":
        sess.saved, sess.dirty = summarise(out), False
    elif ok and name not in READ_ONLY:
        sess.dirty = True


def salvage(env, name: str, args: dict, out: str) -> tuple[str, dict]:
    """add_events takes a batch whole or not at all, so one bad cue blocks the good ones and a small model loops on it.
    Drop the cue the error names, add the rest, and report what was left out so the model fixes only that one."""
    server, real = env.routes[name]
    cues = list(enumerate(args["events"], 1))               # (position in the batch as sent, cue)
    left_out: list[str] = []
    result = out
    for _ in range(len(cues)):
        m = re.match(r"ERROR: cue (\d+) of (\d+): (.*)", result, re.S)
        if not m or int(m.group(1)) > len(cues):
            break
        pos, why = int(m.group(1)) - 1, m.group(3).strip()
        orig, bad = cues.pop(pos)
        left_out.append(f"cue {orig} ({bad.get('type', '?') if isinstance(bad, dict) else '?'} at t={bad.get('t', '?') if isinstance(bad, dict) else '?'}): {why}")
        if not cues:
            result = "ERROR: every cue in the batch failed"
            break
        try:
            result = server.call(real, {**args, "events": [c for _, c in cues]})
        except RuntimeError as e:
            result = f"ERROR: {e}"
            break
    if not left_out or result.startswith("ERROR"):
        return (out if not left_out else result + "\nLEFT OUT (nothing from this batch was added):\n- " + "\n- ".join(left_out)), args
    note = (f"\nLEFT OUT: {len(left_out)} of {len(args['events'])} cues were not added, the rest were. Fix and add only these "
            f"again, with the field names and values the errors ask for:\n- " + "\n- ".join(left_out))
    return result + note, {**args, "events": [c for _, c in cues]}


def run_request(env, sess: Session) -> tuple[str, str]:
    """Let the model work until it answers without calling a tool. Returns (why it ended, detail)."""
    seen: dict = {}
    warned = False
    malformed = 0
    for _ in range(MAX_STEPS):
        planning = sess.phase == "plan"
        try:
            msg, used = chat(env, sess.messages, env.plan_tools if planning else env.tools)
        except RuntimeError as e:
            # The server refused the model's tool call because its JSON was cut off or broken (the model rambled or ran
            # into the output limit). Nothing was kept: ask again for something smaller, a couple of times.
            if "invalid tool call" not in str(e) or malformed >= 3:
                raise
            malformed += 1
            print(style("33", f"  (the model's tool call was cut off or malformed; asking again, smaller: try {malformed} of 3)"),
                  file=sys.stderr)
            sess.messages.append({"role": "user", "content": (
                "Your last tool call was cut off or was not valid JSON, so nothing was done. Make it again, much smaller: "
                "at most 2 cues in the call, short text, no repeated fields. Check the draft with state_at first if unsure "
                "what is already in it.")})
            continue
        sess.messages.append(msg)
        if used:
            sess.used = used
            if used > 0.7 * env.num_ctx and shrink(sess.messages):
                print(style("33", f"  (context {100 * used // env.num_ctx}% full: older tool results shortened)"), file=sys.stderr)
            if used > 0.9 * env.num_ctx and not warned:
                warned = True
        sess.save()
        calls = msg.get("tool_calls") or []
        if not calls:
            return "done", ""
        for c in calls:
            fn = c["function"]
            name, args = fn["name"], fn.get("arguments") or {}
            if isinstance(args, str):
                try:
                    args = json.loads(args)
                except ValueError:
                    args = {}
            n = len(sess.steps) + 1
            if env.expanded:
                print(f"{style('36', '●')} {style('1', name)}({style('2', brief(args, 400))})", file=sys.stderr, flush=True)
            t0 = time.monotonic()
            if planning and env.routes.get(name, (None, name))[1] not in PLAN_TOOLS:
                out = "ERROR: still planning: write the plan as text and ask whether to build; do not use this tool yet."
            elif name in env.routes:
                server, real = env.routes[name]
                try:
                    with Working(f"step {n}: {name}"):
                        out = server.call(real, args)
                except RuntimeError as e:
                    out = f"ERROR: {e}"
            else:
                out = f"ERROR: no tool named {name!r}"
            if name == "add_events" and out.startswith("ERROR: cue ") and isinstance(args.get("events"), list):
                out, args = salvage(env, name, args, out)
            st = {"n": n, "tool": name, "args": args, "out": out, "ok": not out.startswith("ERROR"),
                  "s": round(time.monotonic() - t0, 1)}
            sess.steps.append(st)
            track(sess, name, args, out)
            print(step_line(st), file=sys.stderr, flush=True)
            if env.expanded or env.verbose:
                print(style("2", "      " + out[:700].replace("\n", "\n      ")), file=sys.stderr, flush=True)
            key = (name, json.dumps(args, sort_keys=True))
            seen[key] = seen.get(key, 0) + 1
            if seen[key] >= 3:                  # the same call a third time: it is not going to work
                out += ("\nSTOP: you have made this exact call 3 times with the same result. Do not repeat it. Change the "
                        "arguments based on the error, or tell the user what is blocking you.")
                if seen[key] >= 5:
                    sess.messages.append({"role": "tool", "tool_name": name, "content": out})
                    sess.save()
                    return "repeat", name
            sess.messages.append({"role": "tool", "tool_name": name, "content": out})
            sess.save()
    return "steps", ""


def execute(env, sess: Session, line: str) -> str:
    """One request from the user, to the end; always ends with the stop summary."""
    if sess.phase == "plan":
        extra = approval(line) if len(sess.messages) > 1 else None   # the first request is never an approval
        if extra is None:
            line = f"{PLAN_REVISE if len(sess.messages) > 1 else PLAN_ASK}\n\n{line}"
        else:
            sess.phase = "build"
            line = ("Approved. Build exactly that plan now, in small batches (2-3 cues per add_events call), then validate, "
                    "preview, fix what they report and save." + (f" Changes to the plan: {extra}" if extra else ""))
    if sess.note:
        line, sess.note = sess.note + "\n\n" + line, None
    before = len(sess.messages)
    sess.messages.append({"role": "user", "content": line})
    if not sess.title:
        body = line.split("\n\n", 1)[-1] if line.startswith("PLANNING STEP") else line
        sess.title = body.strip().splitlines()[0][:100]
    sess.save()
    reason, detail = "done", ""
    with Keys(env):
        try:
            reason, detail = run_request(env, sess)
        except KeyboardInterrupt:
            del sess.messages[before + 1:]                 # drop half-finished tool rounds, keep the request
            sess.messages.append({"role": "assistant", "content": "(interrupted by the user)"})
            reason = "interrupted"
        except RuntimeError as e:
            reason, detail = "error", str(e)
    sess.save()
    sys.stdout.flush()
    footer(env, sess, reason, detail)
    return reason


def choose_session(env, what: str) -> "Session | None":
    """For /resume and --resume: 'last', an id, a draft name, or a number from the list."""
    recent = Session.recent(8)
    if what.isdigit() and 1 <= int(what) <= len(recent):
        what = recent[int(what) - 1]["id"]
    found = find_session(what, env.system)
    if found:
        return found
    if what != "last":                                       # a draft with no saved conversation: start one for it
        x = Session(env.model, env.system)
        x.draft = what
        x.note = (f"You are continuing the existing draft \"{what}\". Call state_at (or validate) on it first to see "
                  f"what it already holds, and do not redo what is there.")
        print(style("2", f"  no saved conversation for {what!r}; starting a new one that continues that draft"), file=sys.stderr)
        return x
    return None


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-p", "--prompt", help="one request, then exit")
    ap.add_argument("--resume", nargs="?", const="last", metavar="ID|DRAFT",
                    help="carry on a saved conversation: its id, a draft name, or nothing for the latest")
    ap.add_argument("--plan", action="store_true", help="with -p: plan first and stop for approval")
    ap.add_argument("--no-plan", action="store_true", help="build straight away, no plan step")
    ap.add_argument("--config", default=CONFIG)
    ap.add_argument("--model")
    ap.add_argument("--host", help="Ollama URL (default: config, then OLLAMA_HOST)")
    ap.add_argument("--servers", help="comma separated server names to start (default: all not disabled)")
    ap.add_argument("-v", "--verbose", action="store_true", help="show the start of every tool result")
    a = ap.parse_args()

    cfg = load_config(a.config)
    host = a.host or os.environ.get("OLLAMA_HOST") or cfg.get("ollama") or "http://127.0.0.1:11434"
    if not host.startswith("http"):
        host = "http://" + host
    model = a.model or cfg.get("model") or "qwen3:30b-a3b-instruct-2507-q4_K_M"
    num_ctx = int(cfg.get("num_ctx", 32768))

    wanted = a.servers.split(",") if a.servers else [n for n, s in cfg.get("servers", {}).items() if s.get("enabled", True)]
    servers: list[Mcp] = []
    tools: list[dict] = []
    routes: dict[str, tuple[Mcp, str]] = {}
    try:
        for n in wanted:
            s = cfg.get("servers", {}).get(n)
            if not s:
                sys.exit(f"local_agent: no server {n!r} in the config")
            m = Mcp(n, s["command"], s.get("env", {}))
            servers.append(m)
            for t in m.tools():
                name = t["name"] if t["name"] not in routes else f"{n}_{t['name']}"
                routes[name] = (m, t["name"])
                tools.append({"type": "function", "function": {"name": name, "description": t.get("description", ""),
                                                               "parameters": t.get("inputSchema") or {"type": "object", "properties": {}}}})
        system = SYSTEM
        for m in servers:
            if m.instructions:
                system += f"\n\n## {m.name} server\n{m.instructions}"
            if any(real == "reference" for srv, real in routes.values() if srv is m):
                system += f"\n\n## {m.name} reference\n{m.call('reference', {})}"
        env = types.SimpleNamespace(host=host, model=model, num_ctx=num_ctx, tools=tools, routes=routes, system=system,
                                    verbose=a.verbose, expanded=False,
                                    plan_first=bool(cfg.get("plan_first", False)) and not a.no_plan and not a.prompt or a.plan,
                                    plan_tools=[t for t in tools if routes[t["function"]["name"]][1] in PLAN_TOOLS])
        print(f"{model} @ {host}; servers {', '.join(wanted) or 'none'}; {len(tools)} tools", file=sys.stderr)

        sess = None
        if a.resume:
            sess = choose_session(env, a.resume)
            if sess is None:
                print(style("31", "no saved conversation to resume"), file=sys.stderr)
                sess = Session(model, system)
            elif sess.steps:
                recap(env, sess)
        if sess is None:
            sess = Session(model, system)
            sess.phase = "plan" if env.plan_first else "build"
        if a.prompt:
            return 0 if execute(env, sess, a.prompt) == "done" else 1
        if not a.resume:
            last = Session.recent(1)
            if last and last[0]["steps"] and time.time() - (last[0]["updated"] or 0) < 86400:
                r = last[0]
                print(style("2", f"last session {r['id']}" + (f" on draft {r['draft']}" if r["draft"] else "")
                            + f": --resume to carry on"), file=sys.stderr)
        if TTY:
            print(style("2", "Enter sends · Ctrl-J (or \\ then Enter) newline · Ctrl-C interrupts · Ctrl-D leaves · /help"),
                  file=sys.stderr)
        read = make_reader()
        while True:
            try:
                line = read()
            except KeyboardInterrupt:                      # at the prompt: drop what was typed
                continue
            except EOFError:
                print()
                return 0
            if not line:
                continue
            if line.startswith("/"):
                cmd, _, arg = line.partition(" ")
                if cmd in ("/quit", "/exit"):
                    return 0
                if cmd in ("/reset", "/clear"):
                    sess = Session(env.model, system)
                    sess.phase = "plan" if env.plan_first else "build"
                    print(style("2", f"(new conversation {sess.id}; the old one is kept: /resume)"), file=sys.stderr)
                elif cmd == "/model":
                    env.model = arg.strip() or env.model
                    print(style("2", f"model: {env.model}"), file=sys.stderr)
                elif cmd == "/plan":
                    if arg.strip() in ("on", "off"):
                        env.plan_first = arg.strip() == "on"
                        print(style("2", f"plan first: {arg.strip()} (for new conversations)"), file=sys.stderr)
                    else:
                        sess.phase = "plan"
                        print(style("2", "next request: plan first, nothing is built until you say go"), file=sys.stderr)
                elif cmd == "/build":
                    sess.phase = "build"
                    print(style("2", "building straight away from now on in this conversation"), file=sys.stderr)
                elif cmd == "/tools":
                    for n, (srv, real) in routes.items():
                        print(style("2", f"  {n}  ({srv.name})"), file=sys.stderr)
                elif cmd == "/status":
                    for ln in status_lines(env, sess):
                        print(style("2", f"  {ln}"), file=sys.stderr)
                    print(style("2", f"  model {env.model} @ {host}"), file=sys.stderr)
                elif cmd == "/log":
                    show_log(sess, arg)
                elif cmd == "/resume":
                    if arg.strip():
                        got = choose_session(env, arg.strip())
                        if got:
                            sess = got
                            recap(env, sess)
                        else:
                            print(style("31", "nothing to resume"), file=sys.stderr)
                    else:
                        for i, r in enumerate(Session.recent(8), 1):
                            print(style("2", f"  {i}. {r['id']}  {r['steps']:>3} steps  "
                                             f"{(r['draft'] or '-'):<26} {(r['title'] or '')[:50]}"), file=sys.stderr)
                        print(style("2", "  /resume N, /resume ID or /resume DRAFT"), file=sys.stderr)
                elif cmd in ("/help", "/?"):
                    print(style("2", "/status  where things stand        /log [N|errors]  the steps, or one in full\n"
                                     "/resume [N|ID|DRAFT]  list or carry on a saved conversation\n"
                                     "/plan [on|off]  plan the next request first   /build  skip the plan and build\n"
                                     "/clear  start a new conversation   /model [name]  /tools  /quit"), file=sys.stderr)
                else:
                    print(style("31", f"unknown command {cmd}; /help"), file=sys.stderr)
                continue
            execute(env, sess, line)
    finally:
        for m in servers:
            m.close()


if __name__ == "__main__":
    sys.exit(main())
