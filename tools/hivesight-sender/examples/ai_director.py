#!/usr/bin/python3
"""An AI director: Claude runs a session from a brief, one cue at a time.

    pip install anthropic
    export ANTHROPIC_API_KEY=... HIVESIGHT_TOKEN=hs_...
    /usr/bin/python3 ai_director.py "a slow ten minute descent, warm colours, words now and then" --minutes 10

The model gets the Guide's commands as tools (the same ones the MCP server
offers, made from describe(), limited to what the token may do) plus `wait`.
The Guide's limits still hold whatever the model does: a refused cue goes
back to it with the reason. The script stops when the time is up, the model
says it is finished, or --max-calls tool calls have been made.

To drive a session from an AI client instead, use hivesight_mcp.py.
"""
import argparse
import json
import os
import sys
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from hivesight_client import Guide  # noqa: E402
from hivesight_mcp import call_tool, tools_for  # noqa: E402

SYSTEM = """You direct a HiveSight session through the Guide's tools. Work in short steps: look at \
get_status first, change the picture, words and music a little at a time, and use ramp for smooth moves (it takes \
seconds). Use wait to let things play; do not stack cues faster than the session can show them. Keep within the \
brief and the time you are given. When the time is up, fade out (ramp fx.fade to 0) and reply with a one-line \
summary instead of calling a tool."""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("brief", help="what the session should be")
    ap.add_argument("--minutes", type=float, default=5.0)
    ap.add_argument("--max-calls", type=int, default=200)
    ap.add_argument("--model", default="claude-sonnet-5-5")
    ap.add_argument("--url", default=os.environ.get("HIVESIGHT_URL", "127.0.0.1"))
    ap.add_argument("--token", default=None)
    ap.add_argument("--fingerprint", default=None)
    a = ap.parse_args()

    import anthropic

    client = anthropic.Anthropic()
    try:
        g = Guide(a.url, a.token, a.fingerprint).connect()
    except (ValueError, ConnectionError) as e:
        print(f"ai_director: {e}", file=sys.stderr)
        return 1
    tools = tools_for(g.describe(), g.hello.get("scopes"))
    api_tools = [{"name": t["name"], "description": t["description"], "input_schema": t["inputSchema"]}
                 for t in tools.values()]
    api_tools.append({"name": "wait", "description": "Let the session play for this many seconds (up to 60).",
                      "input_schema": {"type": "object", "properties": {"seconds": {"type": "number", "minimum": 0.5,
                                                                                    "maximum": 60}},
                                       "required": ["seconds"]}})
    end = time.monotonic() + a.minutes * 60
    messages = [{"role": "user", "content": f"Brief: {a.brief}\nYou have {a.minutes:g} minutes."}]
    calls = 0
    try:
        while calls < a.max_calls:
            left = end - time.monotonic()
            reply = client.messages.create(model=a.model, max_tokens=2000, system=SYSTEM, tools=api_tools,
                                           messages=messages)
            messages.append({"role": "assistant", "content": reply.content})
            uses = [b for b in reply.content if b.type == "tool_use"]
            for b in reply.content:
                if b.type == "text" and b.text.strip():
                    print(b.text.strip())
            if not uses:
                break
            results = []
            for u in uses:
                calls += 1
                if u.name == "wait":
                    time.sleep(max(0.0, min(float(u.input.get("seconds", 1)), 60.0, left)))
                    out = {"content": [{"type": "text", "text": f"{max(0, end - time.monotonic()):.0f} s left"}],
                           "isError": False}
                else:
                    out = call_tool(g, tools, u.name, u.input)
                    print(f"  {u.name} {json.dumps(u.input)} -> {out['content'][0]['text'][:80]}")
                results.append({"type": "tool_result", "tool_use_id": u.id, "content": out["content"][0]["text"],
                                "is_error": out["isError"]})
            messages.append({"role": "user", "content": results})
            if time.monotonic() > end + 30:                 # a minute grace for the fade out
                break
    except KeyboardInterrupt:
        pass
    finally:
        g.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
