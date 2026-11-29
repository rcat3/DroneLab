"""Background jobs for generators that take a long time (a video from a picture can take most of an hour).

A job is a generator's command started apart from the server: its own process group, its output in a log file,
its exit code in a file, and a record of it on disk. So the AI's call returns at once with a job id; the job goes
on if the server is restarted; and the next time anything looks (`job_status`, or any other tool call) a job that
has finished has its file put in place and, if it was asked for with a draft, added to that draft.

    {work}/jobs/<id>.json   the record (status, pid, paths, what was asked, result or error)
    {work}/jobs/<id>.log    what the command printed
    {work}/jobs/<id>.exit   its exit code, written by the small shell that runs it

The command is run as `sh -c '"$@"; echo $? > "$0"' <exit file> <argv...>`: the arguments reach it as they are
(nothing is parsed by the shell), and the shell is only there to record how it ended. Linux and macOS.
"""
from __future__ import annotations

import json
import os
import secrets
import signal
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Callable

import assets
from authoring import Options
from recording import RecordingError

MAX_RUNNING = 2
LOG_TAIL = 8
KEEP_FINISHED = 40


def alive(pid: int) -> bool:
    """Whether [pid] is a running process (one that has ended but not been collected by its parent doesn't count)."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    try:
        with open(f"/proc/{pid}/stat") as f:
            return f.read().rpartition(")")[2].split()[0] != "Z"
    except (OSError, IndexError):
        return True


def tail(path: Path, n: int = LOG_TAIL) -> list[str]:
    try:
        lines = path.read_text(errors="replace").replace("\r", "\n").splitlines()
    except OSError:
        return []
    return [x[-300:] for x in lines if x.strip()][-n:]


class Jobs:
    def __init__(self, o: Options, now: Callable[[], float] = time.time, on_done: Callable[[dict], None] | None = None):
        self.o, self.now, self.on_done = o, now, on_done
        self.dir = o.work_dir / "jobs"
        self._procs: dict[str, subprocess.Popen] = {}

    # ---- records
    def _path(self, jid: str, ext: str = "json") -> Path:
        return self.dir / f"{jid}.{ext}"

    def _save(self, job: dict) -> None:
        self.dir.mkdir(parents=True, exist_ok=True)
        tmp = self._path(job["id"], "json.tmp")
        tmp.write_text(json.dumps(job, indent=1, ensure_ascii=False))
        tmp.replace(self._path(job["id"]))

    def _load(self, jid: str) -> dict:
        try:
            return json.loads(self._path(jid).read_text())
        except (OSError, ValueError):
            raise RecordingError(f"no job {jid!r} (job_status lists them)") from None

    def all(self) -> list[dict]:
        if not self.dir.is_dir():
            return []
        out = []
        for p in sorted(self.dir.glob("*.json")):
            try:
                out.append(json.loads(p.read_text()))
            except (OSError, ValueError):
                continue
        return out

    # ---- starting
    def start(self, plan: dict, draft: str | None) -> dict:
        """Starts the generator planned by assets.plan_generator and returns its record."""
        if sys.platform == "win32":
            raise RecordingError("background jobs need Linux or macOS")
        g = plan["gen"]
        self.refresh()
        running = [j for j in self.all() if j["status"] == "running"]
        for j in running:
            if j["generator"] == g.name and j["values"] == plan["values"]:
                return {**self.describe(j), "already_running": True}
        if len(running) >= MAX_RUNNING:
            raise RecordingError(f"{len(running)} jobs are running already (job_status; cancel_job stops one)")
        r = assets.reserve(self.o, plan)
        jid = secrets.token_hex(4)
        self.dir.mkdir(parents=True, exist_ok=True)
        exit_file, log = self._path(jid, "exit"), self._path(jid, "log")
        try:
            with open(log, "wb") as logf:
                proc = subprocess.Popen(["/bin/sh", "-c", '"$@"; echo $? > "$0"', str(exit_file), *r["argv"]], stdin=subprocess.DEVNULL,
                                        stdout=logf, stderr=subprocess.STDOUT, start_new_session=True)
        except OSError as e:
            r["part"].unlink(missing_ok=True)
            raise RecordingError(f"can't start {g.name}: {e}") from None
        self._procs[jid] = proc
        job = {"id": jid, "generator": g.name, "values": plan["values"], "status": "running", "pid": proc.pid, "started": self.now(),
               "timeout_s": g.timeout, "final": str(r["final"]), "part": str(r["part"]), "draft": draft}
        self._save(job)
        return self.describe(job)

    # ---- following
    def refresh(self) -> list[dict]:
        """Looks at every running job. Returns the jobs that have just finished."""
        done = []
        for job in self.all():
            if job["status"] != "running":
                continue
            before = job["status"]
            self._look(job)
            if job["status"] != before:
                if job["status"] == "done" and self.on_done:
                    self.on_done(job)                     # (it may add what the job made to its draft)
                self._save(job)
                done.append(job)
        self._tidy()
        return done

    def _look(self, job: dict) -> None:
        jid = job["id"]
        proc = self._procs.get(jid)
        if proc is not None:
            proc.poll()                                   # reaps it if it has ended
        exit_file = self._path(jid, "exit")
        if exit_file.exists():
            try:
                code = int(exit_file.read_text().strip())
            except ValueError:
                code = -1
            self._procs.pop(jid, None)
            if code == 0:
                self._complete(job)
            else:
                self._fail(job, f"the command ended with status {code}")
            return
        if not alive(job["pid"]) or (proc is not None and proc.returncode is not None):
            self._procs.pop(jid, None)
            self._fail(job, "the command stopped without finishing")
            return
        if self.now() - job["started"] > job["timeout_s"]:
            self._kill(job)
            self._fail(job, f"over its time limit ({job['timeout_s']:g} s): stopped")

    def _complete(self, job: dict) -> None:
        try:
            job["result"] = assets.finish_generator(self.o, job["generator"], job["values"], Path(job["final"]), Path(job["part"]))
            job["status"] = "done"
        except RecordingError as e:
            self._fail(job, str(e))
            return
        job["finished"] = self.now()

    def _fail(self, job: dict, why: str) -> None:
        Path(job["part"]).unlink(missing_ok=True)
        job["status"], job["error"], job["finished"] = "failed", why, self.now()
        job["log_tail"] = tail(self._path(job["id"], "log"))

    def _kill(self, job: dict) -> None:
        try:
            os.killpg(job["pid"], signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            return
        proc = self._procs.get(job["id"])
        for _ in range(30):
            if proc is not None:
                proc.poll()
            if not alive(job["pid"]) or (proc is not None and proc.returncode is not None):
                return
            time.sleep(0.1)
        try:
            os.killpg(job["pid"], signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if proc is not None:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass

    def cancel(self, jid: str) -> dict:
        job = self._load(jid)
        if job["status"] != "running":
            raise RecordingError(f"job {jid} is {job['status']}, not running")
        self._kill(job)
        self._procs.pop(jid, None)
        Path(job["part"]).unlink(missing_ok=True)
        job["status"], job["error"], job["finished"] = "cancelled", "stopped on request", self.now()
        self._save(job)
        return self.describe(job)

    def _tidy(self) -> None:
        """Old finished records and logs go: only the latest KEEP_FINISHED are kept."""
        finished = [j for j in self.all() if j["status"] != "running"]
        for j in sorted(finished, key=lambda j: j.get("finished", 0))[:-KEEP_FINISHED]:
            for ext in ("json", "log", "exit"):
                self._path(j["id"], ext).unlink(missing_ok=True)

    # ---- telling
    def describe(self, job: dict) -> dict:
        d: dict[str, Any] = {"job": job["id"], "generator": job["generator"], "status": job["status"]}
        end = job.get("finished") or self.now()
        d["elapsed_s"] = round(end - job["started"], 1)
        if job["status"] == "running":
            d["time_limit_s"] = job["timeout_s"]
            d["log_tail"] = tail(self._path(job["id"], "log"))
        if job["status"] == "done":
            d.update(job["result"])
            if job.get("media"):
                d["media"], d["added_to_draft"] = job["media"], job["draft"]
        if job["status"] in ("failed", "cancelled"):
            d["error"] = job.get("error", "")
            d["log_tail"] = job.get("log_tail", [])
        return d

    def status(self, jid: str | None) -> Any:
        self.refresh()
        if jid:
            return self.describe(self._load(jid))
        jobs = sorted(self.all(), key=lambda j: (j["status"] != "running", -j["started"]))
        return [self.describe(j) for j in jobs[:KEEP_FINISHED]] or "no jobs"
