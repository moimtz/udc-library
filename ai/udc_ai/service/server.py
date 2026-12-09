"""The AI service of the library:  python -m udc_ai serve   (normally through ai\\scripts\\run_ai.bat)

Runs on the same PC as the library server and listens only on 127.0.0.1 (config.SERVICE_HOST/PORT). It offers
the tasks registered in udc_ai/tasks (see service/registry.py) through one queue: one job at a time, because
the CPU and the GPU are shared. Each task's models are loaded with its first job and freed after
SERVICE_IDLE_MINUTES without use (--idle; 0 = load every task at start and keep it). Where the work runs (CPU,
GPU when free, GPU): service/devices.py, DEVICE_MODE in config.py. Contract: shared/contracts/ai_tasks.md.

  GET  /health                 {ready, loaded, error, queue, tasks, device}
  GET  /tasks                  the tasks, their actions and what they need
  POST /tasks/<task>/<action>  {payload..., meta}         -> 202 {job}
  GET  /jobs/<id>              {status: queued|running|done|error, position, loading, result | error, meta}

  Kept for the library server (v0.2): POST /jobs {path, name, meta} = udc_classify/analyze,
                                      POST /learn {...}             = udc_classify/learn.

Finished jobs are forgotten after an hour (JOB_TTL).
"""
from __future__ import annotations

import gc
import json
import queue
import re
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import config
from udc_ai.service import devices, registry

JOB_TTL = 3600
MAX_BODY = 64 * 1024


class _State:
    def __init__(self):
        self.lock = threading.Lock()
        self.jobs: dict[str, dict] = {}
        self.q: queue.Queue = queue.Queue()
        self.ready = False
        self.models: dict[str, object] = {}        # task -> its loaded state (models)
        self.used: dict[str, float] = {}           # task -> last time it worked
        self.error: str | None = None


S = _State()


# --------------------------------------------------------------------------- jobs
def _new_job(task: str, action: str, payload: dict, meta: dict) -> str:
    jid = uuid.uuid4().hex[:16]
    with S.lock:
        cut = time.time() - JOB_TTL
        for k in [k for k, j in S.jobs.items() if j["status"] in ("done", "error") and j["ended"] < cut]:
            del S.jobs[k]
        # "kind" = the action, as the library server v0.2 reads it
        S.jobs[jid] = {"id": jid, "task": task, "kind": action, "status": "queued", "meta": meta,
                       "created": time.time(), "ended": 0.0}
    S.q.put((jid, payload))
    return jid


def _position(job: dict) -> int:
    """1 = the next one. 0 if it is running or finished. Call with S.lock held."""
    if job["status"] != "queued":
        return 0
    ahead = sum(1 for j in S.jobs.values()
                if j["status"] == "running" or (j["status"] == "queued" and j["created"] < job["created"]))
    return ahead + 1


def _pending() -> int:
    with S.lock:
        return sum(1 for j in S.jobs.values() if j["status"] in ("queued", "running"))


# --------------------------------------------------------------------------- models of the tasks
def _load(task: registry.Task, options: dict):
    t0 = time.time()
    state = task.load(options)
    S.models[task.name] = state
    print(f"[{task.name}] models loaded ({time.time() - t0:.0f} s).")
    return state


def _unload(name: str) -> None:
    task, state = registry.get(name), S.models.pop(name, None)
    if task and task.unload and state is not None:
        try:
            task.unload(state)
        except Exception as e:  # noqa: BLE001
            print(f"[{name}] unload: {e}")
    gc.collect()
    devices.broker().release()
    print(f"[{name}] models freed after {config.SERVICE_IDLE_MINUTES:g} min without use.")


def _off_gpu(task, state, b) -> None:
    """auto: give the GPU back after each job. The owner's program may need almost all of it, and it may start
    while the models wait idle; the next job moves them to the GPU again (~1 s) if it is free."""
    if b.mode != "auto" or task is None or task.off_gpu is None or state is None:
        return
    try:
        task.off_gpu(state)
    except Exception as e:  # noqa: BLE001
        print(f"[{task.name}] off the GPU: {e}")
    b.release()


def _worker(a) -> None:
    """Runs the queue. Everything that touches the models (and feedback.db) lives in this thread."""
    idle = max(0.0, float(getattr(a, "idle", config.SERVICE_IDLE_MINUTES) or 0)) * 60
    options = {"model": getattr(a, "model", None)}
    try:
        tasks = registry.load_enabled()       # a broken installation shows at start, not at the first click
        if not idle:
            for t in tasks.values():
                _load(t, options)
    except Exception as e:  # noqa: BLE001
        S.error = f"{type(e).__name__}: {e}"
        print("The AI service could not start:", S.error)
        return
    b = devices.broker()
    b.status()   # in auto and gpu this starts CUDA (5 s or more) now, so the first /health answers at once
    S.ready = True
    print(f"AI service ready: {', '.join(tasks)}. Device mode: {b.mode}." +
          (f" Models load with the first job and are freed after {idle / 60:g} min without use." if idle else ""))
    while True:
        try:
            jid, payload = S.q.get(timeout=30)
        except queue.Empty:
            if idle:
                for name in [n for n, t in S.used.items() if n in S.models and time.time() - t > idle]:
                    _unload(name)
            continue
        with S.lock:
            job = S.jobs.get(jid)
            if job is None:
                continue
            job["status"] = "running"
        t0 = time.time()
        task = registry.get(job["task"])
        try:
            if task is None or job["kind"] not in task.actions:
                raise ValueError(f"unknown task or action: {job['task']}/{job['kind']}")
            state = S.models.get(task.name)
            if state is None:
                with S.lock:
                    job["loading"] = True
                try:
                    state = _load(task, options)
                finally:
                    with S.lock:
                        job.pop("loading", None)
            out = {"result": task.actions[job["kind"]](state, payload, jid)}
            status = "done"
        except Exception as e:  # noqa: BLE001
            status, out = "error", {"error": f"{type(e).__name__}: {e}"}
        S.used[job["task"]] = time.time()
        secs = round(time.time() - t0, 1)
        with S.lock:
            job.update(status=status, ended=time.time(), seconds=secs, device=b.last, **out)
        _off_gpu(task, S.models.get(job["task"]), b)
        what = Path(payload.get("path") or payload.get("file") or "").name
        print(f"[{job['task']}/{job['kind']}] {what}  {status}  ({secs} s, {b.last})" +
              (f"  {out['error']}" if status == "error" else ""))


# --------------------------------------------------------------------------- HTTP
class _Handler(BaseHTTPRequestHandler):
    server_version = "udc_ai"

    def log_message(self, *args):          # no line per request (the server polls every 2 s)
        pass

    def _send(self, code: int, obj: dict) -> None:
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/health":
            return self._send(200, {"ready": S.ready, "loaded": bool(S.models), "error": S.error,
                                    "queue": _pending(), "tasks": sorted(registry.load_enabled()),
                                    "device": devices.broker().status()})
        if self.path == "/tasks":
            return self._send(200, {"tasks": [t.describe() for t in registry.all_tasks()]})
        m = re.fullmatch(r"/jobs/([0-9a-f]{16})", self.path)
        if not m:
            return self._send(404, {"error": "not found"})
        with S.lock:
            job = S.jobs.get(m.group(1))
            if job is None:
                return self._send(404, {"error": "unknown or expired job"})
            out = {k: v for k, v in job.items() if k not in ("created", "ended")}
            out["position"] = _position(job)
        self._send(200, out)

    def do_POST(self):
        try:
            n = int(self.headers.get("Content-Length") or 0)
            if n > MAX_BODY:
                return self._send(413, {"error": "body too large"})
            body = json.loads(self.rfile.read(n) or b"{}")
            if not isinstance(body, dict):
                raise ValueError
        except ValueError:
            return self._send(400, {"error": "invalid JSON"})
        if S.error:
            return self._send(503, {"error": f"the AI service could not start: {S.error}"})
        meta = body.pop("meta", None)
        meta = meta if isinstance(meta, dict) else {}
        # the routes of the library server v0.2
        if self.path == "/jobs":
            path = str(body.get("path") or "")
            if not path or not Path(path).is_file():
                return self._send(400, {"error": "file not found"})
            payload = {"path": path, "name": str(body.get("name") or "")}
            return self._send(202, {"job": _new_job("udc_classify", "analyze", payload, meta)})
        if self.path == "/learn":
            return self._send(202, {"job": _new_job("udc_classify", "learn", body, {})})
        # any task
        m = re.fullmatch(r"/tasks/(\w+)/(\w+)", self.path)
        if m:
            task = registry.get(m.group(1))
            if task is None or m.group(2) not in task.actions:
                return self._send(404, {"error": f"unknown task or action: {m.group(1)}/{m.group(2)}"})
            if "path" in body and not Path(str(body["path"])).is_file():
                return self._send(400, {"error": "file not found"})
            return self._send(202, {"job": _new_job(task.name, m.group(2), body, meta)})
        self._send(404, {"error": "not found"})


def serve(a) -> None:
    devices.lower_priority()
    threading.Thread(target=_worker, args=(a,), daemon=True).start()
    httpd = ThreadingHTTPServer((a.host, a.port), _Handler)
    print(f"AI service on http://{a.host}:{a.port}  Ctrl+C to quit")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        pass
