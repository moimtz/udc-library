"""Métricas: acierto por nivel, notación completa, top-3, cada tabla auxiliar y campos."""
from __future__ import annotations
import json
import re
from pathlib import Path

from udc_ai.documents.metadata import similar
from udc_ai.tasks.udc_classify.notation import components


def _norm_name(s):
    return Path(s).name.lower()


def _chain(tree, code):
    n = tree.get(code)
    return [x.notation for x in tree.path(n) if x.kind == "main"] if n else []


def _gold_without_cancelled(gm: set, tree) -> set:
    """Cambia cada clase principal cancelada (y ya inexistente) que tenga UN solo reemplazo por las clases
    principales de ese reemplazo. Las de varios reemplazos se dejan: no se sabe cuál corresponde."""
    out = set()
    for c in gm:
        canc = tree.cancellation(c) if hasattr(tree, "cancellation") else None
        if canc is not None and len(canc["replaced_by"]) == 1:
            out |= set(components(canc["replaced_by"][0]).get("main", [])) or {c}
        else:
            out.add(c)
    return out


def hierarchy(tree, pred: str, true: str) -> tuple[int, int, int] | None:
    """(common, len_pred, len_true) of the main-class chains of two codes: the shared ancestors from the root.
    Hierarchical precision = common/len_pred, recall = common/len_true; tree distance = len_pred + len_true
    - 2*common (steps up to the lowest common ancestor and down again). None if a code is not in the tree."""
    cp, ct = _chain(tree, pred), _chain(tree, true)
    if not cp or not ct:
        return None
    common = 0
    for a, b in zip(cp, ct):
        if a != b:
            break
        common += 1
    return common, len(cp), len(ct)


def _accepted(g: dict) -> list[str]:
    """The truth's notation plus its accepted alternatives (reference column udc_alternativas)."""
    alts = [x.strip() for x in (g.get("alternatives") or "").split(";")]
    return [x for x in [g["udc"]] + alts if x]


def evaluate(results: list[dict], gold: dict, tree, key=None, details: list | None = None) -> dict:
    """Metrics of `results` against `gold` ({key: {udc, alternatives?, title?, date?, language?, item_type?}}).
    key(result) -> the gold key; by default the file name in lower case.
    details: if a list is given, one record per evaluated document is appended to it ({key, top1, top3, acc1,
    acc3, h: (common, len_pred, len_true), dist}), for confidence intervals (protocol.bootstrap)."""
    key = key or (lambda r: _norm_name(r["file"]))
    m = {"n": 0, "main_top1": 0, "main_top3": 0, "udc_exact_top1": 0, "nivel": {}, "aux": {}, "campos": {},
         "gold_cancelled": 0, "main_top1_alt": 0, "main_top3_alt": 0,
         "acc_top1": 0, "acc_top3": 0, "h": [0, 0, 0], "h_n": 0, "dist": 0}
    auxk = {"lang": "lang", "form": "form", "place": "place", "time": "time"}
    for r in results:
        g = gold.get(key(r))
        if not g or not g.get("udc"):
            continue
        sugg = r["classification"]["suggestions"]
        if not sugg:
            m["n"] += 1   # no answer: hierarchical recall 0 for the whole chain of the truth
            lt = len(_chain(tree, (components(g["udc"]).get("main") or [""])[0]))
            m["h"][2] += lt
            if details is not None:
                details.append({"key": key(r), "top1": 0, "top3": 0, "acc1": 0, "acc3": 0, "h": (0, 0, lt),
                                "dist": None})
            continue
        m["n"] += 1
        gc = components(g["udc"])
        gm = set(gc.get("main", []))
        pm = lambda s: set(components(s["udc"]).get("main", []))
        hit1 = pm(sugg[0]) == gm
        m["main_top1"] += hit1
        m["main_top3"] += any(pm(s) == gm for s in sugg)
        # gold con una notación cancelada de un único reemplazo: también vale acertar el reemplazo (se reporta aparte)
        alt = _gold_without_cancelled(gm, tree)
        if alt != gm:
            m["gold_cancelled"] += 1
        m["main_top1_alt"] += pm(sugg[0]) in (gm, alt)
        m["main_top3_alt"] += any(pm(s) in (gm, alt) for s in sugg)
        m["udc_exact_top1"] += re.sub(r"\s", "", sugg[0]["udc"]) == re.sub(r"\s", "", g["udc"])
        # accepted alternatives (reference table): any of them counts as right
        acc = [set(components(a).get("main", [])) for a in _accepted(g)]
        acc1, acc3 = pm(sugg[0]) in acc, any(pm(s) in acc for s in sugg)
        m["acc_top1"] += acc1
        m["acc_top3"] += acc3
        # hierarchical precision/recall (micro-averaged) and tree distance of the first main class
        hs = hierarchy(tree, (components(sugg[0]["udc"]).get("main") or [""])[0], next(iter(gc.get("main", [])), ""))
        if hs:
            m["h"] = [a + b for a, b in zip(m["h"], hs)]
            m["h_n"] += 1
            m["dist"] += hs[1] + hs[2] - 2 * hs[0]
        if details is not None:
            details.append({"key": key(r), "top1": int(hit1), "top3": int(any(pm(s) == gm for s in sugg)),
                            "acc1": int(acc1), "acc3": int(acc3), "h": hs or (0, 0, 0),
                            "dist": (hs[1] + hs[2] - 2 * hs[0]) if hs else None})
        # nivel de profundidad (primera clase principal)
        gl = _chain(tree, next(iter(gc.get("main", [])), ""))
        pl = _chain(tree, components(sugg[0]["udc"]).get("main", [""])[0])
        for i, code in enumerate(gl):
            d = m["nivel"].setdefault(i + 1, [0, 0])
            d[1] += 1
            d[0] += int(i < len(pl) and pl[i] == code)
        pc = components(sugg[0]["udc"])
        for k, kind in auxk.items():
            a = m["aux"].setdefault(k, {"gold": 0, "pred": 0, "ok": 0})
            gs, ps = set(gc.get(kind, [])), set(pc.get(kind, []))
            a["gold"] += bool(gs)
            a["pred"] += bool(ps)
            a["ok"] += bool(gs) and gs == ps
        # campos
        f = r["fields"]
        def chk(name, ok, present):
            d = m["campos"].setdefault(name, {"gold": 0, "pred": 0, "ok": 0})
            d["gold"] += 1
            d["pred"] += present
            d["ok"] += ok
        if g.get("title"):
            tv = f.get("title", {}).get("value", "")
            chk("title", similar(tv, g["title"]) >= 0.85, bool(tv))
        if g.get("date"):
            dv = str(f.get("date", {}).get("value", ""))
            chk("date(año)", bool(dv) and dv[:4] == g["date"][:4], bool(dv))
        if g.get("language"):
            lv = f.get("language", {}).get("value", "")
            chk("language", lv == g["language"], bool(lv))
        if g.get("item_type"):
            chk("item_type", r["item_type"]["value"] == g["item_type"], True)
    n = max(1, m["n"])
    out = {"documentos_evaluados": m["n"],
           "clase_principal_top1": round(m["main_top1"] / n, 3), "clase_principal_top3": round(m["main_top3"] / n, 3),
           "notacion_completa_top1": round(m["udc_exact_top1"] / n, 3),
           "gold_con_notaciones_canceladas": m["gold_cancelled"],
           "clase_principal_top1_con_reemplazos": round(m["main_top1_alt"] / n, 3),
           "clase_principal_top3_con_reemplazos": round(m["main_top3_alt"] / n, 3),
           "main_top1_accepted": round(m["acc_top1"] / n, 3), "main_top3_accepted": round(m["acc_top3"] / n, 3),
           **_hier_out(m),
           "acierto_por_nivel": {f"nivel_{k}": f"{v[0]}/{v[1]}" for k, v in sorted(m["nivel"].items())},
           "tablas_auxiliares": {k: {"en_gold": v["gold"], "propuestas": v["pred"], "correctas": v["ok"]} for k, v in m["aux"].items()},
           "campos": {k: {"con_gold": v["gold"], "extraidos": v["pred"], "correctos": v["ok"]} for k, v in m["campos"].items()}}
    return out


def _hier_out(m: dict) -> dict:
    common, lp, lt = m["h"]
    hp, hr = (common / lp if lp else 0.0), (common / lt if lt else 0.0)
    return {"hierarchical_precision": round(hp, 3), "hierarchical_recall": round(hr, 3),
            "hierarchical_f1": round(2 * hp * hr / (hp + hr), 3) if hp + hr else 0.0,
            "mean_tree_distance": round(m["dist"] / m["h_n"], 2) if m["h_n"] else None}
