"""The Guide API: tokens, limits, scopes, the HTTP and WebSocket sides, drop and resume."""
from __future__ import annotations

import asyncio
import base64
import json
import ssl
import subprocess
import tempfile
from pathlib import Path

import aiohttp

import api
from dispatcher import Dispatcher
from dispatcher import param as P


class FakeHost:
    def __init__(self):
        self.state = {"fx": {"fade": 1.0, "fade_s": 0.6, "brightness": 0.0}, "mix": {"master": 1.0},
                      "photic": {"on": False, "sync": True, "hz": 10.0}, "beats": {"beat_hz": 6.0},
                      "view": {"zoom": 1.0}, "media": {"file": ""}}
        self.on_air = None
        self.facts = {"session": True, "camera": False, "private": False, "on_air": {"kind": "black"}, "to": None}
        self.jpeg: bytes | None = b"\xff\xd8fake\xff\xd9"
        self.jpeg_max = []
        self.toys_sent: list[tuple[str, str]] = []
        self.changes = 0

    def session_on(self):
        return True

    def preview_facts(self):
        return dict(self.facts)

    async def preview_jpeg(self, max_bytes):
        self.jpeg_max.append(max_bytes)
        return self.jpeg

    def vessels(self):
        return [{"id": "v1", "name": "Vessel", "toys": None}]

    async def set_state(self, path, value):
        sec, key = path.split(".")
        self.state[sec][key] = value

    async def send_toys(self, vessel_id, b64):
        self.toys_sent.append((vessel_id, b64))

    async def changed(self):
        self.changes += 1

    def cancel_ramps(self, origin=None):
        self.cancelled = origin


def _bad_token(client, base):
    try:
        client.Guide(base.replace("http://", ""), token="hs_wrong").connect()
    except ConnectionError as e:
        return str(e)
    return ""


def run(check):
    asyncio.run(_run(check))


async def _run(check):
    tmp = Path(tempfile.mkdtemp(prefix="apitest"))
    host = FakeHost()
    d = Dispatcher()
    seen = []

    async def h(msg):
        seen.append(msg)

    d.register("set", h, {"path": P("string", required=True), "value": P("any", required=True)}, cue=True,
               scopes=("settings", "light_pulse"),
               scope=lambda c: "light_pulse" if str(c.get("path", "")).startswith("photic.") else "settings")
    d.register("set_many", h, {"values": P("object", required=True)}, cue=True, scopes=("settings", "light_pulse"),
               scope=lambda c: "light_pulse" if any(str(k).startswith("photic.") for k in c.get("values", {}))
               else "settings")
    d.register("toys", h, {"to": P("string"), "v": P("string", required=True)}, cue=True, scope="toys")
    d.register("take", h, {"spec": P("object")}, scope="picture")
    d.register("media_play", h, {"file": P("string", required=True)}, scope="picture")
    d.register("ramp", h, {"path": P("string", required=True), "to": P("number", required=True),
                           "s": P("number", required=True)}, cue=True, scopes=("settings", "light_pulse"),
               scope=lambda c: "light_pulse" if str(c.get("path", "")).startswith("photic.") else "settings")
    d.register("media_camera", h, scope="camera")
    d.register("session_end", h)                    # the Guide page's alone

    # ---- tokens
    path = tmp / "tokens.json"
    store = api.TokenStore(path)
    token, rec = store.create("Breathing", api.DEFAULT_SCOPES)
    check("a token is made and found", store.find(token) is rec and token.startswith("hs_"), "")
    check("only its hash is kept", token not in path.read_text() and rec["hash"] in path.read_text(), "")
    check("the token file is private", oct(path.stat().st_mode & 0o777) == "0o600", oct(path.stat().st_mode))
    check("a wrong token finds nothing", store.find(token + "x") is None, "")
    try:
        store.create("breathing", [])
        dup = False
    except ValueError:
        dup = True
    check("names are unique", dup, "")
    check("a new token has no light pulse", "light_pulse" not in rec["scopes"] and "toys" in rec["scopes"], "")
    check("tokens survive a restart", api.TokenStore(path).find(token) is not None, "")
    gone_t, gone = store.create("Short", ["words"], days=1)
    gone["expires"] = 1.0
    check("an expired token finds nothing", store.find(gone_t) is None, "")
    store.revoke(gone["id"])

    # ---- the service
    svc = api.ApiService(host, d, store, port=0)
    await svc.set_mode("local")
    base = f"http://127.0.0.1:{svc._ports['local']}"      # noqa: SLF001
    auth = {"Authorization": f"Bearer {token}"}
    lt, lrec = store.create("Lights", [*api.DEFAULT_SCOPES, "light_pulse"])
    lauth = {"Authorization": f"Bearer {lt}"}

    async with aiohttp.ClientSession() as http:
        async def post(cue, headers=auth):
            async with http.post(base + "/api/cue", json=cue, headers=headers) as r:
                return r.status, await r.json()

        async with http.get(base + "/api/state") as r:
            check("no token: 401", r.status == 401, str(r.status))
        async with http.get(base + "/api/state", headers={**auth, "Origin": "http://evil"}) as r:
            check("a web page is turned away", r.status == 403, str(r.status))
        async with http.get(base + "/api/describe", headers=auth) as r:
            desc = await r.json()
        names = {c["name"] for c in desc["commands"]}
        check("describe lists what a script may do", {"set", "toys", "take"} <= names and "session_end" not in names,
              str(sorted(names)))
        async with http.get(base + "/api/state", headers=auth) as r:
            st = await r.json()
        check("state can be read", st["state"]["fx"]["fade"] == 1.0 and st["status"]["vessels"][0]["id"] == "v1", "")

        code, r = await post({"type": "set", "path": "fx.fade", "value": 0.5})
        check("a cue runs", code == 200 and r["ok"] and seen[-1]["value"] == 0.5, str(r))
        code, r = await post({"type": "session_end"})
        check("the Guide page's commands aren't a script's", code == 422 and "only the Guide" in r["error"], str(r))
        code, r = await post({"type": "set", "path": "photic.on", "value": True})
        check("light pulse needs its scope", code == 422 and "light_pulse" in r["error"], str(r))
        code, r = await post({"type": "set", "path": "view.zoom", "value": 3})
        check("the Vessel's calibration is off limits", code == 422, str(r))
        code, r = await post({"type": "set", "path": "media.file", "value": "x"})
        check("so is the file set directly", code == 422, str(r))
        for bad in ("/etc/passwd", "../x.mp4", "~/x.mp4", "a/../../x"):
            code, r = await post({"type": "media_play", "file": bad})
            check(f"a file outside the folders is refused ({bad})", code == 422, str(r))
        code, r = await post({"type": "take", "spec": {"kind": "camera"}})
        check("a script needs the camera scope for the camera", code == 422 and "camera" in r["error"], str(r))
        code, r = await post({"type": "media_camera"})
        check("in any form", code == 422 and "camera" in r["error"], str(r))
        ct2, crec2 = store.create("Cam", [*api.DEFAULT_SCOPES, "camera"])
        camauth = {"Authorization": f"Bearer {ct2}"}
        code, r = await post({"type": "take", "spec": {"kind": "camera"}}, camauth)
        code2, r2 = await post({"type": "media_camera"}, camauth)
        check("with it, it can", code == 200 and code2 == 200, f"{r} {r2}")
        check("and a new token hasn't it", "camera" not in api.DEFAULT_SCOPES and "camera" in api.SCOPES, "")
        code, r = await post({"type": "ramp", "path": "mix.master", "to": 0.5, "s": 2})
        check("a ramp is a cue like a set", code == 200 and seen[-1]["to"] == 0.5, str(r))
        code, r = await post({"type": "ramp", "path": "photic.hz", "to": 2, "s": 2})
        check("and has the same scopes", code == 422 and "light_pulse" in r["error"], str(r))
        code, r = await post({"type": "ramp", "path": "view.zoom", "to": 2, "s": 2})
        check("and the same off limits", code == 422, str(r))
        code, r = await post({"type": "take", "spec": {"kind": "file", "file": "sub/a.mp4"}})
        check("a file in a folder is fine", code == 200, str(r))
        code, r = await post({"cues": [{"type": "set", "path": "fx.fade", "value": 1}, {"type": "nope"}]})
        check("cues can come together, each with its result", code == 422 and [x["ok"] for x in r["results"]] ==
              [True, False], str(r))

        # light pulse: scope, then the speed
        code, r = await post({"type": "set", "path": "photic.sync", "value": False}, lauth)
        code, r = await post({"type": "set", "path": "photic.hz", "value": 2.5}, lauth)
        check("a slow pulse is allowed", code == 200 or "visual" in str(r), str(r))
        await asyncio.sleep(1.1)
        code, r = await post({"type": "set_many", "values": {"photic.hz": 8, "photic.on": True}}, lauth)
        check("a fast pulse isn't", code == 422 and "limited" in r["error"], str(r))
        host.state["photic"].update(on=True, sync=False)
        await asyncio.sleep(1.1)
        code, r = await post({"type": "ramp", "path": "photic.hz", "to": 9, "s": 5}, lauth)
        check("a ramp to a fast pulse isn't allowed either", code == 422 and "limited" in r["error"], str(r))
        code, r = await post({"type": "ramp", "path": "photic.hz", "to": 2, "s": 5}, lauth)
        check("a slow one is", code == 200, str(r))
        host.state["photic"].update(on=True, sync=True)
        await asyncio.sleep(1.1)
        code, r = await post({"type": "set", "path": "beats.beat_hz", "value": 10}, auth)
        check("nor is a beat the pulse follows", code == 422 and "limited" in r["error"], str(r))
        code, r = await post({"type": "set", "path": "beats.beat_hz", "value": 2}, auth)
        check("but a slow one is", code == 200, str(r))
        host.state["photic"]["on"] = False

        # limits
        await asyncio.sleep(1.1)
        results = [(await post({"type": "set", "path": "fx.brightness", "value": i / 10}))[0] for i in range(10)]
        check("the picture can't change faster than the limit", results[:6] == [200] * 6 and 422 in results[6:],
              str(results))
        await asyncio.sleep(1.1)
        results = [(await post({"type": "set", "path": "mix.master", "value": 1}))[0] for i in range(60)]
        check("cues are rate limited", results[:50] == [200] * 50 and 422 in results[50:], str(results.count(200)))
        n = len(seen)
        await asyncio.sleep(0.2)
        code, r = await post({"type": "set", "path": "mix.master", "value": 1})
        check("and the allowance comes back", code == 200 and len(seen) == n + 1, str(r))

        # ---- the preview
        pt, _ = store.create("Looks", [*api.DEFAULT_SCOPES, "preview"])
        pauth = {"Authorization": f"Bearer {pt}"}
        pct, _ = store.create("LooksCam", [*api.DEFAULT_SCOPES, "preview", "camera"])
        pcauth = {"Authorization": f"Bearer {pct}"}

        async def look(headers):
            async with http.get(base + "/api/preview", headers=headers) as r:
                body = await r.read()
                return r.status, r.content_type, body, r.headers.get("X-HiveSight-Shows", "")

        check("a new token can't look", "preview" not in api.DEFAULT_SCOPES, "")
        code, _, body, _ = await look(auth)
        check("a token without preview is refused", code == 403 and b"preview" in body, str(code))
        code, ctype, body, shows = await look(pauth)
        check("a token with it gets a JPEG, small, saying what's on air",
              code == 200 and ctype == "image/jpeg" and body.startswith(b"\xff\xd8")
              and json.loads(shows)["on_air"] == {"kind": "black"} and host.jpeg_max[-1] == api.LIMITS["preview_max_bytes"],
              f"{code} {ctype} {shows}")
        host.facts["session"] = False
        code, _, body, _ = await look(pauth)
        check("no session: says so", code == 409 and b"no session" in body, str(body))
        host.facts["session"] = True
        host.jpeg = None
        code, _, body, _ = await look(pauth)
        check("no picture yet: says so", code == 409 and b"no picture" in body, str(body))
        host.jpeg = b"\xff\xd8fake\xff\xd9"
        host.facts.update(camera=True, on_air={"kind": "camera"})
        code, _, body, _ = await look(pauth)
        check("the camera on air isn't shown without the camera scope", code == 403 and b"camera" in body, str(body))
        code, _, body, _ = await look(pcauth)
        check("it is with it", code == 200, str(code))
        host.facts.update(camera=False, private=True, on_air=None)
        code, _, body, _ = await look(pcauth)
        check("a file from outside the media folder isn't shown", code == 403 and b"outside" in body, str(body))
        host.facts.update(private=False, on_air={"kind": "black"})
        rt, _ = store.create("Rapid", ["preview"])
        codes = [(await look({"Authorization": f"Bearer {rt}"}))[0] for _ in range(api.LIMITS["preview_burst"] + 2)]
        check("looks are rate limited", 429 in codes and codes[0] == 200, str(codes))
        code, _, body, _ = await look(pcauth)
        check("each token has its own allowance", code == 200, str(code))

        # ---- WebSocket: drop, hold, resume
        async def connect(headers=auth):
            ws = await http.ws_connect(base + "/api/ws", headers=headers)
            hello = await ws.receive_json()
            return ws, hello

        async def until(ws, kind, n=8):
            for _ in range(n):
                m = await ws.receive_json(timeout=3)
                if m["type"] == kind:
                    return m
            raise AssertionError(f"no {kind}")

        ws, hello = await connect(lauth)
        check("a WebSocket greets with name and scopes",
              hello["type"] == "hello" and "light_pulse" in hello["scopes"], "")
        await ws.send_json({"type": "set", "path": "mix.master", "value": 0.7, "ref": 5})
        res = await until(ws, "result")
        check("results carry the client's ref", res["ref"] == 5 and res["ok"], str(res))
        await ws.send_json({"type": "toys", "to": "v1", "v": base64.b64encode(b"\x41\x01\x05").decode()})
        await until(ws, "result")
        await ws.send_json({"type": "describe"})
        check("describe over the socket", len((await until(ws, "describe"))["commands"]) >= 4, "")
        host.state["fx"]["fade"] = 0.8
        await ws.close()                    # no goodbye: it dropped
        await asyncio.sleep(0.3)
        check("a drop fades the session out",
              host.state["fx"]["fade"] == 0.0 and host.state["mix"]["master"] == 0.0, "")
        check("and stops its toys", host.toys_sent and host.toys_sent[-1] == ("v1", api.STOP_TOYS),
              str(host.toys_sent))
        check("the Guide is told", lrec["id"] in svc.held and svc.summary()["held"][0]["name"] == "Lights", "")

        ws, hello = await connect(lauth)
        held = await until(ws, "held")
        check("the same token is offered resume", held["can_resume"], "")
        host.toys_sent.clear()
        await ws.send_json({"type": "resume", "ref": 1})
        res = await until(ws, "result")
        toy = base64.b64encode(b"\x41\x01\x05").decode()
        check("resume fades back up", res["ok"] and host.state["fx"]["fade"] == 0.8
              and host.state["mix"]["master"] == 1.0, f"{host.state}")
        await asyncio.sleep(1.0)
        check("an unreadable toy command goes out whole once the ramp is over",
              host.toys_sent == [("v1", toy)] and not svc._toy_ramps, f"{host.toys_sent}")
        check("nothing is held after", not svc.held, "")
        await ws.send_json({"type": "bye"})
        await asyncio.sleep(0.3)
        check("saying bye leaves the session as it is", host.state["fx"]["fade"] == 0.8 and not svc.held, "")

        # toys come back over a ramp
        def vibe(*levels):
            mask = sum(1 << i for i in range(len(levels)))
            return base64.b64encode(bytes([0x41, mask, *levels, 100, 0, 0, 0])).decode()

        api.TOY_RAMP_STEP_S = 0.05

        def levels_of(v):
            b = base64.b64decode(v)
            return b[2], b[3]
        ws, _ = await connect(lauth)
        await ws.send_json({"type": "toys", "to": "v1", "v": vibe(10, 4)})
        await until(ws, "result")
        await ws.close()
        await asyncio.sleep(0.3)
        ws, _ = await connect(lauth)
        await until(ws, "held")
        host.toys_sent.clear()
        await ws.send_json({"type": "resume", "ref": 2})
        await until(ws, "result")
        await asyncio.sleep(1.0)
        got = [levels_of(v) for _, v in host.toys_sent]
        rising = all(a[0] <= b[0] and a[1] <= b[1] for a, b in zip(got, got[1:]))
        check("resumed toys rise in steps and end where they were",
              len(got) > 3 and got[0][0] < 10 and got[-1] == (10, 4) and rising and len(set(got)) == len(got),
              str(got))
        check("a pattern's other bytes stay", all(base64.b64decode(v)[4:] == bytes([100, 0, 0, 0])
                                                    for _, v in host.toys_sent), "")
        # the script's own command during the ramp ends it
        await ws.send_json({"type": "bye"})
        await asyncio.sleep(0.3)
        ws, _ = await connect(lauth)
        await ws.close()
        await asyncio.sleep(0.3)
        await svc.discard(lrec["id"])
        ws, _ = await connect(lauth)
        await ws.send_json({"type": "toys", "to": "v1", "v": vibe(10, 4)})
        await until(ws, "result")
        await ws.close()
        await asyncio.sleep(0.3)
        ws, _ = await connect(lauth)
        await until(ws, "held")
        host.toys_sent.clear()
        await ws.send_json({"type": "resume"})
        await until(ws, "result")
        await asyncio.sleep(0.2)
        await ws.send_json({"type": "toys", "to": "v1", "v": vibe(2, 2)})
        await until(ws, "result")
        n = len(host.toys_sent)
        await asyncio.sleep(0.8)
        check("the script's own toy command ends the ramp",
              len(host.toys_sent) == n and not svc._toy_ramps,
              str([levels_of(v) for _, v in host.toys_sent]))
        await ws.send_json({"type": "bye"})
        await asyncio.sleep(0.3)
        await svc.discard(lrec["id"])

        # E-stim from a script is never given back on resume: it only plays while its Guide keeps saying it
        estim = base64.b64encode(bytes([0x51, 20, 20, 0x76, 128])).decode()
        ws, _ = await connect(lauth)
        await ws.send_json({"type": "toys", "to": "v1", "v": estim})
        await until(ws, "result")
        await ws.close()
        await asyncio.sleep(0.3)
        ws, _ = await connect(lauth)
        await until(ws, "held")
        host.toys_sent.clear()
        await ws.send_json({"type": "resume"})
        await until(ws, "result")
        await asyncio.sleep(0.5)
        check("an E-stim set is not given back on resume",
              not any(base64.b64decode(v)[:1] == b"\x51" for _, v in host.toys_sent), str(host.toys_sent))
        await ws.send_json({"type": "bye"})
        await asyncio.sleep(0.3)
        await svc.discard(lrec["id"])

        # a drop, then a new state instead of resume
        ws, _ = await connect(lauth)
        await ws.send_json({"type": "set", "path": "fx.fade", "value": 0.9})
        await until(ws, "result")
        await ws.close()
        await asyncio.sleep(0.3)
        check("held again", lrec["id"] in svc.held, "")
        ws, _ = await connect(lauth)
        await ws.send_json({"type": "set", "path": "fx.fade", "value": 0.4})
        await until(ws, "result")
        check("a new state discards what was held", not svc.held, "")
        await ws.close()
        await asyncio.sleep(0.3)
        await svc.discard(lrec["id"])

        # a watcher that never acted leaves nothing behind
        ws, _ = await connect(lauth)
        await ws.close()
        await asyncio.sleep(0.3)
        check("a client that only watched isn't a drop", not svc.held, "")

        # the Guide's controls
        ws, _ = await connect(auth)
        check("a client is listed", [c["name"] for c in svc.summary()["clients"]] == ["Breathing"], "")
        await svc.disconnect(rec["id"])
        await asyncio.sleep(0.2)
        check("the Guide can send it away, without a fade", not svc.conns and not svc.held, "")

        ws, _ = await connect(lauth)
        await ws.send_json({"type": "set", "path": "mix.master", "value": 0.5})
        await until(ws, "result")
        await svc.revoke(lrec["id"])
        await asyncio.sleep(0.2)
        code, r = await post({"type": "set", "path": "mix.master", "value": 1}, lauth)
        check("a revoked token stops working at once", code == 401 and not svc.held, str(code))

        # the client library, from a thread as a script would be
        import hivesight_client
        ct, crec = store.create("Script", api.DEFAULT_SCOPES)

        def script():
            out = {}
            with hivesight_client.Guide(base.replace("http://", ""), token=ct) as g:
                out["vessels"] = [v["id"] for v in g.vessels]
                out["set"] = g.set("mix.master", 0.25)["ok"]
                out["kw"] = g.set(path="mix.master", value=0.5)["ok"]
                out["state"] = g.state()["fx"]
                try:
                    g.set("photic.on", True)
                    out["refused"] = False
                except hivesight_client.CueRefused as e:
                    out["refused"] = "light_pulse" in str(e)
                out["method"] = callable(g.take)
            return out
        out = await asyncio.to_thread(script)
        check("the client library: commands are methods, refusals raise", out["vessels"] == ["v1"] and out["set"]
              and out["kw"] and out["refused"] and out["method"] and seen[-1]["value"] == 0.5, str(out))
        await asyncio.sleep(0.3)
        check("and leaving it is saying goodbye", crec["id"] not in svc.held, "")
        _, bad = await asyncio.to_thread(lambda: (None, _bad_token(hivesight_client, base)))
        check("a wrong token is said so", "token" in bad, bad)

        # scheduling ahead, and the cap
        d.reset_clock()
        code, r = await post({"type": "set", "path": "mix.master", "value": 0.2, "in": 0.1})
        check("a cue can be sent ahead", code == 200 and "id" in r, str(r))
        await svc.set_mode("off")
        check("switching scripts off drops what clients had waiting and the listener", not d.pending(), "")
        try:
            async with http.get(base + "/api/state", headers=auth) as r:
                up = True
        except aiohttp.ClientError:
            up = False
        check("and nothing listens", not up, "")

        # the network: TLS
        key, cert = str(tmp / "k.pem"), str(tmp / "c.pem")
        made = subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", key, "-out",
                               cert, "-days", "1", "-subj", "/CN=test"], capture_output=True).returncode == 0
        if made:
            svc.cert, svc.key, svc.tls_port = cert, key, 0
            await svc.set_mode("network")
            port = svc.summary()["tls_port"]
            fp = svc.fingerprint()
            check("the network tier has a port and a fingerprint", port and len(fp) == 64, f"{port} {fp[:8]}")
            async with http.get(f"https://127.0.0.1:{port}/api/state", headers=auth,
                                ssl=aiohttp.Fingerprint(bytes.fromhex(fp))) as r:
                check("a client that pins the fingerprint connects", r.status == 200, str(r.status))
            try:
                async with http.get(f"https://127.0.0.1:{port}/api/state", headers=auth) as r:
                    ok = False
            except (aiohttp.ClientError, ssl.SSLError):
                ok = True
            check("one that doesn't can't", ok, "")
        await svc.set_mode("off")
