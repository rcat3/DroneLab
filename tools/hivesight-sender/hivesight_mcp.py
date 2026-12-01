#!/usr/bin/python3
"""An MCP server for the HiveSight Guide API, so an AI can drive a session.

NOTE: sessions are often adult. Hosted AI services forbid sexually explicit material and see everything this server hands
back to them. Use a locally run AI for adult content: docs/hivesight/ai-guides.md.

An AI client (Claude Code, Claude Desktop, ...) starts it over stdio. It
connects to the Guide with a token, like `hivesight_client`, and offers one tool
for each command the token may use, made from the Guide's own `describe()`,
plus these read-only/resume tools:

    get_state    the settings tree
    get_status   the clock, whether a session is on, the Vessels and what is on air
    resume       after a drop, bring the session back up
    get_preview  the picture being sent, as an image (only for a token with the preview scope)

The environment names the Guide (the same as the `hivesight` command):

    HIVESIGHT_URL          host[:port] or https://host:port   (default 127.0.0.1)
    HIVESIGHT_TOKEN        from Scripts in the Guide
    HIVESIGHT_FINGERPRINT  the certificate's, for https

Claude Code:  claude mcp add hivesight -e HIVESIGHT_TOKEN=hs_... -- /usr/bin/python3 /path/to/hivesight_mcp.py

It speaks the protocol itself (newline-delimited JSON-RPC, the tools part
only), so it needs nothing beyond the client library's aiohttp. A refused cue
comes back as a tool error with the Guide's reason, so the AI can adjust.
"""
from __future__ import annotations

import base64
import json
import os
import sys
from typing import Any, Callable

PROTOCOL = "2025-06-18"
JSON_TYPES = {"string": "string", "int": "integer", "number": "number", "bool": "boolean",
              "object": "object", "array": "array"}
META = ("get_state", "get_status", "resume", "get_preview")


def param_schema(p: dict) -> dict:
    """One field of a command, as JSON Schema."""
    s: dict[str, Any] = {}
    t = JSON_TYPES.get(p.get("type", "any"))
    if t:
        s["type"] = [t, "null"] if p.get("nullable") else t
    for ours, theirs in (("min", "minimum"), ("max", "maximum"), ("enum", "enum"), ("max_len", "maxLength"),
                         ("doc", "description")):
        if ours in p:
            s[theirs] = p[ours]
    return s


def tool_for(cmd: dict) -> dict:
    """The MCP tool for one command of describe()."""
    props = {k: param_schema(p) for k, p in cmd["params"].items()}
    if cmd.get("cue"):
        props["at"] = {"type": "number", "minimum": 0,
                       "description": "run at this many seconds on the session clock (see get_status)"}
        props["in"] = {"type": "number", "minimum": 0, "description": "run this many seconds from now"}
    schema: dict[str, Any] = {"type": "object", "properties": props,
                              "required": [k for k, p in cmd["params"].items() if p.get("required")]}
    if not schema["required"]:
        del schema["required"]
    if cmd.get("extra"):
        schema["additionalProperties"] = True
    else:
        schema["additionalProperties"] = False
    return {"name": cmd["name"], "description": cmd.get("doc") or cmd["name"], "inputSchema": schema}


def tools_for(describe: dict, scopes: list[str] | None = None) -> dict[str, dict]:
    """name -> tool, for the commands the token may use (all of describe's if [scopes] is None)."""
    out = {}
    for cmd in describe["commands"]:
        if scopes is not None and not set(cmd.get("scopes", [])) & set(scopes):
            continue
        out[cmd["name"]] = tool_for(cmd)
    empty = {"type": "object", "properties": {}, "additionalProperties": False}
    for name, doc in (("get_state", "The Guide's settings as a tree (read only)."),
                      ("get_status", "The session clock in seconds, whether a session is on, the Vessels with their "
                                     "toy state, what is on air, and whether this token was dropped (read only)."),
                      ("resume", "After this token was dropped: fade the session back up and put the toys back as "
                                 "they were.")):
        out.setdefault(name, {"name": name, "description": doc, "inputSchema": empty})
    if "preview" in (scopes if scopes is not None else ["preview"]):
        out["get_preview"] = {"name": "get_preview", "inputSchema": empty, "description": (
            "Look at the picture being sent to the Vessels now, as an image (read only). It is the picture "
            "only: the Vessels draw the spiral, words and light pulse over it, so read those from get_state. "
            "Refused with a reason when no session is on, or when the camera is on air and this token "
            "may not use camera.")}
    return out


def _text(value: Any, error: bool = False) -> dict:
    text = value if isinstance(value, str) else json.dumps(value, indent=1)
    return {"content": [{"type": "text", "text": text}], "isError": error}


def call_tool(guide: Any, tools: dict[str, dict], name: str, args: dict) -> dict:
    """Runs one tool against [guide] (a hivesight_client.Guide, or anything shaped like one)."""
    if name not in tools:
        return _text(f"no tool {name!r} (this token may use: {', '.join(sorted(tools))})", True)
    try:
        if name == "get_state":
            return _text(guide.state())
        if name == "get_status":
            return _text({k: v for k, v in guide.status.items() if k != "type"})
        if name == "get_preview":
            jpeg = guide.preview()
            note = json.dumps(getattr(guide, "last_preview", {}))
            return {"content": [{"type": "image", "data": base64.b64encode(jpeg).decode(), "mimeType": "image/jpeg"},
                                {"type": "text", "text": "The picture only, as sent to the Vessels (before their spiral, "
                                                         f"words and light pulse). On air: {note}"}],
                    "isError": False}
        if name == "resume":
            return _text("resumed" if guide.resume() else "nothing to resume", False)
        res = guide.cue({**args, "type": name})
    except Exception as e:                              # a refused cue, or the Guide gone
        return _text(str(e) or type(e).__name__, True)
    if res.get("ok"):
        return _text("ok")
    return _text(res.get("error", "refused"), True)


def handle(msg: dict, guide: Any, tools: dict[str, dict], name: str = "hivesight") -> dict | None:
    """One JSON-RPC message in, the answer out (None for notifications)."""
    method, mid = msg.get("method"), msg.get("id")
    if mid is None:
        return None                                     # notifications/initialized and the like

    def ok(result):
        return {"jsonrpc": "2.0", "id": mid, "result": result}

    if method == "initialize":
        return ok({"protocolVersion": (msg.get("params") or {}).get("protocolVersion", PROTOCOL),
                   "capabilities": {"tools": {}}, "serverInfo": {"name": name, "version": "1"},
                   "instructions": "Drive a HiveSight session: each tool is a Guide command. Check get_status first; "
                                   "a refused call says why (rate and light limits apply)."})
    if method == "ping":
        return ok({})
    if method == "tools/list":
        return ok({"tools": list(tools.values())})
    if method == "tools/call":
        p = msg.get("params") or {}
        return ok(call_tool(guide, tools, p.get("name", ""), p.get("arguments") or {}))
    return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"unknown method {method}"}}


def serve(guide: Any, tools: dict[str, dict], inp=sys.stdin, out=sys.stdout, log: Callable[[str], None] | None = None):
    for line in inp:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
            reply = handle(msg, guide, tools)
        except Exception as e:
            if log:
                log(f"bad message: {e}")
            continue
        if reply is not None:
            out.write(json.dumps(reply) + "\n")
            out.flush()


def main() -> int:
    from hivesight_client import Guide

    def log(s):
        print(f"hivesight-mcp: {s}", file=sys.stderr, flush=True)

    try:
        guide = Guide(os.environ.get("HIVESIGHT_URL", "127.0.0.1")).connect()
    except (ValueError, ConnectionError) as e:
        log(str(e))
        return 1
    tools = tools_for(guide.describe(), guide.hello.get("scopes"))
    log(f"connected as {guide.hello.get('name')}: {len(tools)} tools")
    try:
        serve(guide, tools, log=log)
    except KeyboardInterrupt:
        pass
    finally:
        guide.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
