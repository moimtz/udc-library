"""The device broker (CPU / GPU) and the registry of tasks, with a fake graphics card (no GPU needed)."""
import types
import unittest

import config
from udc_ai.service import devices, registry


class FakeCuda:
    def __init__(self, available=True, total=8e9, free=7e9, ours=0.0):
        self.available, self.total, self.free, self.ours = available, total, free, ours
        self.fraction = None
        self.emptied = 0

    def is_available(self):
        return self.available

    def device_count(self):
        return 1 if self.available else 0

    def mem_get_info(self, i):
        return self.free, self.total

    def memory_reserved(self, i):
        return self.ours

    def get_device_name(self, i):
        return "Fake GPU"

    def get_device_properties(self, i):
        return types.SimpleNamespace(total_memory=self.total)

    def set_per_process_memory_fraction(self, f, i):
        self.fraction = f

    def empty_cache(self):
        self.emptied += 1


def broker(mode, cuda=None, nvml=None):
    b = devices.DeviceBroker(mode)
    b._torch = types.SimpleNamespace(cuda=cuda) if cuda else False
    b._nvml = nvml if nvml is not None else False
    return b


def fake_nvml(util=0, pids=()):
    nv = types.SimpleNamespace(
        nvmlDeviceGetUtilizationRates=lambda h: types.SimpleNamespace(gpu=util),
        nvmlDeviceGetComputeRunningProcesses=lambda h: [types.SimpleNamespace(pid=p) for p in pids])
    return (nv, object())


class DeviceModes(unittest.TestCase):
    def test_cpu_never_touches_the_gpu(self):
        b = devices.DeviceBroker("cpu")
        self.assertEqual(b.choose(1.0), "cpu")
        self.assertIsNone(b._torch)                 # torch was not even imported

    def test_gpu_uses_it_whenever_there_is_one(self):
        self.assertEqual(broker("gpu", FakeCuda()).choose(1.0), "cuda:0")
        self.assertEqual(broker("gpu", FakeCuda(available=False)).choose(1.0), "cpu")
        self.assertEqual(broker("gpu").choose(1.0), "cpu")            # PyTorch without CUDA

    def test_unknown_mode_is_cpu(self):
        self.assertEqual(devices.DeviceBroker("turbo").mode, "cpu")

    def test_auto_uses_a_free_gpu_with_a_memory_cap(self):
        cuda = FakeCuda()
        b = broker("auto", cuda)
        b.max_gb = 2.0
        self.assertEqual(b.choose(1.5), "cuda:0")
        self.assertAlmostEqual(cuda.fraction, 2.0 / 8.0)             # never more than GPU_MAX_MEMORY_GB

    def test_auto_gives_way_to_other_programs(self):
        # another program holds 3 GB of the card
        self.assertEqual(broker("auto", FakeCuda(free=5e9)).choose(1.5), "cpu")
        # a process listed by the driver, when asked to give way to any (GPU_YIELD_TO_PROCESSES = 1)
        b = broker("auto", FakeCuda(), fake_nvml(pids=[1234]))
        b.yield_to_processes = True
        self.assertEqual(b.choose(1.5), "cpu")
        self.assertIn("process 1234", b.reason)
        # the card is busy
        self.assertEqual(broker("auto", FakeCuda(), fake_nvml(util=60)).choose(1.5), "cpu")
        # our own memory does not count as "others"
        self.assertEqual(broker("auto", FakeCuda(free=6e9, ours=1e9)).choose(1.5), "cuda:0")

    def test_auto_does_not_take_more_than_allowed(self):
        b = broker("auto", FakeCuda())
        b.max_gb = 1.0
        self.assertEqual(b.choose(1.5), "cpu")                        # the task needs more than the cap
        b = broker("auto", FakeCuda(total=4e9, free=4e9))
        b.min_free_gb, b.max_gb = 3.0, 4.0
        self.assertEqual(b.choose(1.5), "cpu")                        # would leave less than GPU_MIN_FREE_GB

    def test_status_says_why(self):
        b = broker("auto", FakeCuda(free=5e9))
        b.choose(1.5)
        st = b.status()
        self.assertEqual(st["mode"], "auto")
        self.assertEqual(st["device"], "cpu")
        self.assertIn("another program", st["reason"])
        self.assertEqual(st["gpu"]["name"], "Fake GPU")


class AutoOnAWindowsDesktop(unittest.TestCase):
    """On Windows (WDDM) NVML lists every process that draws on the card (dwm.exe, explorer, browsers...): auto
    decides by memory and use, not by that list. Default GPU_YIELD_TO_PROCESSES = 0."""
    DESKTOP = [1692, 4410, 5120, 7788, 9004]        # dwm.exe and other desktop processes, no compute work

    def test_only_the_desktop_on_the_card_uses_the_gpu(self):
        # 12 GB card, the desktop holds ~1.1 GB (below GPU_OTHERS_MAX_GB = 4), 0 % use: as seen on the server
        b = broker("auto", FakeCuda(total=12e9, free=10.9e9), fake_nvml(util=0, pids=self.DESKTOP))
        b.others_max_gb = 4.0
        self.assertFalse(b.yield_to_processes)
        self.assertEqual(b.choose(1.5), "cuda:0")
        self.assertEqual(b.reason, "the GPU is free")
        self.assertEqual(b.status()["gpu"]["other_processes"], len(self.DESKTOP))   # a count, not 40 pids

    def test_others_memory_over_the_limit_goes_to_the_cpu(self):
        # the owner's agent loaded: ~10.5 GB of the 12
        b = broker("auto", FakeCuda(total=12e9, free=1.5e9), fake_nvml(util=0, pids=self.DESKTOP))
        b.others_max_gb = 4.0
        self.assertEqual(b.choose(1.5), "cpu")
        self.assertIn("another program holds 10.5 GB", b.status()["reason"])

    def test_high_use_goes_to_the_cpu(self):
        b = broker("auto", FakeCuda(total=12e9, free=10.9e9), fake_nvml(util=85, pids=self.DESKTOP))
        b.others_max_gb = 4.0
        self.assertEqual(b.choose(1.5), "cpu")
        self.assertIn("busy (85 %)", b.status()["reason"])

    def test_the_setting_comes_from_the_environment(self):
        import os
        from unittest import mock
        self.assertEqual(config.GPU_YIELD_TO_PROCESSES, 0)
        with mock.patch.dict(os.environ, {"UDC_AI_GPU_YIELD_TO_PROCESSES": "1"}):
            self.assertEqual(config._env_number("UDC_AI_GPU_YIELD_TO_PROCESSES", 0), 1)


class GpuLimitsFromTheEnvironment(unittest.TestCase):
    """run_ai.bat sets UDC_AI_GPU_*: the PC's tuning, without editing the tracked config.py."""

    def test_a_set_variable_wins_and_an_empty_one_keeps_the_default(self):
        import os
        from unittest import mock
        with mock.patch.dict(os.environ, {"UDC_AI_GPU_OTHERS_MAX_GB": "2.5", "UDC_AI_GPU_BUSY_UTILIZATION": "25",
                                          "UDC_AI_GPU_MIN_FREE_GB": ""}):
            self.assertEqual(config._env_number("UDC_AI_GPU_OTHERS_MAX_GB", 1.0), 2.5)
            self.assertEqual(config._env_number("UDC_AI_GPU_BUSY_UTILIZATION", 10), 25)
            self.assertIsInstance(config._env_number("UDC_AI_GPU_BUSY_UTILIZATION", 10), int)
            self.assertEqual(config._env_number("UDC_AI_GPU_MIN_FREE_GB", 1.0), 1.0)
        with mock.patch.dict(os.environ, {"UDC_AI_GPU_MAX_MEMORY_GB": "lots"}):
            self.assertEqual(config._env_number("UDC_AI_GPU_MAX_MEMORY_GB", 2.0), 2.0)   # not a number: ignored


class EmbedderMovesBetweenDevices(unittest.TestCase):
    def test_chunks_follow_the_broker(self):
        from udc_ai.tasks.udc_classify.embed import Embedder
        import numpy as np

        class FakeModel:
            def __init__(self):
                self.moves = []

            def to(self, dev):
                self.moves.append(dev)

            def half(self):
                pass

            def float(self):
                pass

            def encode(self, texts, **kw):
                return np.ones((len(texts), 4), dtype=np.float32)

        answers = iter(["cuda:0", "cpu", "cuda:0"])
        released = []
        e = Embedder.__new__(Embedder)
        e.name, e.dummy, e.e5, e.dim, e.device, e.fixed = "fake", False, False, 4, "cpu", None
        e.model = FakeModel()
        e.broker = types.SimpleNamespace(choose=lambda **kw: next(answers), release=lambda: released.append(1))
        old = config.GPU_CHUNK
        config.GPU_CHUNK = 2
        try:
            v = e.encode(["a", "b", "c", "d", "e"])
        finally:
            config.GPU_CHUNK = old
        self.assertEqual(v.shape, (5, 4))
        self.assertEqual(e.model.moves, ["cuda:0", "cpu", "cuda:0"])   # GPU, gives way, GPU again
        self.assertEqual(released, [1])                                   # GPU memory returned when it left
        e.release()
        self.assertEqual(e.device, "cpu")


class Registry(unittest.TestCase):
    def test_the_classifier_is_registered(self):
        tasks = registry.load_enabled()
        self.assertIn("udc_classify", tasks)
        t = tasks["udc_classify"]
        self.assertEqual(sorted(t.actions), ["analyze", "learn"])
        self.assertTrue(t.runs_on_cpu)
        d = t.describe()
        self.assertEqual(d["name"], "udc_classify")
        self.assertGreater(d["gpu_memory_gb"], 0)


if __name__ == "__main__":
    unittest.main()
