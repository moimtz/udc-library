"""Where the AI work runs: CPU or GPU. One broker for the whole service, so every task shares the same rules.

DEVICE_MODE (config.py, or the environment variable UDC_AI_DEVICE):

  cpu   Never touch the GPU. The default: on a shared PC the GPU belongs to its owner.

  auto  Use the GPU only while nobody else is using it, and never more than GPU_MAX_MEMORY_GB of it.
        Before each piece of work (each chunk of texts) the broker looks at the card:
          - other programs hold more than GPU_OTHERS_MAX_GB of its memory (or, with GPU_YIELD_TO_PROCESSES = 1,
            the driver lists any other process on it), or
          - it is busier than GPU_BUSY_UTILIZATION % (not counted while our own model is on it: that use is ours), or
          - there is not enough free memory for the task (+ GPU_MIN_FREE_GB of margin)
        -> that piece runs on the CPU. When the GPU is free again, the next piece goes back to it.
        So the owner's programs always get the card first: at most one short chunk of ours runs on it
        when they start (see GPU_CHUNK in config.py).

  gpu   Use the GPU whenever there is one (your own server): all of it, no checks. CPU only when the
        PC has no CUDA GPU.

The process also runs with a lower priority (LOW_PRIORITY), so on the CPU the PC's owner comes first too.

Needs a PyTorch build with CUDA for "auto" and "gpu" (see ai/README.md). Without it every mode is "cpu".
NVML (the package nvidia-ml-py) is optional: with it the broker also sees the other programs' processes and
the card's utilization; without it, it judges by the memory the others take.
"""
from __future__ import annotations

import os
import sys
import threading

import config

MODES = ("cpu", "auto", "gpu")


def _mode() -> str:
    m = (os.environ.get("UDC_AI_DEVICE") or getattr(config, "DEVICE_MODE", "cpu") or "cpu").strip().lower()
    return m if m in MODES else "cpu"


class DeviceBroker:
    def __init__(self, mode: str | None = None):
        self.mode = (mode or _mode()).lower()
        if self.mode not in MODES:
            self.mode = "cpu"
        self.index = int(getattr(config, "GPU_INDEX", 0))
        self.max_gb = float(getattr(config, "GPU_MAX_MEMORY_GB", 2.0))
        self.busy_util = float(getattr(config, "GPU_BUSY_UTILIZATION", 10))
        self.min_free_gb = float(getattr(config, "GPU_MIN_FREE_GB", 1.0))
        self.others_max_gb = float(getattr(config, "GPU_OTHERS_MAX_GB", 1.0))
        self.yield_to_processes = bool(getattr(config, "GPU_YIELD_TO_PROCESSES", 0))
        self.lock = threading.Lock()
        self.last = "cpu"          # the device of the last decision
        self.reason = "not checked yet"
        self._torch = None
        self._nvml = None
        self._capped = False

    # ------------------------------------------------------------------ the card
    def torch(self):
        """torch, imported only when a GPU mode needs it (cpu mode never imports it here)."""
        if self._torch is None:
            try:
                import torch
                self._torch = torch
            except ImportError:
                self._torch = False
        return self._torch or None

    def cuda(self) -> bool:
        t = self.torch()
        return bool(t and t.cuda.is_available() and self.index < t.cuda.device_count())

    def device_name(self) -> str:
        return f"cuda:{self.index}"

    def _nvml_handle(self):
        if self._nvml is None:
            try:
                import pynvml
                pynvml.nvmlInit()
                self._nvml = (pynvml, pynvml.nvmlDeviceGetHandleByIndex(self.index))
            except Exception:  # noqa: BLE001  (not installed, no driver, no such card)
                self._nvml = False
        return self._nvml or None

    def card(self) -> dict:
        """What the card says now: total/free memory, our share, utilization, other programs' processes."""
        info = {"available": self.cuda()}
        if not info["available"]:
            return info
        t = self.torch()
        free, total = t.cuda.mem_get_info(self.index)
        ours = t.cuda.memory_reserved(self.index)
        info.update(name=t.cuda.get_device_name(self.index), total_gb=total / 1e9, free_gb=free / 1e9,
                    ours_gb=ours / 1e9, others_gb=max(0.0, (total - free - ours) / 1e9))
        nv = self._nvml_handle()
        if nv:
            pynvml, h = nv
            try:
                info["utilization"] = pynvml.nvmlDeviceGetUtilizationRates(h).gpu
            except Exception:  # noqa: BLE001
                pass
            try:
                me = os.getpid()
                info["other_processes"] = [p.pid for p in pynvml.nvmlDeviceGetComputeRunningProcesses(h)
                                           if p.pid != me]
            except Exception:  # noqa: BLE001
                pass
        return info

    # ------------------------------------------------------------------ decisions
    def gpu_free(self, need_gb: float) -> tuple[bool, str]:
        """For "auto": can a task that needs need_gb run on the GPU now without disturbing anyone?"""
        c = self.card()
        if not c.get("available"):
            return False, "no CUDA GPU (or PyTorch without CUDA)"
        # on Windows (WDDM) this list has the desktop's processes too: used only when asked (GPU_YIELD_TO_PROCESSES)
        if self.yield_to_processes and c.get("other_processes"):
            return False, (f"another process is on the GPU (process {c['other_processes'][0]}; "
                           f"GPU_YIELD_TO_PROCESSES = 1)")
        if c.get("others_gb", 0) > self.others_max_gb:
            return False, f"another program holds {c['others_gb']:.1f} GB of the GPU"
        # The utilization is the whole card's, ours included: while our model is on the card (between chunks of a
        # job) it is mostly our own work, so it does not count. The owner's agent still shows by its memory (above),
        # and between jobs we hold nothing (off_gpu), so the next job checks the utilization again.
        if c.get("utilization", 0) > self.busy_util and c.get("ours_gb", 0) < 0.01:
            return False, f"the GPU is busy ({c['utilization']} %)"
        if need_gb > self.max_gb:
            return False, f"the task needs {need_gb:.1f} GB, more than GPU_MAX_MEMORY_GB ({self.max_gb:g})"
        # what we already hold counts as ours to use
        if c["free_gb"] + c.get("ours_gb", 0) < need_gb + self.min_free_gb:
            return False, f"not enough free GPU memory ({c['free_gb']:.1f} GB)"
        return True, "the GPU is free"

    def choose(self, need_gb: float = 0.0, cpu_ok: bool = True) -> str:
        """"cpu" or "cuda:N" for the next piece of work of a task that needs need_gb on the GPU."""
        with self.lock:
            if self.mode == "cpu":
                dev, why = "cpu", "DEVICE_MODE = cpu"
            elif self.mode == "gpu":
                dev, why = (self.device_name(), "DEVICE_MODE = gpu") if self.cuda() else ("cpu", "no CUDA GPU")
            else:
                ok, why = self.gpu_free(need_gb)
                dev = self.device_name() if ok else "cpu"
                if dev != "cpu":
                    self._cap()
            if dev == "cpu" and not cpu_ok:
                why += " (this task cannot run on the CPU: it waits)"
            if dev != self.last or why != self.reason:
                print(f"[device] {dev}: {why}", file=sys.stderr)
            self.last, self.reason = dev, why
            return dev

    def fell_back(self, why: str) -> None:
        """A task's GPU work failed and it moved to the CPU: /health and the log say so."""
        with self.lock:
            self.last, self.reason = "cpu", why
        print(f"[device] cpu: {why}", file=sys.stderr)

    def _cap(self) -> None:
        """auto: PyTorch never reserves more than GPU_MAX_MEMORY_GB of the card."""
        if self._capped:
            return
        t = self.torch()
        try:
            total = t.cuda.get_device_properties(self.index).total_memory / 1e9
            t.cuda.set_per_process_memory_fraction(min(1.0, self.max_gb / total), self.index)
            self._capped = True
        except Exception as e:  # noqa: BLE001
            print(f"[device] could not cap the GPU memory: {e}", file=sys.stderr)

    def release(self) -> None:
        """Give the cached GPU memory back to the card (after a model is unloaded)."""
        t = self._torch
        if t and self.mode != "cpu" and t.cuda.is_available():
            t.cuda.empty_cache()

    def status(self) -> dict:
        out = {"mode": self.mode, "device": self.last, "reason": self.reason}
        if self.mode != "cpu":
            c = self.card()
            out["gpu"] = {k: (round(v, 2) if isinstance(v, float) else v) for k, v in c.items()}
            if "other_processes" in c:          # on Windows, dozens of desktop processes: just how many
                out["gpu"]["other_processes"] = len(c["other_processes"])
        return out


def lower_priority() -> None:
    """The service yields the CPU to the PC's owner (LOW_PRIORITY in config.py)."""
    if not getattr(config, "LOW_PRIORITY", True):
        return
    try:
        if sys.platform == "win32":
            import ctypes
            BELOW_NORMAL = 0x00004000
            ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), BELOW_NORMAL)
        else:
            os.nice(10)
    except Exception:  # noqa: BLE001
        pass


_broker: DeviceBroker | None = None


def broker() -> DeviceBroker:
    """The service's broker (one per process)."""
    global _broker
    if _broker is None:
        _broker = DeviceBroker()
    return _broker
