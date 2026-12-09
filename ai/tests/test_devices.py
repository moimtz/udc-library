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

    def test_our_own_use_does_not_send_us_to_the_cpu(self):
        # between two chunks of a job: our model holds 1.2 GB and the card is at 94 % because of our work
        b = broker("auto", FakeCuda(total=12e9, free=9.7e9, ours=1.2e9), fake_nvml(util=94, pids=self.DESKTOP))
        b.others_max_gb = 4.0
        self.assertEqual(b.choose(1.5), "cuda:0")
        # ...but the owner's agent loading its model during the job still sends us to the CPU, by its memory
        b = broker("auto", FakeCuda(total=12e9, free=0.5e9, ours=1.2e9), fake_nvml(util=94, pids=self.DESKTOP))
        b.others_max_gb = 4.0
        self.assertEqual(b.choose(1.5), "cpu")
        self.assertIn("another program holds", b.reason)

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


class CappedCardModel:
    """A model on a card with the auto mode's cap, as on a real CUDA GPU: 2.1 GiB of fp32 weights do not fit under
    the 1.86 GiB cap (1.06 GiB in fp16 do). A failed copy leaves part of the weights on the card."""
    FP32_GIB, CAP_GIB = 2.12, 1.86

    def __init__(self, fail_encode_on_gpu=False):
        self.dtype, self.device, self.on_card_gib = "fp32", "cpu", 0.0
        self.fail_encode_on_gpu = fail_encode_on_gpu
        self.ops = []

    def _size(self):
        return self.FP32_GIB if self.dtype == "fp32" else self.FP32_GIB / 2

    def to(self, dev):
        self.ops.append(f"to {dev}")
        if dev.startswith("cuda"):
            if self._size() > self.CAP_GIB:
                self.on_card_gib = self.CAP_GIB             # copied up to the cap, then out of memory
                raise RuntimeError("CUDA out of memory. Tried to allocate 16.00 MiB")
            self.on_card_gib = self._size()
        else:
            self.on_card_gib = 0.0
        self.device = dev

    def half(self):
        self.ops.append("half")
        if self.device != "cpu" and self.on_card_gib + self._size() / 2 > self.CAP_GIB:
            raise RuntimeError("CUDA out of memory")
        self.dtype = "fp16"

    def float(self):
        self.ops.append("float")
        if self.device != "cpu" and self.on_card_gib * 2 > self.CAP_GIB:   # fp32 copy made on the card
            raise RuntimeError("CUDA out of memory")
        self.dtype = "fp32"

    def encode(self, texts, **kw):
        import numpy as np
        if self.fail_encode_on_gpu and kw.get("device", "cpu").startswith("cuda"):
            raise RuntimeError("CUDA out of memory")
        return np.ones((len(texts), 4), dtype=np.float32)


class EmbedderOnACappedCard(unittest.TestCase):
    """auto on a real GPU: the model must fit under GPU_MAX_MEMORY_GB, and any GPU failure ends on the CPU with no
    GPU memory kept (the card's owner comes first)."""

    def embedder(self, model, answers):
        from udc_ai.tasks.udc_classify.embed import Embedder
        e = Embedder.__new__(Embedder)
        e.name, e.dummy, e.e5, e.dim, e.device, e.fixed = "fake", False, False, 4, "cpu", None
        e.model = model
        self.asked, self.released, self.fell = [], [], []
        it = iter(answers)

        def choose(**kw):
            self.asked.append(1)
            return next(it)
        e.broker = types.SimpleNamespace(choose=choose, release=lambda: self.released.append(1),
                                         fell_back=self.fell.append)
        return e

    def encode(self, e, n=4):
        old = config.GPU_CHUNK
        config.GPU_CHUNK = 2
        try:
            return e.encode([str(i) for i in range(n)])
        finally:
            config.GPU_CHUNK = old

    def test_half_precision_before_the_copy_so_it_fits(self):
        m = CappedCardModel()
        e = self.embedder(m, ["cuda:0", "cuda:0"])
        self.assertEqual(self.encode(e).shape, (4, 4))
        self.assertEqual(m.ops, ["half", "to cuda:0"])
        self.assertEqual((e.device, self.fell), ("cuda:0", []))
        e.release()                                              # after the job: off the card first, then fp32
        self.assertEqual(m.ops[2:], ["to cpu", "float"])
        self.assertEqual((m.device, m.dtype, m.on_card_gib, e.device), ("cpu", "fp32", 0.0, "cpu"))
        self.assertEqual(self.released, [1])

    def test_a_failed_copy_goes_back_to_the_cpu_and_frees_the_card(self):
        m = CappedCardModel()
        e = self.embedder(m, ["cuda:0", "cuda:0"])
        old = config.GPU_HALF_PRECISION
        config.GPU_HALF_PRECISION = False                        # fp32 does not fit: the copy fails half-way
        try:
            self.assertEqual(self.encode(e).shape, (4, 4))       # the job still ends, on the CPU
        finally:
            config.GPU_HALF_PRECISION = old
        self.assertEqual((m.device, m.on_card_gib, e.device), ("cpu", 0.0, "cpu"))
        self.assertEqual(self.released, [1])
        self.assertEqual(len(self.asked), 1)                     # the rest of the job did not retry the GPU
        self.assertEqual(len(self.fell), 1)
        self.assertIn("the GPU failed (RuntimeError): ran on the CPU", self.fell[0])

    def test_a_failure_while_encoding_on_the_gpu_also_ends_on_the_cpu(self):
        m = CappedCardModel(fail_encode_on_gpu=True)
        e = self.embedder(m, ["cuda:0", "cuda:0"])
        self.assertEqual(self.encode(e).shape, (4, 4))
        self.assertEqual((m.device, m.dtype, m.on_card_gib, e.device), ("cpu", "fp32", 0.0, "cpu"))
        self.assertEqual(len(self.fell), 1)

    def test_a_cpu_failure_is_not_hidden(self):
        m = CappedCardModel()
        m.encode = lambda texts, **kw: (_ for _ in ()).throw(ValueError("bad text"))
        e = self.embedder(m, ["cpu", "cpu"])
        with self.assertRaises(ValueError):
            self.encode(e)
        self.assertEqual(self.fell, [])

    def test_the_broker_reports_the_fall_back(self):
        b = broker("auto", FakeCuda())
        self.assertEqual(b.choose(1.5), "cuda:0")
        b.fell_back("the GPU failed (OutOfMemoryError): ran on the CPU")
        st = b.status()
        self.assertEqual((st["device"], st["reason"]), ("cpu", "the GPU failed (OutOfMemoryError): ran on the CPU"))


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
