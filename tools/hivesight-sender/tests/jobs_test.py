"""Background jobs for slow generators: start, follow, finish, fail, cancel, time out, survive a restart."""
from __future__ import annotations

import io
import json
import os
import sys
import tempfile
import time
from pathlib import Path

import assets
import hivesight_author_mcp as srv
import jobs
from authoring import Options
from recording import RecordingError

SCRIPT = '''import sys, time, json, os
from PIL import Image
a = sys.argv[1:]
mode, secs, out = a[0], float(a[1]), a[-1]
open(out + ".args", "w").write(json.dumps(a))
print("starting", flush=True)
for i in range(int(secs * 10)):
    time.sleep(0.1)
    if i % 5 == 0:
        print(f"step {i}", flush=True)
if mode == "fail":
    print("it broke", file=sys.stderr, flush=True)
    sys.exit(3)
if mode == "nothing":
    sys.exit(0)
Image.new("RGB", (32, 32), (0, 0, 255)).save(out, "PNG")
print("done", flush=True)
'''


def raises(fn, *a, **kw):
    try:
        fn(*a, **kw)
    except RecordingError as e:
        return str(e)
    return None


def wait(fn, secs=15.0):
    end = time.time() + secs
    while time.time() < end:
        r = fn()
        if r:
            return r
        time.sleep(0.1)
    return None


def run(check):
    if sys.platform == "win32":
        return
    work = Path(tempfile.mkdtemp(prefix="jobstest"))
    gen = work / "gen.py"
    gen.write_text(SCRIPT)

    def cfg(slow=True, timeout=None):
        g = {"description": "a slow thing", "extension": "png", "slow": slow,
             "command": [sys.executable, str(gen), "{mode}", "{seconds}", "{out}"],
             "params": {"mode": {"description": "ok, fail or nothing", "default": "ok"},
                        "seconds": {"description": "how long", "default": "1"}}}
        if timeout:
            g["timeout"] = timeout
        p = work / "generators.json"
        p.write_text(json.dumps({"generators": {"slow": g, "quick": {**g, "slow": False, "description": "a quick thing"}}}))
        return p

    def opts(**kw):
        return Options(media_dirs=[work / "media"], builtin_dir=work / "nb", work_dir=work / "drafts", out_dir=work / "out",
                       generators=cfg(**kw))

    check("jobs: slow generators are marked in their description and get a long time limit",
          assets.load_generators(cfg())["slow"].timeout == 7200 and assets.load_generators(cfg())["quick"].timeout == 300
          and "slow" in assets.describe_generators(assets.load_generators(cfg()))[0]
          and "slow" not in assets.describe_generators(assets.load_generators(cfg()))[1], "")

    o = opts()
    a = srv.Author(o)
    a.call("new_draft", {"name": "d", "title": "D"})
    t0 = time.time()
    r = a.call("run_generator", {"generator": "slow", "params": {"seconds": 1.5}})
    check("jobs: a slow generator answers at once with a job that is running", time.time() - t0 < 2 and r["status"] == "running"
          and r["job"] and r["generator"] == "slow", r)
    st = wait(lambda: (lambda s: s if s["log_tail"] else None)(a.call("job_status", {"job": r["job"]})))
    check("jobs: while it runs, status shows how long it has been going and what it has printed",
          st and st["status"] == "running" and "starting" in st["log_tail"][0] and st["elapsed_s"] >= 0 and st["time_limit_s"] == 7200, st)
    check("jobs: the same request while it runs is that job, not another", a.call("run_generator", {"generator": "slow", "params": {"seconds": 1.5}}).get("already_running")
          and a.call("run_generator", {"generator": "slow", "params": {"seconds": 1.5}})["job"] == r["job"], "")
    d = wait(lambda: (lambda s: s if s["status"] != "running" else None)(a.call("job_status", {"job": r["job"]})))
    final = work / "media" / d["file"] if d and "file" in d else None
    check("jobs: when it is done the file is in generated/ and in the draft it was started for",
          d and d["status"] == "done" and final.is_file() and d["kind"] == "image" and d["media"] == "media/" + d["file"].split("/")[1]
          and d["added_to_draft"] == "d" and d["media"] in a.get("d").media, d)
    check("jobs: nothing is left half done: the part file is gone and the info is written",
          not list((work / "media" / "generated").glob("*.part*")) or all(p.name.endswith(".args") for p in (work / "media" / "generated").glob("*.part*"))
          and (work / "media" / (d["file"] + ".info.json")).is_file(), "")
    again = a.call("job_status", {"job": r["job"]})
    check("jobs: looking again changes nothing", again["status"] == "done" and again["file"] == d["file"] and len(a.get("d").media) == 1, again)
    check("jobs: asking again for what is made is the file, with no new job", a.call("run_generator", {"generator": "slow", "params": {"seconds": 1.5}})["reused"], "")

    # the args reach the command as they are, whatever they hold
    r2 = a.call("run_generator", {"generator": "slow", "params": {"seconds": 0.2, "mode": "ok; echo $(id) \"x\" 'y'"}, "background": True})
    wait(lambda: a.call("job_status", {"job": r2["job"]})["status"] != "running")
    # (the mode isn't a valid one, so it makes the picture anyway: what matters is the argument)
    seen = list((work / "media" / "generated").glob("slow-*.part.png.args"))
    got = [json.loads(p.read_text())[0] for p in seen]
    check("jobs: a value is one argument to the command whatever it holds (no shell parsing)", "ok; echo $(id) \"x\" 'y'" in got, got)

    # failure, and no file
    f = a.call("run_generator", {"generator": "slow", "params": {"mode": "fail", "seconds": 0.3}})
    f = wait(lambda: (lambda s: s if s["status"] != "running" else None)(a.call("job_status", {"job": f["job"]})))
    check("jobs: a command that fails is a failed job with its status and what it printed", f["status"] == "failed"
          and "status 3" in f["error"] and "it broke" in " ".join(f["log_tail"]), f)
    n_ = a.call("run_generator", {"generator": "slow", "params": {"mode": "nothing", "seconds": 0.2}})
    n_ = wait(lambda: (lambda s: s if s["status"] != "running" else None)(a.call("job_status", {"job": n_["job"]})))
    check("jobs: one that ends without a file says so", n_["status"] == "failed" and "no file" in n_["error"], n_)

    # a quick generator is synchronous unless asked
    q = a.call("run_generator", {"generator": "quick", "params": {"seconds": 0.2}})
    check("jobs: a generator that isn't slow still runs and waits, as before", q["kind"] == "image" and "job" not in q, q)
    qb = a.call("run_generator", {"generator": "quick", "params": {"seconds": 0.3, "mode": "ok "}, "background": True})
    check("jobs: ... unless background is asked for", qb["status"] == "running", qb)
    wait(lambda: a.call("job_status", {"job": qb["job"]})["status"] != "running")
    sw = a.call("run_generator", {"generator": "slow", "params": {"seconds": 0.2, "mode": "ok  "}, "background": False})
    check("jobs: ... and a slow one can be run and waited for", sw["kind"] == "image" and "job" not in sw, sw)

    # cancel
    c = a.call("run_generator", {"generator": "slow", "params": {"seconds": 60}})
    pid = json.loads((work / "drafts" / "jobs" / f"{c['job']}.json").read_text())["pid"]
    cc = a.call("cancel_job", {"job": c["job"]})
    check("jobs: cancelling stops the command and its part file goes", cc["status"] == "cancelled" and not jobs.alive(pid), cc)
    check("jobs: a job that isn't running can't be cancelled, and an unknown one is refused",
          "not running" in (raises(a.call, "cancel_job", {"job": c["job"]}) or "") and "no job" in (raises(a.call, "job_status", {"job": "zzzz"}) or ""), "")
    leftovers = [p.name for p in (work / "media" / "generated").glob("*.part.png")]
    check("jobs: nothing of a cancelled or failed job is left in the library", not leftovers, leftovers)

    # limits
    j1 = a.call("run_generator", {"generator": "slow", "params": {"seconds": 30, "mode": "a"}})
    j2 = a.call("run_generator", {"generator": "slow", "params": {"seconds": 30, "mode": "b"}})
    check("jobs: only two run at once", "running already" in (raises(a.call, "run_generator", {"generator": "slow", "params": {"seconds": 30, "mode": "c"}}) or ""), "")
    for j in (j1, j2):
        a.call("cancel_job", {"job": j["job"]})

    # time limit, with a clock we move
    t = [1000.0]
    o3 = opts(timeout=5)
    mgr = jobs.Jobs(o3, now=lambda: t[0])
    gens = assets.load_generators(o3.generators)
    plan = assets.plan_generator(o3, gens, "slow", {"seconds": 60}, None)
    j = mgr.start(plan, None)
    pid = json.loads((o3.work_dir / "jobs" / f"{j['job']}.json").read_text())["pid"]
    t[0] += 3
    check("jobs: within its time limit it carries on", mgr.status(j["job"])["status"] == "running", "")
    t[0] += 10
    ended = mgr.status(j["job"])
    check("jobs: past its time limit it is stopped and said to have timed out", ended["status"] == "failed" and "time limit" in ended["error"] and not jobs.alive(pid), ended)

    # a restart: a new manager finds the job and finishes it
    plan = assets.plan_generator(o3, gens, "slow", {"seconds": 1, "mode": "restart"}, None)
    s1 = jobs.Jobs(o3)
    j = s1.start(plan, None)
    s2 = jobs.Jobs(o3)
    done = wait(lambda: (lambda s: s if s["status"] != "running" else None)(s2.status(j["job"])))
    check("jobs: a job goes on and is finished by a server started after it", done and done["status"] == "done" and (o3.media_dirs[0] / done["file"]).is_file(), done)
    killed = assets.plan_generator(o3, gens, "slow", {"seconds": 60, "mode": "k"}, None)
    s3 = jobs.Jobs(o3)
    jk = s3.start(killed, None)
    os.killpg(json.loads((o3.work_dir / "jobs" / f"{jk['job']}.json").read_text())["pid"], 9)
    gone = wait(lambda: (lambda s: s if s["status"] != "running" else None)(jobs.Jobs(o3).status(jk["job"])), 5)
    check("jobs: a job whose process was killed from outside is failed, not running for ever", gone and gone["status"] == "failed" and "stopped" in gone["error"], gone)

    # the author server
    check("jobs: the job tools are offered only with generators set up",
          {"job_status", "cancel_job", "run_generator"} <= set(srv.available(o)) and not {"job_status", "cancel_job"} & set(srv.available(Options())), "")
    lines = [{"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "job_status", "arguments": {}}},
             {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "run_generator", "arguments": {"generator": "slow", "params": {"seconds": 0.3, "mode": "mcp"}}}}]
    out = io.StringIO()
    srv.serve(a, io.StringIO("\n".join(json.dumps(x) for x in lines)), out)
    rep = {x["id"]: x["result"] for x in map(json.loads, out.getvalue().splitlines())}
    check("jobs mcp: job_status lists the jobs and run_generator starts one", not rep[1]["isError"] and "elapsed_s" in rep[1]["content"][0]["text"]
          and "running" in rep[2]["content"][0]["text"], rep)
    check("jobs: the reference tells how to follow a job", "job_status" in srv.reference(o) and "background" in srv.reference(o), "")
    a.call("new_draft", {"name": "e", "title": "E"})
    k = a.call("run_generator", {"generator": "slow", "params": {"seconds": 0.3, "mode": "other"}})
    a.call("new_draft", {"name": "f", "title": "F"})
    done = wait(lambda: (lambda s: s if s["status"] != "running" else None)(a.call("job_status", {"job": k["job"]})))
    check("jobs: a job's file goes to the draft it was started for, not the one that is current by then",
          done["media"] in a.get("e").media and done["added_to_draft"] == "e", done)
    a.get("f")
    check("jobs: ... and finishing it doesn't turn the AI to that draft", a.call("job_status", {})[0]["status"] in ("done", "failed", "running")
          and a.last == "f", a.last)
