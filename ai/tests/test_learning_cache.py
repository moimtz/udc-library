"""A PDF classified from the console (`run`, as for a bulk import) can be learnt from when a person later confirms
its UDC in the app: `run` writes the same cache entry the service writes."""
import base64
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

import numpy as np

import config
from tests.synthetic import rdf_xml
from udc_ai.tasks.udc_classify import task
from udc_ai.tasks.udc_classify.feedback import Feedback
from udc_ai.tasks.udc_classify.tree import Tree

TMP = Path(tempfile.mkdtemp())
RDF = TMP / "udc.rdf"
RDF.write_text(rdf_xml(), encoding="utf-8")
SHA256 = "ab" * 32


def record() -> dict:
    """A record as `run` writes it in results.json."""
    emb = np.arange(8, dtype=np.float32)
    return {"sha1": "c" * 40, "file": "book.pdf", "fields": {"title": {"value": "A history"}},
            "classification": {"suggestions": [{"udc": "94"}, {"udc": "82"}],
                               "_doc_embedding": base64.b64encode(emb.tobytes()).decode(),
                               "_candidates": [{"code": "94"}]}}


class LearnFromConsoleRun(unittest.TestCase):
    def setUp(self):
        d = Path(tempfile.mkdtemp(dir=TMP))
        patches = [mock.patch.object(config, "SERVICE_CACHE", d / "service_cache"),
                   mock.patch.object(config, "RERANKER_PATH", d / "reranker.pkl")]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        self.fb = Feedback(d / "feedback.db")
        self.addCleanup(self.fb.db.close)
        self.tree = Tree.load(RDF)

    def test_cache_written_by_run_is_learnt_from(self):
        rec = record()
        self.assertEqual(task.write_cache(rec, SHA256, "book.pdf"), SHA256)
        self.assertIn("_doc_embedding", rec["classification"])     # results.json keeps what `learn` reads
        out = task._learn({"sha256": SHA256, "notation": "94"}, self.tree, self.fb, SimpleNamespace(reranker=None))
        self.assertTrue(out["learned"], out)
        self.assertEqual(out["rank"], 1)                            # it was the first suggestion
        self.assertEqual(self.fb.count(), 1)
        again = task._learn({"sha256": SHA256, "notation": "94"}, self.tree, self.fb, SimpleNamespace(reranker=None))
        self.assertEqual(again["reason"], "already learned")

    def test_without_cache_nothing_is_learnt(self):
        out = task._learn({"sha256": SHA256, "notation": "94"}, self.tree, self.fb, SimpleNamespace(reranker=None))
        self.assertEqual(out, {"learned": False, "reason": "not analysed"})
        self.assertEqual(self.fb.count(), 0)


if __name__ == "__main__":
    unittest.main()
