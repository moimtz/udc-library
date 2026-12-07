"""Evaluation protocol: folds by SHA-256, cross-validation without leakage, offline re-ranking.

The problem it solves. The classifier learns from confirmed documents (kNN votes and the reranker). If a
document is scored by a model that already learnt its own answer, the metric is optimistic: that is data
leakage. Version 1.0.0 was measured that way (feedback.db and reranker.pkl held the same 50 gold documents).

The protocol:
  1. Folds. Each document goes to fold int(sha256[:12], 16) % k. Stable (adding PDFs never moves the others),
     no list to maintain, and random enough with respect to subject, language or type.
  2. Cross-validation. For fold f, the kNN examples and the reranker come ONLY from documents of the other folds;
     every document is predicted exactly once, by a model that never saw it. The metrics pool all folds.
  3. Offline re-ranking. Reading a PDF and searching the tree takes ~1 min on a CPU, but learning only changes
     the ORDER of the candidates. results.json keeps, per document, the candidates with their features
     (_candidates) and its embedding (_doc_embedding), so each fold re-computes the kNN vote and re-ranks in
     seconds, with the same functions the classifier uses (classify.py). This is what makes it possible to
     compare settings and calibrate on a laptop.

Modes compared:
  as_run     the suggestions stored in results.json, as the run produced them (may be leaky)
  zero_shot  no learning at all: kNN vote 0, hand-set weights (DEFAULT_WEIGHTS)
  knn        kNN vote from the other folds, hand-set weights
  reranker   kNN vote + logistic regression trained on the other folds

Limits, said plainly: the candidates stored are the first KEEP_CANDIDATES of the ranking made during the run;
if that run used learning, the pool itself may carry a little of it. A run with `run --no-learning` stores a
pool that depends on nothing learnt (the clean baseline). Embedding-proposed special/common auxiliaries
(experimental) are not re-computed.
"""
from __future__ import annotations

import base64
import copy

import numpy as np

import config
from udc_ai.evaluation.evaluate import evaluate
from udc_ai.tasks.udc_classify import classify as C
from udc_ai.tasks.udc_classify.feedback import FEATURES, fit_reranker
from udc_ai.tasks.udc_classify.notation import components, compose, validate

MODES = ("zero_shot", "knn", "reranker")


def fold_of(sha256: str, k: int | None = None) -> int:
    return int(sha256[:12], 16) % (k or config.EVAL_FOLDS)


# ------------------------------------------------------------------ truth
def truth_from_reference(libros: list[dict], states=None) -> dict[str, dict]:
    """{sha1: {udc, alternatives, title, date, language, item_type, sha256, fold}} for the rows that count."""
    states = set(states or config.EVAL_STATES)
    out = {}
    for r in libros:
        if r.get("udc") and r.get("estado") in states and r.get("sha1") and r.get("sha256"):
            out[r["sha1"]] = {"udc": r["udc"], "alternatives": r.get("udc_alternativas", ""),
                              "title": r.get("title", ""), "date": r.get("date", ""),
                              "language": r.get("language", ""), "item_type": r.get("type", ""),
                              "sha256": r["sha256"], "estado": r.get("estado", "")}
    return out


def _mains(udc: str) -> list[str]:
    return components(udc).get("main", []) if udc else []


# ------------------------------------------------------------------ re-ranking one document
class Replayer:
    def __init__(self, tree):
        self.tree = tree

    def _emb(self, r):
        e = r["classification"].get("_doc_embedding")
        return np.frombuffer(base64.b64decode(e), dtype=np.float32) if e else None

    def neighbors(self, emb, examples: list[tuple[np.ndarray, list[str]]]):
        """Like Feedback.neighbors, from an in-memory list of (embedding, main codes)."""
        out = []
        for e, codes in examples:
            s = float(np.dot(e, emb))
            if s >= config.KNN_MIN_SIM:
                out.append((s, codes))
        return sorted(out, key=lambda x: -x[0])[:config.KNN_K]

    def rows(self, r, examples, use_knn: bool):
        """[(node, feats)] of the stored candidates, with the kNN vote recomputed from `examples`."""
        t = self.tree
        emb = self._emb(r)
        vote = C.knn_vote_fn(t, self.neighbors(emb, examples)) if (use_knn and emb is not None and examples) \
            else (lambda n: 0.0)
        out = []
        for c in r["classification"].get("_candidates", []):
            n = t.get(c["code"])
            if n is None:
                continue
            f = {k: float(c["feats"].get(k, 0.0)) for k in FEATURES}
            f["knn"] = float(vote(n))
            out.append((n, f))
        return out

    def suggest(self, r, examples, mode: str, model=None) -> list[dict]:
        """The suggestions the classifier would give `r` with this learning: catalogue and score-rule
        suggestions are kept as they were (they do not depend on learning); the rest is re-ranked."""
        t = self.tree
        cl = r["classification"]
        old = cl.get("suggestions", [])
        fixed = [s for s in old if s.get("main") and s["main"][0].get("origin") in ("catalog", "rules")]
        rows = self.rows(r, examples, use_knn=mode != "zero_shot")
        if not rows:
            return fixed[:3]
        if mode == "reranker" and model is not None:
            scores = model.decision_function(np.array([[f[k] for k in FEATURES] for _, f in rows]))
            temp = 1.0
        else:
            scores = C.default_scores(rows)
            temp = config.SOFTMAX_TEMP
        order = np.argsort(-scores)
        ranked = [(rows[i][0], rows[i][1], float(scores[i])) for i in order]
        if r.get("score"):
            ranked = [x for x in ranked if C.in_music(t, x[0])]
        conf_all = C._softmax([x[2] for x in ranked[:8]], temp) if ranked else []
        sims = {n.uri: f["sim"] for n, f, _ in ranked}
        chosen = C.select_diverse(t, ranked, 3 - len(fixed), conf_all, lambda n: sims.get(n.host))
        # the global auxiliaries of the run (language, form, place, time do not depend on learning)
        emb_sugg = [s for s in old if s not in fixed]
        glob = {k: v["code"] for k, v in (emb_sugg[0].get("aux", {}) if emb_sugg else {}).items()
                if k in config.AUX_ORDER and v.get("source") != "wikidata"}
        author_place = next((v["code"] for s in emb_sugg for k, v in s.get("aux", {}).items()
                             if k == "place" and v.get("source") == "wikidata"), None)
        out = list(fixed)
        work_lang = ((cl.get("wikidata") or {}).get("work") or {}).get("language") or [None]
        for i, (n, f, sc, conf) in enumerate(chosen):
            n = C.literature_rewrite(t, n, work_lang[0], glob.get("lang")) or n
            mains = [{"code": n.notation}]
            if i == 0 and not fixed and not cl.get("note", "").startswith("SOLO TÍTULO"):
                sec = C.second_topic(t, ranked, n, sc)
                if sec:
                    mains.append({"code": sec[0].notation})
            aux = dict(glob)
            if author_place and "place" not in aux and any(x.notation == "82" for x in t.path(n)):
                aux["place"] = author_place
            udc = compose(mains, aux)
            if any(lv == "error" for lv, _ in validate(udc, t)) or any(s["udc"] == udc for s in out):
                continue
            out.append({"udc": udc, "confidence": round(conf, 2), "main": [{"code": m["code"]} for m in mains]})
        return out[:3]

    def train(self, docs, truth, examples_for) -> object | None:
        """Reranker of a fold: candidates of the training documents, labelled with their truth; the kNN vote of
        each training document comes from the OTHER training documents (as it would have in real use)."""
        X, y = [], []
        for r in docs:
            right = set(_mains(truth[r["sha1"]]["udc"]))
            rows = self.rows(r, examples_for(r), use_knn=True)
            if not any(n.notation in right for n, _ in rows):
                continue                                  # the right class is not among the candidates
            for n, f in rows:
                X.append([f[k] for k in FEATURES])
                y.append(int(n.notation in right))
        return fit_reranker(np.array(X, dtype=float), np.array(y, dtype=int)) if X else None


# ------------------------------------------------------------------ the protocol
def crossval(results: list[dict], truth: dict[str, dict], tree, k: int | None = None,
             only_fold: int | None = None, learn_truth: dict | None = None, modes=MODES) -> dict:
    """Metrics per mode. truth: what is evaluated; learn_truth: what may be learnt from (default: truth).
    only_fold: evaluate that fold alone (a single train/test split) instead of all of them."""
    k = k or config.EVAL_FOLDS
    learn_truth = truth if learn_truth is None else learn_truth
    rp = Replayer(tree)
    docs = [r for r in results if r.get("sha1") in truth or r.get("sha1") in learn_truth]
    fold = {r["sha1"]: fold_of((truth.get(r["sha1"]) or learn_truth[r["sha1"]])["sha256"], k) for r in docs}
    emb = {r["sha1"]: rp._emb(r) for r in docs}
    gold = {s: {**g} for s, g in truth.items()}
    key = lambda r: r["sha1"]
    out = {"folds": k, "only_fold": only_fold,
           "documents": {"evaluated": sum(1 for r in docs if r["sha1"] in truth
                                          and (only_fold is None or fold[r["sha1"]] == only_fold)),
                         "learnable": sum(1 for r in docs if r["sha1"] in learn_truth)}}
    test_docs = [r for r in docs if r["sha1"] in truth and (only_fold is None or fold[r["sha1"]] == only_fold)]
    det = {m: [] for m in ("as_run",) + tuple(modes)}
    out["as_run"] = evaluate(test_docs, gold, tree, key=key, details=det["as_run"])
    preds = {m: [] for m in modes}
    per_fold_model = {}
    for f in sorted({fold[r["sha1"]] for r in test_docs}):
        train = [r for r in docs if fold[r["sha1"]] != f and r["sha1"] in learn_truth and emb[r["sha1"]] is not None]
        ex_all = [(emb[r["sha1"]], _mains(learn_truth[r["sha1"]]["udc"])) for r in train]
        model = None
        if "reranker" in modes:
            model = rp.train(train, learn_truth,
                             lambda d: [(emb[x["sha1"]], _mains(learn_truth[x["sha1"]]["udc"]))
                                        for x in train if x["sha1"] != d["sha1"]])
            per_fold_model[f] = model is not None
        for r in (x for x in test_docs if fold[x["sha1"]] == f):
            for m in modes:
                rr = copy.copy(r)
                rr["classification"] = {**r["classification"],
                                        "suggestions": rp.suggest(r, ex_all, m, model if m == "reranker" else None)}
                preds[m].append(rr)
    for m in modes:
        out[m] = evaluate(preds[m], gold, tree, key=key, details=det[m])
    pairs = [(a, b) for a, b in (("zero_shot", "knn"), ("zero_shot", "reranker"), ("knn", "reranker"))
             if a in modes and b in modes]
    out["ci"] = bootstrap(det, pairs)
    if "reranker" in modes:
        out["reranker_trained_in_folds"] = per_fold_model
    out["predictions"] = {m: {r["sha1"]: [s["udc"] for s in r["classification"]["suggestions"]] for r in preds[m]}
                          for m in modes}
    return out


# ------------------------------------------------------------------ confidence intervals
CI_METRICS = (("top1", "main class top-1"), ("top3", "main class top-3"), ("acc1", "main top-1 (alternatives ok)"),
              ("hf1", "hierarchical F1"), ("dist", "mean tree distance"))


def _stats(a: dict, idx: np.ndarray) -> dict:
    """Metrics of the documents idx (rows of a resample, or one row with every document) from the per-document
    arrays a: means of top1/top3/acc1, micro-averaged hierarchical F1, mean tree distance."""
    out = {k: a[k][idx].mean(axis=-1) for k in ("top1", "top3", "acc1")}
    c, lp, lt = (a[k][idx].sum(axis=-1) for k in ("hc", "hlp", "hlt"))
    with np.errstate(invalid="ignore", divide="ignore"):
        hp, hr = np.where(lp > 0, c / lp, 0.0), np.where(lt > 0, c / lt, 0.0)
        out["hf1"] = np.where(hp + hr > 0, 2 * hp * hr / (hp + hr), 0.0)
    d = a["dist"][idx]                                  # nan: the prediction was not in the tree
    cnt = (~np.isnan(d)).sum(axis=-1)
    out["dist"] = np.where(cnt > 0, np.nansum(d, axis=-1) / np.maximum(cnt, 1), np.nan)
    return out


def bootstrap(details: dict[str, list[dict]], pairs=(), n: int | None = None, seed: int = 0) -> dict:
    """95 % confidence intervals by a PAIRED bootstrap: the documents are resampled with replacement n times, and
    every mode (or run) is measured on the SAME resample. So the interval of a difference (b - a) accounts for
    the documents being shared, and is narrower and fairer than comparing two separate intervals.
    details: {mode: [per-document records of evaluate(details=...)]}; only documents present in all modes count.
    Returns {"documents", "resamples", "modes": {mode: {metric: [value, low, high]}},
             "pairs": {"b - a": {metric: [difference, low, high, share of resamples where b > a]}}}
    (for the tree distance, lower is better: there "b > a" means b is worse)."""
    n = n or config.EVAL_BOOTSTRAP
    keys = sorted(set.intersection(*(set(d["key"] for d in v) for v in details.values()))) if details else []
    if not keys:
        return {"documents": 0, "resamples": 0, "modes": {}, "pairs": {}}
    arrays = {}
    for m, recs in details.items():
        by = {d["key"]: d for d in recs}
        rows = [by[k] for k in keys]
        arrays[m] = {"top1": np.array([r["top1"] for r in rows], float),
                     "top3": np.array([r["top3"] for r in rows], float),
                     "acc1": np.array([r["acc1"] for r in rows], float),
                     "hc": np.array([r["h"][0] for r in rows], float),
                     "hlp": np.array([r["h"][1] for r in rows], float),
                     "hlt": np.array([r["h"][2] for r in rows], float),
                     "dist": np.array([np.nan if r["dist"] is None else r["dist"] for r in rows], float)}
    idx = np.random.default_rng(seed).integers(0, len(keys), size=(n, len(keys)))
    full = np.arange(len(keys))[None, :]
    point = {m: _stats(a, full) for m, a in arrays.items()}
    boot = {m: _stats(a, idx) for m, a in arrays.items()}
    r3 = lambda x: round(float(x), 3)
    out = {"documents": len(keys), "resamples": n, "modes": {}, "pairs": {}}
    for m in arrays:
        out["modes"][m] = {k: [r3(point[m][k][0]), r3(np.percentile(boot[m][k], 2.5)),
                               r3(np.percentile(boot[m][k], 97.5))] for k, _ in CI_METRICS}
    for a, b in pairs:
        if a in arrays and b in arrays:
            out["pairs"][f"{b} - {a}"] = {
                k: [r3(point[b][k][0] - point[a][k][0]), r3(np.percentile(boot[b][k] - boot[a][k], 2.5)),
                    r3(np.percentile(boot[b][k] - boot[a][k], 97.5)), r3((boot[b][k] > boot[a][k]).mean())]
                for k, _ in CI_METRICS}
    return out


def versus(results_a: list[dict], results_b: list[dict], truth: dict[str, dict], tree,
           only_fold: int | None = None, k: int | None = None, names=("a", "b")) -> dict:
    """Two runs as they came out (e.g. the test fold without and with learning), measured on the documents both
    have, with paired confidence intervals of the difference b - a."""
    k = k or config.EVAL_FOLDS
    keep = lambda r: r.get("sha1") in truth and (only_fold is None or fold_of(truth[r["sha1"]]["sha256"], k) == only_fold)
    a = {r["sha1"]: r for r in results_a if keep(r)}
    b = {r["sha1"]: r for r in results_b if keep(r)}
    shared = sorted(set(a) & set(b))
    key = lambda r: r["sha1"]
    det = {names[0]: [], names[1]: []}
    out = {"only_fold": only_fold, "documents": {"evaluated": len(shared), "only_in_" + names[0]: len(set(a) - set(b)),
                                                 "only_in_" + names[1]: len(set(b) - set(a))}}
    for name, docs in ((names[0], a), (names[1], b)):
        out[name] = evaluate([docs[s] for s in shared], truth, tree, key=key, details=det[name])
    out["ci"] = bootstrap(det, [names])
    return out


def ci_table(ci: dict) -> list[tuple[str, ...]]:
    """Rows for printing the intervals: per mode 'value [low, high]', then per pair the difference with its
    interval and how often b beat a among the resamples."""
    if not ci.get("modes"):
        return []
    modes = list(ci["modes"])
    rows = [(f"95% interval ({ci['documents']} docs, {ci['resamples']} resamples)",) + tuple(modes)]
    for k, label in CI_METRICS:
        rows.append((label,) + tuple("{:.3f} [{:.3f}, {:.3f}]".format(*ci["modes"][m][k]) for m in modes))
    for pair, vals in ci["pairs"].items():
        rows.append((f"difference {pair}", "(b > a: share of resamples)"))
        for k, label in CI_METRICS:
            d, lo, hi, share = vals[k]
            rows.append((f"  {label}", f"{d:+.3f} [{lo:+.3f}, {hi:+.3f}]  b > a in {share:.0%}"))
    return rows


def truncate(results: list[dict], tree, depth: int) -> list[dict]:
    """A baseline with no learning: each suggestion cut down to the main class at `depth` levels of the tree
    (6 > 61 > 612 > 612.7 > 612.76 ...: depth 3 turns 612.761 into 612). It answers "would a less specific
    answer alone do as well as learning?". Only the first main class is kept, so the auxiliaries are not
    compared; codes outside the tree stay as they are. `results` is not changed."""
    from udc_ai.evaluation.evaluate import _chain
    out = copy.deepcopy(results)
    for r in out:
        for s in r["classification"]["suggestions"]:
            main = (components(s["udc"]).get("main") or [""])[0]
            chain = _chain(tree, main)
            if chain:
                s["udc"] = chain[min(depth, len(chain)) - 1]
    return out


def load_results(paths) -> list[dict]:
    """One or more results.json; a document present in several keeps the LAST one (newer runs win)."""
    import json
    by = {}
    for p in paths:
        for r in json.loads(open(p, encoding="utf-8").read()):
            by[r["sha1"]] = r
    return list(by.values())


def table(out: dict, modes: list[str] | None = None) -> list[tuple[str, ...]]:
    """Rows for printing: metric x mode (default: as_run and the modes of crossval)."""
    modes = modes or ["as_run"] + [m for m in MODES if m in out]
    rows = [("metric",) + tuple(modes)]
    keys = [("documentos_evaluados", "documents"), ("clase_principal_top1", "main class top-1"),
            ("clase_principal_top3", "main class top-3"), ("main_top1_accepted", "main top-1 (alternatives ok)"),
            ("main_top3_accepted", "main top-3 (alternatives ok)"), ("notacion_completa_top1", "full notation top-1"),
            ("hierarchical_precision", "hierarchical precision"), ("hierarchical_recall", "hierarchical recall"),
            ("hierarchical_f1", "hierarchical F1"), ("mean_tree_distance", "mean tree distance")]
    for k, label in keys:
        rows.append((label,) + tuple(str(out[m].get(k, "")) for m in modes))
    levels = sorted({lv for m in modes for lv in out[m].get("acierto_por_nivel", {})}, key=lambda s: int(s.split("_")[1]))
    for lv in levels[:6]:
        rows.append((f"level {lv.split('_')[1]}",) + tuple(out[m].get("acierto_por_nivel", {}).get(lv, "") for m in modes))
    for a in ("lang", "form", "place", "time"):
        rows.append((f"aux {a} (right/in truth)",) + tuple(
            "{correctas}/{en_gold}".format(**out[m]["tablas_auxiliares"][a]) if a in out[m].get("tablas_auxiliares", {}) else ""
            for m in modes))
    return rows
