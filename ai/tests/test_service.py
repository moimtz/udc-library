"""The AI service over HTTP with a fake task: queue, jobs, /tasks, /health and the v0.2 routes."""
import json
import threading
import time
import types
import unittest
import urllib.request
from http.server import ThreadingHTTPServer

from udc_ai.service import registry, server


def call(port, method, path, body=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read())
    except urllib.error.HTTPError as e:
        return e.code, json.loads(e.read())


class Service(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        loads = []
        cls.loads = loads
        registry._tasks["echo"] = registry.Task(
            name="echo", description="Says back what it gets.",
            load=lambda opts: loads.append(1) or {"prefix": ">"},
            actions={"say": lambda st, p, jid: {"said": st["prefix"] + p.get("text", "")}})
        threading.Thread(target=server._worker, args=(types.SimpleNamespace(idle=1, model=None),),
                         daemon=True).start()
        cls.httpd = ThreadingHTTPServer(("127.0.0.1", 0), server._Handler)
        cls.port = cls.httpd.server_address[1]
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()
        for _ in range(100):
            if server.S.ready:
                break
            time.sleep(0.05)

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        registry._tasks.pop("echo", None)

    def wait(self, jid):
        for _ in range(100):
            code, job = call(self.port, "GET", f"/jobs/{jid}")
            if job["status"] in ("done", "error"):
                return job
            time.sleep(0.05)
        self.fail("the job did not finish")

    def test_a_task_runs_through_the_queue(self):
        code, r = call(self.port, "POST", "/tasks/echo/say", {"text": "hola", "meta": {"x": 1}})
        self.assertEqual(code, 202)
        job = self.wait(r["job"])
        self.assertEqual(job["status"], "done")
        self.assertEqual(job["result"], {"said": ">hola"})
        self.assertEqual(job["meta"], {"x": 1})
        self.assertEqual(job["task"], "echo")
        self.assertEqual(job["device"], "cpu")
        # the models are loaded once
        call(self.port, "POST", "/tasks/echo/say", {"text": "otra"})
        self.assertEqual(self.wait(call(self.port, "POST", "/tasks/echo/say", {})[1]["job"])["status"], "done")
        self.assertEqual(len(self.loads), 1)

    def test_tasks_and_health(self):
        code, r = call(self.port, "GET", "/tasks")
        names = [t["name"] for t in r["tasks"]]
        self.assertIn("udc_classify", names)
        code, h = call(self.port, "GET", "/health")
        self.assertTrue(h["ready"])
        self.assertEqual(h["device"]["mode"], "cpu")

    def test_unknown_task_and_v02_route(self):
        self.assertEqual(call(self.port, "POST", "/tasks/nope/say", {})[0], 404)
        self.assertEqual(call(self.port, "POST", "/tasks/echo/shout", {})[0], 404)
        # the library server v0.2 asks /jobs with a file path: a missing file is refused
        self.assertEqual(call(self.port, "POST", "/jobs", {"path": "C:/no/such.pdf"})[0], 400)


if __name__ == "__main__":
    unittest.main()


class OffTheGpuAfterEachJob(unittest.TestCase):
    """auto: the models leave the GPU when a job ends (the owner's program may need almost all of it)."""

    def run_off(self, mode, task_state="loaded"):
        moved, released = [], []
        task = registry.Task(name="t", description="", load=lambda o: None, actions={},
                             off_gpu=lambda st: moved.append(st))
        b = types.SimpleNamespace(mode=mode, release=lambda: released.append(1))
        server._off_gpu(task, task_state, b)
        return moved, released

    def test_auto_moves_the_models_and_frees_the_memory(self):
        self.assertEqual(self.run_off("auto"), (["loaded"], [1]))

    def test_cpu_and_gpu_modes_keep_them_where_they_are(self):
        self.assertEqual(self.run_off("cpu"), ([], []))
        self.assertEqual(self.run_off("gpu"), ([], []))

    def test_nothing_loaded_nothing_to_move(self):
        self.assertEqual(self.run_off("auto", task_state=None), ([], []))

    def test_the_classifier_task_gives_the_gpu_back(self):
        from udc_ai.tasks.udc_classify.task import TASK
        self.assertIsNotNone(TASK.off_gpu)
