"""Línea de comandos:  python -m udc_ai <comando>   (ver README)."""
from __future__ import annotations
import argparse
import base64
import csv
import json
import re
import sys
import time
from pathlib import Path

import numpy as np

import config
from udc_ai.tasks.udc_classify.classify import Classifier
from udc_ai.tasks.udc_classify.embed import Embedder, UDCIndex
from udc_ai.tasks.udc_classify.feedback import Feedback, Reranker
from udc_ai.documents.metadata import build_record, build_views
from udc_ai.documents.pdfio import file_sha1
from udc_ai.tasks.udc_classify.notation import validate
from udc_ai.tasks.udc_classify.tree import Tree


def _load(model=None, force=False):
    tree = Tree.load(config.UDC_RDF, config.LABEL_LANGS)
    emb = Embedder(model or config.EMBEDDING_MODEL)   # CPU or GPU: DEVICE_MODE (service/devices.py)
    idx = UDCIndex.load_or_build(tree, emb, config.INDEX_DIR, force=force)
    return tree, emb, idx


def _pdfs(paths):
    out = []
    for p in map(Path, paths):
        out += sorted(p.rglob("*.pdf")) if p.is_dir() else [p]
    return out


# ------------------------------------------------------------------ comandos
def cmd_index(a):
    t0 = time.time()
    tree, emb, idx = _load(a.model, force=a.force)
    print(json.dumps(tree.stats(), ensure_ascii=False, indent=2))
    pf = Classifier(tree, idx, emb).places
    print(f"\nIndice: {len(idx.uris)} nodos, dim {idx.emb.shape[1]}, {time.time() - t0:.0f}s")
    if pf.unresolved:
        print(f"Países CLDR sin nodo de lugar ({len(pf.unresolved)}; añade TERRITORY_UDC en config.py si importan):",
              "; ".join(pf.unresolved[:20]))


def cmd_tree(a):
    tree = Tree.load(config.UDC_RDF, config.LABEL_LANGS)
    n = 0
    for node in sorted(tree.nodes.values(), key=lambda x: tree._sort_key(x.notation)):
        if a.kind and node.kind != a.kind:
            continue
        lbl = node.label(tree.label_langs)
        if a.grep and a.grep.lower() not in lbl.lower() and a.grep not in node.notation:
            continue
        print(f"{'  ' * min(node.depth, 6)}{node.notation:<14} [{node.kind}{',rango' if node.is_range else ''}] {lbl}")
        n += 1
        if n >= a.limit:
            print("... (usa --limit para ver más)")
            break


def cmd_validate(a):
    tree = Tree.load(config.UDC_RDF, config.LABEL_LANGS)
    issues = validate(a.notation, tree)
    print("VÁLIDA" if not any(l == "error" for l, _ in issues) else "INVÁLIDA")
    for lv, msg in issues:
        print(f"  [{lv}] {msg}")


def _apply_enrichment(rec: dict) -> dict | None:
    """Consulta por ISBN/DOI/arXiv y rellena campos del tipo detectado: un valor externo gana a uno extraído
    con menos confianza. Devuelve el resultado (temas, LC/Dewey, UDC de catálogo) o None."""
    from udc_ai.tasks.metadata.enrich import enrich
    from udc_ai.documents.metadata import name_to_creator
    e = enrich(rec.get("identifiers") or {})
    if not e or not e["sources"]:
        if e:
            rec["enrichment"] = {"sources": [], "errors": e["errors"]}
        return None
    src = "+".join(e["sources"])
    allowed = set(config.ZOTERO_ITEM_TYPES.get(rec["item_type"]["value"], []))
    f, filled = rec["fields"], []
    from udc_ai.documents.metadata import similar
    for k, v in e["fields"].items():
        if k not in allowed or (k in f and f[k]["confidence"] >= config.ENRICH_CONFIDENCE):
            continue
        old = f.get(k, {}).get("value")
        if k == "title" and isinstance(old, str) and similar(old[:len(v)], v) >= 0.8 and len(old) >= len(v):
            # el catálogo confirma el título del PDF, que suele estar más completo (acentos, subtítulo):
            # se conserva y sube la confianza (Open Library recorta algunos títulos)
            f[k] = {"value": old, "source": f[k]["source"] + "+" + src, "confidence": config.ENRICH_CONFIDENCE}
            filled.append(k + " (confirmado)")
            continue
        f[k] = {"value": v, "source": src, "confidence": config.ENRICH_CONFIDENCE}
        filled.append(k)
    if e["creators"] and ("creators" not in f or f["creators"]["confidence"] < config.ENRICH_CONFIDENCE):
        role = config.PRIMARY_CREATOR.get(rec["item_type"]["value"], "author")
        f["creators"] = {"value": [name_to_creator(n, role) for n in e["creators"]], "source": src,
                         "confidence": config.ENRICH_CONFIDENCE}
        filled.append("creators")
    if e["subjects"] and "tags" in allowed | {"tags"}:
        from udc_ai.tasks.metadata.enrich import is_code
        tags = [s for s in e["subjects"] if not is_code(s)][:10]
        if tags and ("tags" not in f or f["tags"]["confidence"] < config.ENRICH_CONFIDENCE):
            f["tags"] = {"value": tags, "source": src, "confidence": config.ENRICH_CONFIDENCE}
            filled.append("tags")
    rec["enrichment"] = {"sources": e["sources"], "filled": filled, "subjects": e["subjects"][:12],
                         "ddc": e["ddc"], "lcc": e["lcc"], "udc": e["udc"], "errors": e["errors"]}
    return e


def _wikidata(rec: dict, ctx: dict, views: dict, clf) -> dict | None:
    """Work and people of the document in Wikidata (udc_ai/tasks/metadata/wikidata.py). The work is looked up
    by title for every document; people by name only as WIKIDATA_PEOPLE_BY_NAME says (see config.py: namesakes)."""
    from udc_ai.tasks.metadata import wikidata
    f = rec["fields"]
    m = re.match(r"\d{4}", str(f.get("date", {}).get("value", "")))
    year = int(m.group(0)) if m else None
    creators = f.get("creators", {}).get("value") or []
    mode, score = config.WIKIDATA_PEOPLE_BY_NAME, bool(ctx.get("score"))
    if score and not creators:
        # IMSLP-style titles "Ponce-Klages, Estrellita": the names before the comma
        head = ctx["title"].split(",")[0] if "," in ctx["title"] else ""
        creators = [{"name": n} for n in re.split(r"[-–/&]", head) if len(n.strip()) > 3]

    def choose(cands):
        if mode == "scores":
            return next((p for p in cands if any(o in config.MUSIC_OCCUPATIONS for o in p["occupations"])), None)
        doc_text = " ".join(x for x in (views.get("front", ""), views.get("toc", "")[:1000]) if x)
        if not doc_text or clf is None or getattr(clf, "embedder", None) is None:
            return None
        E = clf.embedder.encode([doc_text] + [wikidata.person_text(p) for p in cands], role="passage")
        sims = E[1:] @ E[0]
        best = int(np.argmax(sims))
        return cands[best] if sims[best] >= config.WIKIDATA_PERSON_MIN_SIM else None

    by_name = mode == "all" or (mode == "scores" and score)
    try:
        return wikidata.lookup(creators if by_name else [], [ctx["title"], ctx["filename"]], year,
                               rec.get("doc_language") or ctx["lang"][0], choose)
    except Exception as e:  # noqa: BLE001  (never stops the analysis)
        rec.setdefault("warnings", []).append(f"Wikidata: {e}")
        return None


def process(path, clf, args, pdf=None):
    """pdf: ya leído con read_pdf (el servicio lo lee antes para decidir si hace OCR)."""
    from udc_ai.documents.pdfio import read_pdf
    pdf = pdf or read_pdf(path, ocr=args.ocr)
    rec = build_record(pdf, use_ner=args.ner)
    enr = None
    if config.ENRICH_ONLINE and not getattr(args, "offline", False):
        enr = _apply_enrichment(rec)                     # identificador primero; heurísticas e IA después
    views = build_views(pdf, rec)
    if enr:
        from udc_ai.tasks.metadata.enrich import subjects_view
        sv = subjects_view(enr)
        if sv:
            views["subjects"] = sv
    f = rec["fields"]
    if getattr(args, "llm", False) or config.LLM_ENABLED:
        try:
            from udc_ai.tasks.metadata.llm import llm_fill
            rec["llm"] = llm_fill("\n".join(pdf.head_text[:2]), rec)
        except Exception as e:  # noqa: BLE001
            pdf.warnings.append(f"LLM falló: {e}")
    ctx = {"item_type": rec["item_type"]["value"], "subtype": rec["item_type"]["subtype"],
           "lang": (rec["doc_language"], f.get("language", {}).get("confidence", 0.0)),
           "title": f.get("title", {}).get("value", ""), "abstract": f.get("abstractNote", {}).get("value", ""),
           "tags": ", ".join(f.get("tags", {}).get("value", [])),
           "filename": Path(path).stem.replace("_", " ")}
    if enr and enr.get("udc"):
        ctx["external_udc"] = {"codes": enr["udc"], "source": "+".join(s for s in enr["sources"])}
    if rec.get("score"):
        # partitura: la clase sale de reglas dentro de 78 (género, plantilla por pentagramas, instrumento, forma)
        ctx["score"] = {**rec["score"], "per_system": pdf.staff.per_system if pdf.staff else 0,
                        "text": " ".join([ctx["filename"], pdf.meta.get("title", ""), ctx["title"],
                                          "\n".join(pdf.head_text[:3])])[:4000]}
    wd = None
    if config.WIKIDATA_ENABLED and config.ENRICH_ONLINE and not getattr(args, "offline", False):
        wd = _wikidata(rec, ctx, views, clf)
        if wd:
            ctx["people"] = wd["people"]
            if wd["view"]:
                views["authors"] = wd["view"]
            if ctx.get("score") and wd.get("work"):
                # the work's kind and genre ("waltz", "opera buffa") feed the music rules
                w = wd["work"]
                ctx["score"]["text"] += " " + " ".join([w["label"]] + w["kinds"] + w["genres"])
            if wd.get("work") and wd["work"].get("language"):
                ctx["work_language"] = wd["work"]["language"][0]
    if pdf.scanned and not pdf.ocr_used:
        # sin texto real, el resto de vistas es ruido: clasificar solo por el título (si lo hay)
        views = {"front": ctx["title"]} if ctx["title"] else {}
        ctx["title_only"] = True
    cls = clf.suggest(views, ctx, sha=pdf.sha1)
    if wd:
        cls["wikidata"] = {"work": wd["work"], "people": wd["people"]}
    out = {"file": str(path), "sha1": pdf.sha1, "pages": pdf.n_pages, "scanned": pdf.scanned, "ocr": pdf.ocr_used,
           "ocr_langs": pdf.ocr_langs, "pages_used": [i + 1 for i in pdf.pages_used],
           "blank_skipped": pdf.blank_skipped, **rec, "classification": cls, "warnings": pdf.warnings}
    if getattr(args, "verify", False):
        from udc_ai.tasks.metadata.verify import verify_record
        out["verification"] = verify_record(rec)
    return out


def cmd_run(a):
    tree, emb, idx = _load(a.model)
    # --no-learning: neither kNN nor reranker, so the stored candidates depend on nothing learnt (the clean
    # baseline the cross-validation of `evaluate` needs)
    fb = None if a.no_learning else Feedback()
    clf = Classifier(tree, idx, emb, feedback=fb, reranker=None if a.no_learning else Reranker.load())
    out_p = Path(a.out)
    done = {}
    if a.resume and out_p.exists():
        done = {r["sha1"]: r for r in json.loads(out_p.read_text(encoding="utf-8"))}
    results = list(done.values())
    if a.plan:  # lista de archivos de 'sample' (output/sample_plan.csv)
        with open(a.plan, encoding="utf-8-sig") as fh:
            files = [Path(r["file"]) for r in csv.DictReader(fh)]
    else:
        files = _pdfs(a.paths)
    if not files:
        sys.exit("No hay PDF: indica carpetas/archivos o --plan output\\sample_plan.csv")
    files = files[: a.limit or None]
    from udc_ai.tasks.udc_classify.task import _sha256, write_cache
    for i, p in enumerate(files, 1):
        t0 = time.time()
        old = done.get(file_sha1(p)) if done else None
        if old is not None:                 # --resume: already in the output, do not read it again
            if old["classification"].get("_doc_embedding") and not old.get("sha256"):
                old["sha256"] = write_cache(old, _sha256(p), p.name)    # a run made before 1.2.0
            print(f"[{i}/{len(files)}] {p.name}  (already done)")
            continue
        try:
            r = process(p, clf, a)
        except Exception as e:  # noqa: BLE001
            print(f"[{i}/{len(files)}] ERROR {p.name}: {e}")
            continue
        if r["sha1"] in done:
            continue
        # for learning later: when a person confirms this PDF's UDC in the app (e.g. after a bulk import)
        r["sha256"] = write_cache(r, _sha256(p), p.name)
        results.append(r)
        top = r["classification"]["suggestions"][:1]
        print(f"[{i}/{len(files)}] {p.name}  ({time.time() - t0:.1f}s)  {r['item_type']['value']}  "
              f"{top[0]['udc'] if top else '—'}{'  ⚠ baja confianza' if r['classification']['low_confidence'] else ''}")
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")
    if results:                             # also when --resume only added the sha256 of older documents
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(results, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"\nListo: {len(results)} documentos en {out_p}")


def _show(r):
    f = r["fields"]
    print("\n" + "=" * 78)
    print(Path(r["file"]).name)
    print(f"Tipo: {r['item_type']['value']}  | Título: {f.get('title', {}).get('value', '—')}")
    cr = [f"{c['firstName']} {c['lastName']}" for c in f.get("creators", {}).get("value", [])]
    print(f"Autores: {', '.join(cr) or '—'}  | Año: {f.get('date', {}).get('value', '—')}  | Idioma: {r['doc_language']}")
    if r["classification"]["note"]:
        print("⚠ ", r["classification"]["note"])
    for s in r["classification"]["suggestions"]:
        print(f"\n  [{s['rank']}] {s['udc']}   (confianza {s['confidence']:.0%})")
        for m in s["main"]:
            print(f"      {m['code']}  {' > '.join(m['path'][-3:])}")
        for k, v in s["aux"].items():
            print(f"      {k}: {v['code']} {v['label']}  [{v['source']}, {v['evidence']}]")
        if s.get("explain", {}).get("via_see_also"):
            print(f"      (llegó por el See also de {s['explain']['via_see_also']})")
        for x in s.get("ver_tambien", [])[:3]:
            print(f"      ⇨ see also: {x['code']}  {x['label']}" + (f"  (sim {x['sim']:.2f})" if x["sim"] is not None else ""))


def cmd_learn(a):
    """Learning examples from the reference: each document of results.json whose reference row is in one of the
    states (by default only 'verificado') becomes a confirmation in feedback.db, as if a person had saved it
    in the app; then the reranker is retrained. Re-running replaces, never duplicates."""
    from udc_ai.evaluation import protocol as P
    from udc_ai.evaluation import reference as R
    from udc_ai.tasks.udc_classify.notation import components
    states = [x.strip() for x in a.states.split(",")] if a.states else list(config.LEARN_STATES)
    truth = P.truth_from_reference(R.load(Path(a.ref) if a.ref else R.REF_XLSX)["libros"], states)
    fb = Feedback()
    n = 0
    for r in P.load_results(a.results):
        t = truth.get(r.get("sha1"))
        cl = r.get("classification", {})
        if not t or not cl.get("_doc_embedding"):
            continue
        sugg = [s["udc"] for s in cl.get("suggestions", [])]
        same = [i for i, u in enumerate(sugg, 1) if re.sub(r"\s", "", u) == re.sub(r"\s", "", t["udc"])]
        comp = components(t["udc"])
        fb.add(r["sha1"], r["file"], t.get("title") or r["fields"].get("title", {}).get("value", ""),
               np.frombuffer(base64.b64decode(cl["_doc_embedding"]), dtype=np.float32), t["udc"],
               comp.get("main", []), {k: comp.get(k, []) for k in ("lang", "form", "place", "time")},
               cl.get("_candidates", []), sugg, same[0] if same else 0)
        n += 1
    print(f"{n} examples from the reference (states: {', '.join(states)}); feedback.db has {fb.count()}.")
    print("Reranker:", json.dumps(fb.train_reranker(), ensure_ascii=False))


def cmd_train(a):
    print(json.dumps(Feedback().train_reranker(), ensure_ascii=False, indent=2))


def cmd_serve(a):
    from udc_ai.service.server import serve
    serve(a)


def cmd_evaluate(a):
    """Cross-validated metrics against the reference table (udc_ai/evaluation/protocol.py)."""
    from udc_ai.evaluation import protocol as P
    from udc_ai.evaluation import reference as R
    tree = Tree.load(config.UDC_RDF, config.LABEL_LANGS)
    libros = R.load(Path(a.ref) if a.ref else R.REF_XLSX)["libros"]
    truth = P.truth_from_reference(libros, ["verificado"] if a.only_verified else None)
    learn = P.truth_from_reference(libros, [x.strip() for x in a.learn_states.split(",")]) if a.learn_states \
        else None
    results = P.load_results(a.results)
    if a.truncate:                          # baseline: the first run cut to a depth of the tree (see P.truncate)
        results = P.truncate(results, tree, a.truncate)
    if a.versus:
        # two runs as they came out (e.g. the test fold without and with learning), paired on the same documents
        names = (Path(a.results[-1]).stem + (f"_depth{a.truncate}" if a.truncate else ""), Path(a.versus).stem)
        out = P.versus(results, P.load_results([a.versus]), truth, tree, a.fold, a.folds, names)
        for row in P.table(out, modes=list(names)):
            print(f"{row[0]:<32}" + "".join(f"{x:>14}" for x in row[1:]))
        d = out["documents"]
        print(f"\n{d['evaluated']} documents in both runs" + (f" (fold {a.fold})" if a.fold is not None else "") +
              "; only in one: " + ", ".join(f"{k[8:]} {v}" for k, v in d.items() if k.startswith("only_in_")))
    else:
        out = P.crossval(results, truth, tree, a.folds, a.fold, learn)
        for row in P.table(out):
            print(f"{row[0]:<32}" + "".join(f"{x:>12}" for x in row[1:]))
        print(f"\n{out['documents']['evaluated']} documents evaluated, {out['documents']['learnable']} learnable; "
              f"{out['folds']} folds" + (f", fold {a.fold} only" if a.fold is not None else " (cross-validation)"))
    print()
    for row in P.ci_table(out["ci"]):
        print(f"{row[0]:<32}" + "".join(f"{x:>26}" for x in row[1:]))
    Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    Path(a.out).write_text(json.dumps(out, ensure_ascii=False, indent=2), encoding="utf-8")
    print("->", a.out)


def cmd_reference(a):
    from udc_ai.evaluation import reference as ref
    path = Path(a.ref) if a.ref else ref.REF_XLSX
    try:
        if a.action == "add":
            ref.add(a.paths or [str(config.BASE_DIR / "books")], path)
        elif a.action == "predictions":
            if len(a.paths) != 1 or not a.version:
                sys.exit("Uso: reference predictions <results.json> --as <versión>")
            ref.predictions(Path(a.paths[0]), a.version, path)
        elif a.action == "evaluate":
            ref.evaluate_ref(Tree.load(config.UDC_RDF, config.LABEL_LANGS), a.solo_verificados, path)
        elif a.action == "audit":
            ref.audit(Tree.load(config.UDC_RDF, config.LABEL_LANGS), a.paths, path)
        elif a.action == "verify":
            ref.verify(Tree.load(config.UDC_RDF, config.LABEL_LANGS), a.fold, a.by or "", path, a.order)
        elif a.action == "split":
            ref.split(a.fold, path)
        else:
            data = ref.load(path)
            ref.export_csv(data, path.with_suffix(".csv"))
            print(f"{len(data['libros'])} filas -> {path.with_suffix('.csv')}")
    except ref.RefError as e:
        sys.exit(str(e))


def cmd_sample(a):
    """Plan de muestra estratificada: tipo x idioma x (con/sin identificador) x (escaneado)."""
    from collections import defaultdict
    from udc_ai.documents.pdfio import read_pdf
    from udc_ai.documents.metadata import detect_doctype, detect_language, find_identifiers
    clf = None
    if a.topics:
        tree, emb, idx = _load(a.model)
        clf = Classifier(tree, idx, emb)
    rows = []
    for p in _pdfs(a.paths):
        try:
            d = read_pdf(p, ocr=False)
        except Exception as e:  # noqa: BLE001
            print("ERROR", p.name, e)
            continue
        txt = "\n".join(d.head_text)
        ids = find_identifiers(txt + "\n".join(d.tail_text))
        typ = detect_doctype("\n".join(d.head_text[:2]), ids, d.n_pages)[0]
        lang = detect_language(txt)[0] or "?"
        topic = "?"
        if clf:
            rec = build_record(d)
            s = clf.suggest(build_views(d, rec), {"item_type": typ, "lang": (lang, 0)})["suggestions"]
            topic = s[0]["main"][0]["code"][:1] if s else "?"
        rows.append({"file": str(p), "tipo": typ, "idioma": lang, "con_id": bool(ids), "escaneado": d.scanned,
                     "tema": topic, "paginas": d.n_pages})
    groups = defaultdict(list)
    for r in rows:
        groups[(r["tipo"], r["idioma"], r["con_id"], r["escaneado"], r["tema"])].append(r)
    keys = sorted(groups, key=lambda k: (len(groups[k]), k))
    picked = []
    while len(picked) < min(a.n, len(rows)) and any(groups.values()):
        for k in keys:
            if groups[k] and len(picked) < a.n:
                picked.append(groups[k].pop(0))
    with open(a.out, "w", encoding="utf-8-sig", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=list(rows[0].keys()))
        w.writeheader()
        w.writerows(picked)
    print(f"{len(rows)} PDF analizados; muestra de {len(picked)} en {a.out}")
    from collections import Counter
    for col in ("tipo", "idioma", "con_id", "escaneado", "tema"):
        print(f"  {col}: {dict(Counter(r[col] for r in picked))}")


def main():
    ap = argparse.ArgumentParser(prog="udc_ai", description="Servicio de IA de la Biblioteca UDC (sin LLM por defecto)")
    sp = ap.add_subparsers(dest="cmd", required=True)
    s = sp.add_parser("index", help="carga el RDF, muestra estadísticas y construye el índice de embeddings")
    s.add_argument("--model"); s.add_argument("--force", action="store_true"); s.set_defaults(f=cmd_index)
    s = sp.add_parser("tree", help="inspecciona el árbol cargado")
    s.add_argument("--kind"); s.add_argument("--grep"); s.add_argument("--limit", type=int, default=80); s.set_defaults(f=cmd_tree)
    s = sp.add_parser("validate", help="valida una notación UDC")
    s.add_argument("notation"); s.set_defaults(f=cmd_validate)
    s = sp.add_parser("sample", help="propone una muestra estratificada de PDF")
    s.add_argument("paths", nargs="+"); s.add_argument("--n", type=int, default=28)
    s.add_argument("--topics", action="store_true"); s.add_argument("--model")
    s.add_argument("--out", default=str(config.OUTPUT_DIR / "sample_plan.csv")); s.set_defaults(f=cmd_sample)
    s = sp.add_parser("run", help="procesa PDF y genera results.json")
    s.add_argument("paths", nargs="*"); s.add_argument("--out", default=str(config.OUTPUT_DIR / "results.json"))
    s.add_argument("--plan", help="CSV de 'sample' con la columna 'file' (en lugar de rutas)")
    s.add_argument("--limit", type=int); s.add_argument("--resume", action="store_true")
    s.add_argument("--ocr", action="store_true"); s.add_argument("--ner", action="store_true")
    s.add_argument("--verify", action="store_true"); s.add_argument("--llm", action="store_true")
    s.add_argument("--no-learning", action="store_true",
                   help="without kNN and reranker: a clean baseline for `evaluate` (see evaluation/protocol.py)")
    s.add_argument("--offline", action="store_true",
                   help="no consultar catálogos por ISBN/DOI/arXiv (por defecto sí; ver config.ENRICH_ONLINE)")
    s.add_argument("--model"); s.set_defaults(f=cmd_run)
    s = sp.add_parser("learn", help="learning examples (feedback.db) from the reference's verified rows")
    s.add_argument("results", nargs="*", default=[str(config.OUTPUT_DIR / "results.json")])
    s.add_argument("--states", help=f"reference states that count (default: {','.join(config.LEARN_STATES)})")
    s.add_argument("--ref", default=None); s.set_defaults(f=cmd_learn)
    s = sp.add_parser("train", help="reentrena el reranker con las confirmaciones"); s.set_defaults(f=cmd_train)
    s = sp.add_parser("serve", help="servicio de IA para el servidor de la biblioteca (ver service/server.py)")
    s.add_argument("--host", default=config.SERVICE_HOST); s.add_argument("--port", type=int, default=config.SERVICE_PORT)
    s.add_argument("--model")
    s.add_argument("--idle", type=float, default=config.SERVICE_IDLE_MINUTES,
                   help="minutos sin uso para liberar el modelo (0 = cargarlo al arrancar y no liberarlo)")
    s.set_defaults(f=cmd_serve)
    s = sp.add_parser("evaluate", help="cross-validated metrics against the reference table")
    s.add_argument("results", nargs="*", default=[str(config.OUTPUT_DIR / "results.json")],
                   help="one or more results.json (a document in several: the last one wins)")
    s.add_argument("--folds", type=int, default=config.EVAL_FOLDS)
    s.add_argument("--fold", type=int, default=None, help="evaluate only this fold (train/test split)")
    s.add_argument("--only-verified", action="store_true", help="truth = only rows verified by a person")
    s.add_argument("--learn-states", help="reference states the folds may learn from (default: the evaluated ones)")
    s.add_argument("--versus", help="another results.json: compare the two runs as they came out (paired intervals)")
    s.add_argument("--truncate", type=int, metavar="DEPTH",
                   help="baseline: cut the suggestions of the first run(s) to this depth of the tree (as_run only)")
    s.add_argument("--ref", default=None)
    s.add_argument("--out", default=str(config.OUTPUT_DIR / "metrics.json")); s.set_defaults(f=cmd_evaluate)
    s = sp.add_parser("reference", help="reference table reference/referencia.xlsx (see reference.py)")
    s.add_argument("action", choices=["add", "predictions", "evaluate", "export", "audit", "verify", "split"])
    s.add_argument("paths", nargs="*", help="add: folders or PDFs; predictions: results.json; audit: results.json")
    s.add_argument("--fold", type=int, default=None,
                   help="verify: only this fold (e.g. the test fold, 0); split: the test fold (default 0)")
    s.add_argument("--order", choices=["fold", "audit"], default="fold", help="verify: by name or by audit priority")
    s.add_argument("--by", help="verify: who verifies (default: the Windows user name)")
    s.add_argument("--as", dest="version", help="predictions: nombre de la versión (p. ej. v0.1.0)")
    s.add_argument("--solo-verificados", action="store_true", help="evaluate: solo filas con estado 'verificado'")
    s.add_argument("--ref", default=None, help="otro archivo de referencia (.xlsx)")
    s.set_defaults(f=cmd_reference)
    a = ap.parse_args()
    sys.exit(a.f(a) or 0)
