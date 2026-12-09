"""Embeddings locales y el índice del árbol UDC. Corren en CPU o GPU según service/devices.py (DEVICE_MODE)."""
from __future__ import annotations
import hashlib
import json
import re
import unicodedata
from pathlib import Path

import numpy as np

import config


def strip_accents(s: str) -> str:
    return "".join(c for c in unicodedata.normalize("NFD", s) if unicodedata.category(c) != "Mn")


class Embedder:
    """name='dummy' => vectores hash léxicos (solo para pruebas sin descargar modelos).

    El modelo se carga en la CPU. Antes de cada trozo de textos (config.GPU_CHUNK) le pregunta al administrador
    de dispositivo dónde trabajar: con DEVICE_MODE = auto pasa a la GPU solo mientras nadie más la usa y vuelve
    a la CPU en cuanto otro programa la ocupa; con gpu la usa siempre que exista; con cpu nunca."""

    def __init__(self, name: str, device: str | None = None, broker=None):
        self.name = name
        self.dummy = name == "dummy"
        self.device = "cpu"
        if self.dummy:
            self.dim = 512
            return
        from sentence_transformers import SentenceTransformer
        from udc_ai.service import devices
        self.broker = broker or devices.broker()
        self.fixed = device if device not in (None, "", "auto") else None   # a device forced by the caller
        self.model = SentenceTransformer(name, device="cpu")
        self.model.max_seq_length = 512
        self.dim = self.model.get_sentence_embedding_dimension()
        self.e5 = "e5" in name.lower()

    def _where(self) -> str:
        if self.fixed:
            return self.fixed
        return self.broker.choose(need_gb=float(getattr(config, "EMBEDDING_GPU_GB", 1.5)), cpu_ok=True)

    def _move(self, dev: str) -> None:
        """Pasa el modelo a otro dispositivo (en la GPU, a media precisión si GPU_HALF_PRECISION)."""
        if dev == self.device:
            return
        if dev.startswith("cuda"):
            # Half precision on the CPU, before the copy: the fp32 weights (bge-m3: 2.1 GiB) do not fit under the
            # auto mode's cap (GPU_MAX_MEMORY_GB) and the copy would fail half-way.
            if getattr(config, "GPU_HALF_PRECISION", True):
                self.model.half()
            self.device = dev               # set first: if the copy fails half-way, _to_cpu() takes it all back
            self.model.to(dev)
        else:
            self._to_cpu()

    def _to_cpu(self) -> None:
        """The whole model back on the CPU in fp32, and the GPU memory back to its owner."""
        self.model.to("cpu")                # first off the card: float() there would double its memory
        self.model.float()
        self.device = "cpu"
        if not self.fixed:
            self.broker.release()

    def _gpu_failed(self, e: Exception) -> None:
        """The GPU failed (out of memory, a CUDA error): the model goes back to the CPU, which does the work."""
        self._to_cpu()
        self.broker.fell_back(f"the GPU failed ({type(e).__name__}): ran on the CPU")

    def release(self) -> None:
        """Antes de liberar el modelo: que no se quede memoria ocupada en la GPU."""
        if not self.dummy and self.device != "cpu":
            self._to_cpu()

    def encode(self, texts: list[str], role: str = "passage", batch_size: int = 16, progress: bool = False):
        if not texts:
            return np.zeros((0, self.dim), dtype=np.float32)
        if self.dummy:
            return np.stack([self._hash(t) for t in texts])
        if self.e5:
            texts = [("query: " if role == "query" else "passage: ") + t for t in texts]
        # por trozos: entre uno y otro se vuelve a decidir CPU/GPU (DEVICE_MODE = auto cede la GPU a tiempo)
        chunk = max(1, int(getattr(config, "GPU_CHUNK", 64)))
        parts = []
        gpu_ok = True                       # after a GPU failure, the rest of this call stays on the CPU
        for i in range(0, len(texts), chunk):
            dev = self._where() if gpu_ok else "cpu"

            def run():
                return self.model.encode(texts[i:i + chunk], batch_size=batch_size, normalize_embeddings=True,
                                         show_progress_bar=progress and len(texts) <= chunk,
                                         convert_to_numpy=True, device=self.device)
            try:
                self._move(dev)
                parts.append(run())
            except Exception as e:  # noqa: BLE001
                if not dev.startswith("cuda"):
                    raise
                self._gpu_failed(e)
                gpu_ok = False
                parts.append(run())
            if progress and len(texts) > chunk:
                print(f"\r  {min(i + chunk, len(texts))}/{len(texts)} ({self.device})", end="", flush=True)
        if progress and len(texts) > chunk:
            print()
        return np.concatenate(parts).astype(np.float32)

    def _hash(self, text: str) -> np.ndarray:
        v = np.zeros(self.dim, dtype=np.float32)
        for w in re.findall(r"[a-z0-9]+", strip_accents(text).lower()):
            if len(w) < 3:
                continue
            h = int(hashlib.md5(w[:5].encode()).hexdigest(), 16)
            v[h % self.dim] += 1.0 if (h >> 20) & 1 else -1.0
        n = np.linalg.norm(v)
        return v / n if n else v


def normalize(v: np.ndarray) -> np.ndarray:
    n = np.linalg.norm(v)
    return v / n if n else v


def text_hash(text: str) -> str:
    """Huella corta del texto embebido de un nodo (permite reutilizar su vector si no cambió)."""
    return hashlib.sha1(text.encode("utf-8")).hexdigest()[:16]


class UDCIndex:
    """Embeddings de todos los nodos no-rango del árbol (texto = ruta jerárquica + sinónimos + nota)."""

    def __init__(self, tree, uris: list[str], emb: np.ndarray):
        self.tree, self.uris, self.emb = tree, uris, emb
        self.pos = {u: i for i, u in enumerate(uris)}

    @classmethod
    def load_or_build(cls, tree, embedder: Embedder, cache_root: Path, force=False, progress=True):
        slug = re.sub(r"[^A-Za-z0-9_.-]+", "_", embedder.name)
        d = Path(cache_root) / slug
        d.mkdir(parents=True, exist_ok=True)
        meta_p, emb_p = d / "meta.json", d / "emb.npy"
        fp = tree.fingerprint()
        nodes = tree.indexable()
        texts = [tree.node_text(n) for n in nodes]
        hashes = [text_hash(t) for t in texts]
        old_rows: dict[str, np.ndarray] = {}
        if not force and meta_p.exists() and emb_p.exists():
            meta = json.loads(meta_p.read_text(encoding="utf-8"))
            if meta.get("fingerprint") == fp:
                return cls(tree, meta["uris"], np.load(emb_p))
            # Incremental: los nodos cuyo texto no cambió conservan su vector (mismo modelo).
            if meta.get("model") == embedder.name and meta.get("texts"):
                old = np.load(emb_p)          # en memoria (no mmap): en Windows no se puede reescribir
                pos = {u: i for i, u in enumerate(meta["uris"])}   # un archivo mapeado
                old_rows = {n.uri: old[pos[n.uri]] for n, h in zip(nodes, hashes)
                            if n.uri in pos and meta["texts"].get(n.uri) == h}
        todo = [i for i, n in enumerate(nodes) if n.uri not in old_rows]
        if progress and old_rows:
            print(f"Índice incremental: {len(old_rows)} vectores reutilizados, {len(todo)} por calcular")
        new = embedder.encode([texts[i] for i in todo], role="passage", progress=progress) if todo else None
        emb = np.zeros((len(nodes), embedder.dim if new is None else new.shape[1]), dtype=np.float32)
        for j, i in enumerate(todo):
            emb[i] = new[j]
        for i, n in enumerate(nodes):
            if n.uri in old_rows:
                emb[i] = old_rows[n.uri]
        uris = [n.uri for n in nodes]
        np.save(emb_p, emb)
        meta_p.write_text(json.dumps({"fingerprint": fp, "uris": uris, "model": embedder.name,
                                      "texts": dict(zip(uris, hashes))}), encoding="utf-8")
        return cls(tree, uris, emb)
