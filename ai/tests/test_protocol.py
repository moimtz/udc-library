"""Tests of the evaluation protocol, the reference audit and verification, Wikidata (mocked: no network)
and the finer music rules. Synthetic UDC tree and dummy embedder, as in test_all.py."""
import base64
import builtins
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import numpy as np

import config
from tests.synthetic import rdf_xml
from udc_ai.documents import music
from udc_ai.evaluation import protocol as P
from udc_ai.evaluation import reference as R
from udc_ai.evaluation.evaluate import evaluate, hierarchy
from udc_ai.tasks.metadata import enrich, wikidata
from udc_ai.tasks.udc_classify.classify import Classifier
from udc_ai.tasks.udc_classify.embed import Embedder, UDCIndex
from udc_ai.tasks.udc_classify.notation import validate
from udc_ai.tasks.udc_classify.tree import Tree

TMP = Path(tempfile.mkdtemp())
RDF = TMP / "udc.rdf"
RDF.write_text(rdf_xml(), encoding="utf-8")


def sha_in_fold(f: int, salt: int = 0) -> str:
    """A fake SHA-256 that falls in fold f (fold = int(sha[:12], 16) % EVAL_FOLDS)."""
    return f"{salt * config.EVAL_FOLDS + f:012x}" + "a" * 52


class Base(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tree = Tree.load(RDF)
        cls.emb = Embedder("dummy")
        cls.idx = UDCIndex.load_or_build(cls.tree, cls.emb, TMP / "idx", progress=False)

    def clf(self, **kw):
        return Classifier(self.tree, self.idx, self.emb, **kw)

    def result(self, sha1, text, ctx=None):
        r = self.clf().suggest({"front": text, "toc": "", "body": "", "tail": ""}, ctx or {})
        return {"file": f"{sha1}.pdf", "sha1": sha1, "fields": {}, "item_type": {"value": "book"},
                "classification": r}


class TestFolds(unittest.TestCase):
    def test_fold_is_stable_and_in_range(self):
        for f in range(config.EVAL_FOLDS):
            self.assertEqual(P.fold_of(sha_in_fold(f, 3)), f)
        s = "7ecd1c25671a1ff6ce75f06d9d95883f30cf1e932d36727d69b191f5d9571ced"
        self.assertEqual(P.fold_of(s), P.fold_of(s))
        self.assertIn(P.fold_of(s, 10), range(10))

    def test_truth_from_reference(self):
        rows = [{"sha1": "a", "sha256": sha_in_fold(0), "udc": "94", "estado": "propuesto"},
                {"sha1": "b", "sha256": sha_in_fold(1), "udc": "53", "estado": "pendiente"},
                {"sha1": "c", "sha256": sha_in_fold(2), "udc": "", "estado": "verificado"}]
        self.assertEqual(list(P.truth_from_reference(rows)), ["a"])
        self.assertEqual(list(P.truth_from_reference(rows, ["verificado"])), [])


class TestHierarchicalMetrics(Base):
    def test_hierarchy(self):
        t = self.tree
        self.assertEqual(hierarchy(t, "94", "94"), (2, 2, 2))
        self.assertEqual(hierarchy(t, "90", "94"), (1, 2, 2))     # siblings under 9: one shared ancestor
        self.assertEqual(hierarchy(t, "51", "94"), (0, 2, 2))
        self.assertIsNone(hierarchy(t, "999.999", "94"))

    def test_evaluate_alternatives_and_hierarchy(self):
        res = [{"sha1": "x", "file": "x.pdf", "fields": {}, "item_type": {"value": "book"},
                "classification": {"suggestions": [{"udc": "90"}]}}]
        m = evaluate(res, {"x": {"udc": "94", "alternatives": "90 ; 53"}}, self.tree, key=lambda r: r["sha1"])
        self.assertEqual(m["clase_principal_top1"], 0.0)
        self.assertEqual(m["main_top1_accepted"], 1.0)           # 90 is an accepted alternative
        self.assertEqual(m["hierarchical_precision"], 0.5)
        self.assertEqual(m["mean_tree_distance"], 2.0)


class TestCrossValidation(Base):
    def test_no_leakage(self):
        """A label only the document itself carries must not help it (it would, if the document learnt from
        itself); the same label carried by an identical document of ANOTHER fold must help (learning works)."""
        text = "law jurisprudence court legal statutes"
        d0, d1 = self.result("d0", text), self.result("d1", text)
        cands = [c["code"] for c in d0["classification"]["_candidates"]]
        self.assertIn("62", cands)
        truth = {"d0": {"udc": "62", "sha256": sha_in_fold(0)}, "d1": {"udc": "62", "sha256": sha_in_fold(1)}}
        with_twin = P.crossval([d0, d1], truth, self.tree, only_fold=0, modes=("zero_shot", "knn"))
        self.assertEqual(with_twin["predictions"]["knn"]["d0"][0], "62")          # learnt from d1 (fold 1)
        self.assertNotEqual(with_twin["predictions"]["zero_shot"]["d0"][0], "62")
        alone = P.crossval([d0], {"d0": truth["d0"]}, self.tree, only_fold=0, modes=("zero_shot", "knn"))
        self.assertNotEqual(alone["predictions"]["knn"]["d0"][0], "62")           # never from itself
        self.assertEqual(alone["documents"]["evaluated"], 1)

    def test_all_modes_and_table(self):
        topics = [("music score for piano concerto symphony", "78"), ("mathematics algebra theorem proof", "51"),
                  ("law jurisprudence court legal", "34"), ("physics quantum energy mechanics", "53")]
        results, truth = [], {}
        for i in range(40):
            text, code = topics[i % 4]
            results.append(self.result(f"s{i}", f"{text} doc{i}"))
            truth[f"s{i}"] = {"udc": code, "sha256": sha_in_fold(i % config.EVAL_FOLDS, i)}
        out = P.crossval(results, truth, self.tree)
        for m in ("as_run",) + P.MODES:
            self.assertEqual(out[m]["documentos_evaluados"], 40)
        self.assertGreaterEqual(out["knn"]["clase_principal_top1"], out["zero_shot"]["clase_principal_top1"])
        self.assertTrue(all(out["reranker_trained_in_folds"].values()))
        rows = P.table(out)
        self.assertEqual(rows[0], ("metric", "as_run", "zero_shot", "knn", "reranker"))
        for r in out["predictions"]["reranker"].values():
            for u in r:
                self.assertFalse([m for lv, m in validate(u, self.tree) if lv == "error"])


class TestReferenceTools(Base):
    def test_audit_priorities(self):
        rows = [{"archivo": "bad.pdf", "sha256": sha_in_fold(0), "udc": "568.1", "estado": "propuesto"},
                {"archivo": "lang.pdf", "sha256": sha_in_fold(1), "udc": "94", "language": "es",
                 "estado": "propuesto"},
                {"archivo": "ok.pdf", "sha256": sha_in_fold(2), "udc": "94=134.2", "language": "es",
                 "estado": "propuesto"},
                {"archivo": "thesis.pdf", "sha256": sha_in_fold(3), "udc": "94", "type": "thesis",
                 "estado": "verificado"}]
        out = {r["archivo"]: r for r in R.audit_rows(rows, self.tree)}
        self.assertEqual(out["bad.pdf"]["priority"], 100)          # cancelled class
        self.assertEqual(out["lang.pdf"]["priority"], 10)          # Spanish text, no =134.2
        self.assertEqual(out["ok.pdf"]["priority"], 0)
        self.assertEqual(out["thesis.pdf"]["priority"], 0)         # verified: soft issues do not count
        self.assertIn("(043.2)", out["thesis.pdf"]["issues"])

    def test_audit_against_classifier(self):
        r = self.result("s1", "history of Spain revolutions")
        rows = [{"archivo": "a.pdf", "sha1": "s1", "sha256": sha_in_fold(0), "udc": "51", "estado": "propuesto"}]
        out = R.audit_rows(rows, self.tree, [r])[0]
        self.assertEqual(out["priority"], 30)                      # 9.. vs 5..: another main division
        self.assertTrue(out["system_top1"].startswith("94"))

    def test_verify_is_blind_and_saves(self):
        ref = TMP / "ref.xlsx"
        row = {"sha256": sha_in_fold(0), "sha1": "s", "archivo": "a.pdf", "ruta": "a.pdf", "title": "Historia",
               "udc": "94=134.2", "estado": "propuesto", "fuente_udc": "otra IA"}
        R.save({"libros": [row], "pred": [], "resumen": []}, ref)
        prompts = []
        answers = iter(["94(460)=134.2", ""])                       # mine differs; Enter keeps mine

        def fake_input(p=""):
            prompts.append(p)
            return next(answers)
        with mock.patch.object(builtins, "input", fake_input), mock.patch("builtins.print"):
            self.assertEqual(R.verify(self.tree, fold=0, by="T", ref=ref), 1)
        self.assertTrue(prompts[0].startswith("Your UDC (blind)"))   # asked before anything is shown
        saved = R.load(ref)["libros"][0]
        self.assertEqual((saved["udc"], saved["estado"]), ("94(460)=134.2", "verificado"))
        self.assertIn("propuesta anterior: 94=134.2", saved["nota_udc"])
        self.assertTrue(saved["revisado"].startswith("T "))

    def test_split_writes_train_and_test_plans(self):
        books, out = TMP / "books_split", TMP / "out_split"
        books.mkdir(exist_ok=True)
        rows = []
        for i in range(10):
            (books / f"p{i}.pdf").write_bytes(b"%PDF")
            rows.append({"sha256": sha_in_fold(i % config.EVAL_FOLDS, i), "sha1": f"s{i}", "archivo": f"p{i}.pdf",
                         "ruta": f"p{i}.pdf", "udc": "94", "estado": "propuesto"})
        rows.append({"sha256": sha_in_fold(0, 99), "sha1": "gone", "archivo": "gone.pdf", "ruta": "gone.pdf",
                     "udc": "94", "estado": "propuesto"})                     # not on disk: left out
        ref = TMP / "ref_split.xlsx"
        R.save({"libros": rows, "pred": [], "resumen": []}, ref)
        with mock.patch.object(config, "BOOKS_DIR", books), mock.patch("builtins.print"):
            paths = R.split(0, ref, out)
        import csv
        read = lambda p: list(csv.DictReader(open(p, encoding="utf-8-sig")))
        test, train = read(paths["test"]), read(paths["train"])
        self.assertEqual(len(test), 2)
        self.assertEqual(len(train), 8)
        self.assertTrue(all(r["fold"] == "0" for r in test) and all(r["fold"] != "0" for r in train))
        self.assertTrue(all(Path(r["file"]).is_absolute() and Path(r["file"]).exists() for r in test + train))


class TestConfidenceIntervals(Base):
    @staticmethod
    def doc(sha1, udc):
        return {"sha1": sha1, "file": f"{sha1}.pdf", "fields": {}, "item_type": {"value": "book"},
                "classification": {"suggestions": [{"udc": udc}] if udc else []}}

    def test_point_values_match_evaluate_and_intervals_contain_them(self):
        truth = {f"d{i}": {"udc": "94", "sha256": sha_in_fold(0, i)} for i in range(20)}
        a = [self.doc(f"d{i}", "94" if i < 5 else "90") for i in range(20)]          # 5/20 right
        b = [self.doc(f"d{i}", "94" if i < 15 else ("51" if i < 19 else "")) for i in range(20)]   # 15/20
        out = P.versus(a, b, truth, self.tree, names=("a", "b"))
        ci = out["ci"]
        self.assertEqual(ci["documents"], 20)
        for name in ("a", "b"):
            m = ci["modes"][name]
            self.assertAlmostEqual(m["top1"][0], out[name]["clase_principal_top1"], places=3)
            self.assertAlmostEqual(m["hf1"][0], out[name]["hierarchical_f1"], places=3)
            self.assertAlmostEqual(m["dist"][0], out[name]["mean_tree_distance"], places=2)
            for k in ("top1", "hf1", "dist"):
                self.assertLessEqual(m[k][1], m[k][0])
                self.assertLessEqual(m[k][0], m[k][2])
        d = ci["pairs"]["b - a"]["top1"]
        self.assertAlmostEqual(d[0], 0.5, places=3)
        self.assertGreater(d[1], 0)                 # the whole interval above 0: b is better, not by chance
        self.assertGreater(d[3], 0.95)
        self.assertTrue(P.ci_table(ci))

    def test_identical_runs_have_zero_difference(self):
        truth = {f"d{i}": {"udc": "94", "sha256": sha_in_fold(1, i)} for i in range(10)}
        a = [self.doc(f"d{i}", "94" if i % 2 else "53") for i in range(10)]
        out = P.versus(a, a, truth, self.tree, names=("a", "b"))
        self.assertEqual(out["ci"]["pairs"]["b - a"]["top1"][:3], [0.0, 0.0, 0.0])

    def test_versus_uses_shared_documents_of_the_fold(self):
        truth = {"x": {"udc": "94", "sha256": sha_in_fold(0)}, "y": {"udc": "94", "sha256": sha_in_fold(0, 1)},
                 "z": {"udc": "94", "sha256": sha_in_fold(2)}}
        a = [self.doc("x", "94"), self.doc("y", "94"), self.doc("z", "94")]
        b = [self.doc("x", "90"), self.doc("z", "90")]
        out = P.versus(a, b, truth, self.tree, only_fold=0, names=("a", "b"))
        self.assertEqual(out["documents"], {"evaluated": 1, "only_in_a": 1, "only_in_b": 0})

    def test_crossval_reports_intervals(self):
        topics = [("mathematics algebra theorem proof", "51"), ("law jurisprudence court legal", "34")]
        results, truth = [], {}
        for i in range(20):
            text, code = topics[i % 2]
            results.append(self.result(f"c{i}", f"{text} doc{i}"))
            truth[f"c{i}"] = {"udc": code, "sha256": sha_in_fold(i % config.EVAL_FOLDS, i)}
        out = P.crossval(results, truth, self.tree, modes=("zero_shot", "knn"))
        self.assertEqual(set(out["ci"]["modes"]), {"as_run", "zero_shot", "knn"})
        self.assertIn("knn - zero_shot", out["ci"]["pairs"])
        self.assertAlmostEqual(out["ci"]["modes"]["knn"]["top1"][0], out["knn"]["clase_principal_top1"], places=3)


class FakeWikidata:
    """Canned answers of wbsearchentities / wbgetentities for two people and one work."""
    ENT = {
        "Q1": {"labels": {"en": {"value": "José Joaquín Fernández de Lizardi"}},
               "descriptions": {"en": {"value": "Mexican writer"}},
               "claims": {"P31": [{"mainsnak": {"datavalue": {"value": {"id": "Q5"}}}}],
                          "P106": [{"mainsnak": {"datavalue": {"value": {"id": "Q36180"}}}}],
                          "P27": [{"mainsnak": {"datavalue": {"value": {"id": "Q96"}}}}],
                          "P569": [{"mainsnak": {"datavalue": {"value": {"time": "+1776-11-15T00:00:00Z"}}}}]}},
        "Q2": {"labels": {"en": {"value": "James Stewart"}}, "descriptions": {"en": {"value": "American actor"}},
               "claims": {"P31": [{"mainsnak": {"datavalue": {"value": {"id": "Q5"}}}}],
                          "P106": [{"mainsnak": {"datavalue": {"value": {"id": "Q33999"}}}}]}},
        "Q3": {"labels": {"en": {"value": "James Stewart"}},
               "descriptions": {"en": {"value": "Canadian mathematician, author of calculus textbooks"}},
               "claims": {"P31": [{"mainsnak": {"datavalue": {"value": {"id": "Q5"}}}}],
                          "P106": [{"mainsnak": {"datavalue": {"value": {"id": "Q170790"}}}}]}},
        "W1": None,
        "Q9": {"labels": {"en": {"value": "The Mangy Parrot"}},
               "aliases": {"es": [{"value": "El Periquillo Sarniento"}]},
               "claims": {"P31": [{"mainsnak": {"datavalue": {"value": {"id": "Q7725634"}}}}],
                          "P136": [{"mainsnak": {"datavalue": {"value": {"id": "Q1"}}}}],
                          "P50": [{"mainsnak": {"datavalue": {"value": {"id": "Q1"}}}}]}},
    }
    LABELS = {"Q36180": "writer", "Q96": "Mexico", "Q33999": "actor", "Q170790": "mathematician",
              "Q7725634": "literary work"}
    SEARCH = {"el periquillo sarniento": ["Q9"], "jose joaquin fernandez de lizardi": ["Q1"],
              "james stewart": ["Q2", "Q3"]}

    def __call__(self, url, params):
        if params["action"] == "wbsearchentities":
            return {"search": [{"id": q} for q in self.SEARCH.get(wikidata._norm(params["search"]), [])]}
        ents = {}
        for q in params["ids"].split("|"):
            if q in self.ENT and self.ENT[q]:
                ents[q] = self.ENT[q]
            elif q in self.LABELS:
                ents[q] = {"labels": {"en": {"value": self.LABELS[q]}}}
        return {"entities": ents}


class TestWikidata(Base):
    def setUp(self):
        self._patches = [mock.patch.object(wikidata, "_get_json", FakeWikidata()),
                         mock.patch.object(enrich, "_cache", {}), mock.patch.object(enrich, "_save_cache", lambda: None),
                         mock.patch.object(wikidata, "MIN_INTERVAL", 0.0)]
        for p in self._patches:
            p.start()

    def tearDown(self):
        for p in self._patches:
            p.stop()

    def test_clean_title(self):
        self.assertEqual(wikidata.clean_title("El periquillo sarniento Tomo 4 (1830)"), "El periquillo sarniento")
        self.assertEqual(wikidata.clean_title("Calculus 9th edition"), "Calculus")

    def test_work_by_alias_in_document_language(self):
        w = wikidata.work(["El_periquillo_sarniento_Tomo_4_(1830)"], "es")
        self.assertEqual(w["qid"], "Q9")
        self.assertEqual(w["kinds"], ["literary work"])
        self.assertEqual(w["people"][0]["country_code"], "MX")
        self.assertIsNone(wikidata.work(["Una obra que no existe"], "es"))

    def test_person_and_namesakes(self):
        p = wikidata.person("José Joaquín Fernández de Lizardi", 1830)
        self.assertEqual((p["country"], p["born"], p["occupations"]), ("Mexico", 1776, ["writer"]))
        self.assertIsNone(wikidata.person("José Joaquín Fernández de Lizardi", 1700))   # born after the document
        self.assertEqual(wikidata.person("James Stewart")["qid"], "Q2")                  # no chooser: the first one
        pick_math = lambda cands: next(c for c in cands if "mathematician" in c["occupations"])
        self.assertEqual(wikidata.person("James Stewart", 2020, "en", pick_math)["qid"], "Q3")
        v = wikidata.view([wikidata.person("José Joaquín Fernández de Lizardi")], None)
        self.assertIn("Mexican writer", v)

    def test_literature_gets_the_authors_country(self):
        people = [wikidata.person("José Joaquín Fernández de Lizardi")]
        views = {"front": "Literature. Literatures of individual languages", "toc": "", "body": "", "tail": ""}
        r = self.clf().suggest(views, {"people": people, "lang": ("es", 0.9)})
        top = r["suggestions"][0]
        self.assertTrue(any(x.notation == "82" for x in self.tree.path(self.tree.get(top["main"][0]["code"]))))
        self.assertIn("(72)", top["udc"])                          # Mexico in the synthetic tree
        self.assertEqual(top["aux"]["place"]["source"], "wikidata")
        config_old = config.WIKIDATA_LITERATURE_PLACE
        try:
            config.WIKIDATA_LITERATURE_PLACE = False
            r = self.clf().suggest(views, {"people": people, "lang": ("es", 0.9)})
            self.assertNotIn("(72)", r["suggestions"][0]["udc"])
        finally:
            config.WIKIDATA_LITERATURE_PLACE = config_old

    def test_disabled(self):
        with mock.patch.object(config, "WIKIDATA_ENABLED", False):
            self.assertIsNone(wikidata.lookup([{"name": "James Stewart"}], ["x"], 2020, "en"))


class TestLiteratureByLanguage(unittest.TestCase):
    """UDC rule 821 + language number (=134.2 -> 821.134.2), applied over what the embeddings found."""
    @classmethod
    def setUpClass(cls):
        rdf = TMP / "lit.rdf"
        rdf.write_text(rdf_xml([("821.134.2", "Spanish literature", "821"), ("821.111", "English literature", "821"),
                                ("821.852", "Some other literature", "821")]), encoding="utf-8")
        cls.tree = Tree.load(rdf)

    def test_rewrite(self):
        from udc_ai.tasks.udc_classify.classify import literature_rewrite
        t = self.tree
        other = t.get("821.852")
        self.assertEqual(literature_rewrite(t, other, None, "=134.2").notation, "821.134.2")
        self.assertEqual(literature_rewrite(t, other, "Spanish", "=111").notation, "821.134.2")  # the work wins
        self.assertIsNone(literature_rewrite(t, t.get("821.134.2"), None, "=134.2"))             # already there
        self.assertIsNone(literature_rewrite(t, t.get("94"), None, "=134.2"))                    # not literature
        self.assertIsNone(literature_rewrite(t, other, None, None))


class TestMusicRules(unittest.TestCase):
    def c(self, txt, ps=0):
        return music.classify(txt, music.StaffInfo(per_system=ps))["mains"]

    def test_sacred_and_stage(self):
        self.assertEqual(self.c("Requiem K. 626"), ["783.29"])
        self.assertEqual(self.c("Le nozze di Figaro, opera buffa. Piano reduction"), ["782.7", "78.089.7"])
        self.assertEqual(self.c("Die Fledermaus. Operette"), ["782.8"])
        self.assertEqual(self.c("Madrigali a cinque voci"), ["784.15"])

    def test_instrument_pitch_and_accompaniment(self):
        self.assertEqual(self.c("Concerto for alto saxophone and orchestra"), ["785.6", "780.643.2.013"])
        self.assertEqual(self.c("Sonata for flute and piano", 2), ["780.8", "780.641.2", "78.082.2", "78.087.2"])
        self.assertEqual(self.c("Viola sonata"), ["780.8", "780.614.333", "78.082.2"])   # 'alto' rule untouched
        self.assertEqual(self.c("Bass clarinet solo")[:2], ["780.8", "780.643.1.015.2"])

    def test_extras_are_capped(self):
        m = self.c("Maple Leaf Rag, ragtime, arranged for piano, easy pieces for beginners", 2)
        self.assertEqual(m[:3], ["780.8", "780.616.433", "78.085.3"])
        self.assertLessEqual(len(m) - 3, music.MAX_EXTRAS)

    def test_every_rule_notation_is_valid_syntax(self):
        codes = [c for _, c, *_ in music.GENRES + music.INSTRUMENTS + music.FORMS + music.EXTRAS]
        for c in codes + [i + s for i in music.PITCHED for _, s in music.PITCH]:
            self.assertFalse([m for lv, m in validate(c) if lv == "error"], c)


class TestTruncateBaseline(unittest.TestCase):
    def test_cut_to_a_depth_of_the_tree(self):
        tree = Tree.load(RDF)
        runs = [{"sha1": "a", "classification": {"suggestions": [
            {"udc": "330.322.014.3(075.8)=111"}, {"udc": "94"}, {"udc": "999.9"}]}}]
        cut = P.truncate(runs, tree, 3)
        self.assertEqual([s["udc"] for s in cut[0]["classification"]["suggestions"]],
                         ["330.322", "94", "999.9"])        # shallower codes and codes outside the tree stay
        self.assertEqual(runs[0]["classification"]["suggestions"][0]["udc"], "330.322.014.3(075.8)=111")
        self.assertEqual(P.truncate(runs, tree, 1)[0]["classification"]["suggestions"][0]["udc"], "3")


if __name__ == "__main__":
    unittest.main()
