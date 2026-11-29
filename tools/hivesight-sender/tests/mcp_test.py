"""The MCP server: tools made from describe(), the protocol messages, and a call through a live Guide API."""
from __future__ import annotations

import asyncio
import base64
import io
import json

import api
import api_test
import hivesight_client as client
import hivesight_mcp as mcp
from dispatcher import Dispatcher
from dispatcher import param as P


class FakeGuide:
    def __init__(self):
        self.status = {"type": "status", "clock": 3.0}
        self.cues = []

    def state(self):
        return {"fx": {"fade": 1.0}}

    def resume(self):
        return False

    def cue(self, cue):
        self.cues.append(cue)
        if cue["type"] == "set" and cue.get("value") == 99:
            raise client.CueRefused("fx.fade must be between 0 and 1")
        return {"ok": True}


DESCRIBE = {"commands": [
    {"name": "set", "doc": "Set one setting.", "cue": True, "extra": False, "scopes": ["settings", "light_pulse"],
     "params": {"path": P("string", required=True), "value": P("any", required=True)}},
    {"name": "toys", "doc": "", "cue": True, "extra": False, "scopes": ["toys"],
     "params": {"v": P("string", "levels", required=True, max_len=40), "to": P("string", nullable=True)}},
    {"name": "words", "doc": "Words.", "cue": True, "extra": True, "scopes": ["words"],
     "params": {"layer": P("int", min=0, max=3), "mode": P("string", enum=["a", "b"])}},
    {"name": "take", "doc": "Picture.", "cue": False, "extra": False, "scopes": ["picture"],
     "params": {"spec": P("object")}},
]}


def run(check):
    t = mcp.tools_for(DESCRIBE)
    check("mcp: a tool for each command, and the read-only ones",
          sorted(t) == ["get_preview", "get_state", "get_status", "resume", "set", "take", "toys", "words"], sorted(t))
    s = t["set"]["inputSchema"]
    check("mcp: required fields and schedulable cues get at/in",
          s["required"] == ["path", "value"] and "at" in s["properties"] and "in" in s["properties"]
          and s["properties"]["value"] == {} and s["additionalProperties"] is False, s)
    check("mcp: a command that can't be scheduled has no at/in", "at" not in t["take"]["inputSchema"]["properties"], "")
    toys = t["toys"]["inputSchema"]["properties"]
    check("mcp: limits, nullable and descriptions carry over",
          toys["v"] == {"type": "string", "maxLength": 40, "description": "levels"}
          and toys["to"]["type"] == ["string", "null"], toys)
    w = t["words"]["inputSchema"]
    check("mcp: ranges, enums and extra fields", w["properties"]["layer"]["maximum"] == 3
          and w["properties"]["mode"]["enum"] == ["a", "b"] and w["additionalProperties"] is True, w)
    check("mcp: a missing doc falls back to the name", t["toys"]["description"] == "toys", "")
    narrow = mcp.tools_for(DESCRIBE, ["words"])
    check("mcp: only what the token's scopes allow", sorted(narrow) == ["get_state", "get_status", "resume", "words"],
          sorted(narrow))
    check("mcp: set is offered for either of its scopes", "set" in mcp.tools_for(DESCRIBE, ["light_pulse"]), "")

    g = FakeGuide()
    init = mcp.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                       "params": {"protocolVersion": "2025-03-26"}}, g, t)
    check("mcp: initialize answers with tools and the client's protocol",
          init["result"]["protocolVersion"] == "2025-03-26" and "tools" in init["result"]["capabilities"], init)
    check("mcp: notifications get no answer",
          mcp.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}, g, t) is None, "")
    check("mcp: tools/list", len(mcp.handle({"id": 2, "method": "tools/list"}, g, t)["result"]["tools"]) == len(t), "")
    check("mcp: an unknown method is an error", mcp.handle({"id": 3, "method": "x"}, g, t)["error"]["code"] == -32601, "")

    r = mcp.handle({"id": 4, "method": "tools/call",
                    "params": {"name": "set", "arguments": {"path": "fx.fade", "value": 0.5, "in": 2}}}, g, t)["result"]
    check("mcp: a call runs the cue", g.cues == [{"path": "fx.fade", "value": 0.5, "in": 2, "type": "set"}]
          and r["isError"] is False, (g.cues, r))
    r = mcp.call_tool(g, t, "set", {"path": "fx.fade", "value": 99})
    check("mcp: a refused cue is a tool error with the reason",
          r["isError"] and "between 0 and 1" in r["content"][0]["text"], r)
    r = mcp.call_tool(g, t, "session_end", {})
    check("mcp: a tool the token doesn't have is an error", r["isError"] and "no tool" in r["content"][0]["text"], r)
    check("mcp: get_status leaves out the message type",
          json.loads(mcp.call_tool(g, t, "get_status", {})["content"][0]["text"]) == {"clock": 3.0}, "")
    check("mcp: get_state", json.loads(mcp.call_tool(g, t, "get_state", {})["content"][0]["text"]) == g.state(), "")

    out = io.StringIO()
    lines = [json.dumps({"id": 1, "method": "ping"}), "", "not json", json.dumps({"method": "notifications/x"}),
             json.dumps({"id": 2, "method": "tools/list"})]
    mcp.serve(g, t, io.StringIO("\n".join(lines)), out)
    replies = [json.loads(x) for x in out.getvalue().splitlines()]
    check("mcp: the stdio loop answers each request and skips the rest",
          [r["id"] for r in replies] == [1, 2], replies)

    check("mcp: get_preview only with the preview scope",
          "get_preview" in mcp.tools_for(DESCRIBE, ["words", "preview"])
          and "get_preview" not in mcp.tools_for(DESCRIBE, ["words"]), "")
    g.preview = lambda: b"\xff\xd8jpeg"
    g.last_preview = {"on_air": {"kind": "black"}}
    r = mcp.call_tool(g, mcp.tools_for(DESCRIBE, ["preview"]), "get_preview", {})
    img, txt = r["content"]
    check("mcp: get_preview answers with an image the model can see, and says what it shows",
          not r["isError"] and img["type"] == "image" and img["mimeType"] == "image/jpeg"
          and base64.b64decode(img["data"]) == b"\xff\xd8jpeg" and "picture only" in txt["text"]
          and "black" in txt["text"], r)

    asyncio.run(_live(check))


async def _live(check):
    """Through a real ApiService: tools from the live describe, a cue that runs, one that is refused."""
    host = api_test.FakeHost()
    d = Dispatcher()
    seen = []

    async def h(msg):
        seen.append(msg)

    d.register("set", h, {"path": P("string", required=True), "value": P("any", required=True)}, cue=True,
               scope="settings", scopes=("settings",))
    d.register("toys", h, {"v": P("string", required=True)}, cue=True, scope="toys")
    import tempfile
    from pathlib import Path
    store = api.TokenStore(Path(tempfile.mkdtemp(prefix="mcptest")) / "tokens.json")
    token, _ = store.create("Director", ["settings"])
    ptoken, _ = store.create("Eyes", ["settings", "preview"])
    svc = api.ApiService(host, d, store, port=0)
    await svc.set_mode("local")
    url = f"127.0.0.1:{svc._ports['local']}"            # noqa: SLF001

    def work():
        with client.Guide(url, token=token) as g:
            tools = mcp.tools_for(g.describe(), g.hello.get("scopes"))
            ok = mcp.call_tool(g, tools, "set", {"path": "fx.fade", "value": 0.5})
            bad = mcp.call_tool(g, tools, "set", {"value": 1})
            status = json.loads(mcp.call_tool(g, tools, "get_status", {})["content"][0]["text"])
            return tools, ok, bad, status

    def look():
        with client.Guide(url, token=ptoken) as g:
            tools = mcp.tools_for(g.describe(), g.hello.get("scopes"))
            return tools, mcp.call_tool(g, tools, "get_preview", {})

    tools, ok, bad, status = await asyncio.get_running_loop().run_in_executor(None, work)
    ptools, shot = await asyncio.get_running_loop().run_in_executor(None, look)
    check("mcp live: a token with preview is offered it, and gets the picture",
          "get_preview" in ptools and shot["content"][0]["type"] == "image"
          and base64.b64decode(shot["content"][0]["data"]).startswith(b"\xff\xd8"), shot["content"][0]["type"])
    check("mcp live: tools follow the token's scopes", sorted(tools) == ["get_state", "get_status", "resume", "set"],
          sorted(tools))
    check("mcp live: a call reaches the dispatcher", not ok["isError"] and seen and seen[0]["path"] == "fx.fade", ok)
    check("mcp live: a bad call is refused with the reason", bad["isError"] and "path" in bad["content"][0]["text"], bad)
    check("mcp live: status comes from the Guide", "clock" in status and "vessels" in status, status)
    await svc.set_mode("off")
