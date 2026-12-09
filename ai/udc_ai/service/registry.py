"""The tasks the AI service can do. Each task is a folder in udc_ai/tasks/ that declares a Task; the service
queues the jobs, loads each task's models when they are first needed and frees them after a while idle.

To add a task (another model, another kind of work):
  1. write udc_ai/tasks/<name>/task.py with   TASK = Task(name=..., load=..., actions={...}, ...)
  2. add "<name>" to ENABLED in udc_ai/tasks/__init__.py
  3. the library server asks for it with  POST /tasks/<name>/<action>  (see shared/contracts/ai_tasks.md)
"""
from __future__ import annotations

import importlib
from dataclasses import dataclass, field
from typing import Any, Callable


@dataclass
class Task:
    name: str
    description: str
    load: Callable[[dict], Any]                      # loads the models (in the worker thread) -> the state;
                                                     # gets the service's options ({'model': ...})
    actions: dict[str, Callable[[Any, dict, str], dict]]   # action -> fn(state, payload, job_id) -> result
    gpu_memory_gb: float = 0.0                       # what the task needs on the GPU (DEVICE_MODE auto / gpu)
    runs_on_cpu: bool = True                         # False = a GPU-only task: with the GPU busy it waits
    unload: Callable[[Any], None] | None = None      # frees what load() took (GPU memory...), if needed
    off_gpu: Callable[[Any], None] | None = None     # auto: after each job, moves the models to the CPU (kept
                                                     # loaded), so the GPU is held only while a job runs
    extra: dict = field(default_factory=dict)        # anything else the task wants to publish in /tasks

    def describe(self) -> dict:
        return {"name": self.name, "description": self.description, "actions": sorted(self.actions),
                "gpu_memory_gb": self.gpu_memory_gb, "runs_on_cpu": self.runs_on_cpu, **self.extra}


_tasks: dict[str, Task] = {}


def load_enabled() -> dict[str, Task]:
    """Imports udc_ai.tasks.<name>.task for every name in udc_ai.tasks.ENABLED."""
    from udc_ai import tasks
    for name in tasks.ENABLED:
        if name not in _tasks:
            mod = importlib.import_module(f"udc_ai.tasks.{name}.task")
            _tasks[name] = mod.TASK
    return _tasks


def get(name: str) -> Task | None:
    return load_enabled().get(name)


def all_tasks() -> list[Task]:
    return list(load_enabled().values())
