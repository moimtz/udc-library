"""The UDC classifier as a task of the AI service (see udc_ai/service/registry.py).

Actions:
  analyze  {path, name}                          -> the record of the PDF: fields, creators, UDC suggestions...
  learn    {sha256, notation, title, file}       -> a UDC number saved by a person becomes an example (kNN) and
                                                    retrains the reranker

Models: the UDC tree, the embedding model (bge-m3, ~3-4 GB of RAM) and its index, feedback.db. The embeddings
run on the CPU or the GPU as the device broker says (DEVICE_MODE in config.py); OCR always on the CPU.
"""
from __future__ import annotations

import base64
import hashlib
import json
import re
import shutil
import time
from pathlib import Path
from types import SimpleNamespace

import numpy as np

import config
from udc_ai.service.registry import Task

SHA256 = re.compile(r"[0-9a-f]{64}")


def _sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        while chunk := fh.read(1024 * 1024):
            h.update(chunk)
    return h.hexdigest()


def _analyze(src: Path, name: str, clf, jid: str) -> dict:
    """Analiza una copia con el nombre original: el nombre es pista de título/autores (los PDF subidos
    llegan con un nombre aleatorio) y el servidor puede mover el suyo mientras tanto (Windows bloquea
    los archivos abiertos)."""
    if not src.is_file():
        raise ValueError("the file is gone (saved or discarded before the analysis started)")
    name = Path(name or src.name).name
    if not name.lower().endswith(".pdf"):
        name += ".pdf"
    work = config.SERVICE_CACHE.parent / "service_tmp" / jid
    work.mkdir(parents=True, exist_ok=True)
    try:
        path = work / name
        shutil.copyfile(src, path)
        return _analyze_copy(path, clf)
    finally:
        shutil.rmtree(work, ignore_errors=True)


_ocr_pool = None


def _read_with_ocr(path: Path):
    """read_pdf(ocr=True) en un proceso aparte: el OCR de PyMuPDF (Tesseract) no suelta el GIL y congela
    todo el proceso hasta ~25 s por página, así que el servicio dejaba de contestar y el servidor daba el
    análisis por perdido. Un proceso hijo persistente (se crea la primera vez; se rehace si muere)."""
    global _ocr_pool
    from concurrent.futures import ProcessPoolExecutor
    from concurrent.futures.process import BrokenProcessPool
    from udc_ai.documents.pdfio import read_pdf
    for attempt in (1, 2):
        if _ocr_pool is None:
            _ocr_pool = ProcessPoolExecutor(max_workers=1)
        try:
            return _ocr_pool.submit(read_pdf, str(path), True).result()
        except BrokenProcessPool:
            _ocr_pool = None
            if attempt == 2:
                raise


def _analyze_copy(path: Path, clf) -> dict:
    from udc_ai.cli import process
    from udc_ai.documents.pdfio import read_pdf
    pdf = read_pdf(path, ocr=False)
    if pdf.scanned:
        pdf = _read_with_ocr(path)              # OCR solo cuando hace falta
    args = SimpleNamespace(ocr=pdf.ocr_used, ner=False, offline=False, verify=False, llm=False)
    rec = process(path, clf, args, pdf=pdf)
    sha256 = write_cache(rec, _sha256(path), path.name)
    cl = rec["classification"]
    cl.pop("_doc_embedding", None)          # the server does not need them: they stay in the cache
    cl.pop("_candidates", None)
    rec["sha256"] = sha256
    return rec


def write_cache(rec: dict, sha256: str, file: str) -> str:
    """What `learn` needs of an analysed PDF (its embedding and candidates), under data/service_cache/<sha256>.json.
    The service writes it when the app analyses a PDF; `run` writes it too, so a PDF classified from the console
    (bulk import) is learnt from when a person later confirms its UDC in the app. `rec` is not changed."""
    cl = rec["classification"]
    cache = {"sha1": rec["sha1"], "sha256": sha256, "file": file,
             "title": rec["fields"].get("title", {}).get("value", ""),
             "emb": cl.get("_doc_embedding"), "candidates": cl.get("_candidates", []),
             "suggested": [s["udc"] for s in cl.get("suggestions", [])], "ts": time.time()}
    config.SERVICE_CACHE.mkdir(parents=True, exist_ok=True)
    (config.SERVICE_CACHE / f"{sha256}.json").write_text(json.dumps(cache, ensure_ascii=False), encoding="utf-8")
    return sha256


def _learn(p: dict, tree, fb, clf) -> dict:
    """Como `review`: la UDC guardada por una persona se vuelve ejemplo (kNN) y reentrena el reranker."""
    from udc_ai.tasks.udc_classify.feedback import Reranker
    from udc_ai.tasks.udc_classify.notation import components, validate
    sha256 = str(p.get("sha256") or "").lower()
    notation = str(p.get("notation") or "").strip()
    if not SHA256.fullmatch(sha256):
        raise ValueError("sha256 no válido")
    f = config.SERVICE_CACHE / f"{sha256}.json"
    if not f.exists():
        return {"learned": False, "reason": "not analysed"}
    c = json.loads(f.read_text(encoding="utf-8"))
    if not c.get("emb"):
        return {"learned": False, "reason": "no text to learn from"}
    bad = [m for lv, m in validate(notation, tree) if lv == "error"]
    if bad:
        return {"learned": False, "reason": "invalid notation: " + "; ".join(bad)}
    row = fb.db.execute("SELECT notation FROM docs WHERE sha1=?", (c["sha1"],)).fetchone()
    if row and row[0] == notation:
        return {"learned": False, "reason": "already learned"}

    def bare(s):
        return re.sub(r"\s", "", s)

    same = [i for i, s in enumerate(c["suggested"], 1) if bare(s) == bare(notation)]
    rank = same[0] if same else 0                       # 1..3 = era una sugerencia; 0 = otra
    comp = components(notation)
    emb = np.frombuffer(base64.b64decode(c["emb"]), dtype=np.float32)
    fb.add(c["sha1"], p.get("file") or c["file"], p.get("title") or c["title"], emb, notation,
           comp.get("main", []), {k: comp.get(k, []) for k in ("lang", "form", "place", "time")},
           c["candidates"], c["suggested"], rank)
    info = fb.train_reranker()
    if info.get("trained"):
        clf.reranker = Reranker.load()
    return {"learned": True, "rank": rank, "examples": fb.count(), "reranker": info}


def _load_model(model) -> SimpleNamespace:
    """Árbol, modelo de embeddings, índice y feedback.db (~40 s, ~3-4 GB)."""
    from udc_ai.tasks.udc_classify.classify import Classifier
    from udc_ai.cli import _load
    from udc_ai.tasks.udc_classify.feedback import Feedback, Reranker
    t0 = time.time()
    tree, emb, idx = _load(model)
    fb = Feedback()
    clf = Classifier(tree, idx, emb, feedback=fb, reranker=Reranker.load())
    print(f"Modelo cargado ({time.time() - t0:.0f} s, {fb.count()} ejemplos aprendidos).")
    return SimpleNamespace(tree=tree, fb=fb, clf=clf)


# --------------------------------------------------------------------------- the task
def _load(options: dict) -> SimpleNamespace:
    return _load_model(options.get("model"))


def _unload(m) -> None:
    """Before the models are dropped, and after each job in auto: the embeddings back on the CPU, no GPU memory
    left taken."""
    emb = getattr(m.clf, "embedder", None)
    if emb is not None and hasattr(emb, "release"):
        emb.release()


def _act_analyze(m, payload: dict, jid: str) -> dict:
    return _analyze(Path(payload["path"]), payload.get("name", ""), m.clf, jid)


def _act_learn(m, payload: dict, jid: str) -> dict:
    return _learn(payload, m.tree, m.fb, m.clf)


TASK = Task(
    name="udc_classify",
    description="Reads a PDF, finds its bibliographic data and proposes UDC numbers; learns from saved ones.",
    load=_load,
    unload=_unload,
    off_gpu=_unload,
    actions={"analyze": _act_analyze, "learn": _act_learn},
    gpu_memory_gb=float(getattr(config, "EMBEDDING_GPU_GB", 1.5)),
    runs_on_cpu=True,
)
