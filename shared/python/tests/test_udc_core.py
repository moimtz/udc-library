"""udc_core: the syntax check against the shared cases (shared/contracts/udc_syntax_cases.json), which the
app's tests read too, and the notation helpers the server uses for the tree.

Run from the repository root (any of the Python environments works, udc_core has no dependencies):
    server\.venv\Scripts\python.exe -m unittest discover -s shared/python/tests -t shared/python
"""
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from udc_core import notation, syntax  # noqa: E402

CASES = json.loads((HERE.parents[1] / "contracts" / "udc_syntax_cases.json").read_text(encoding="utf-8"))


class Syntax(unittest.TestCase):
    def test_good_numbers_pass(self):
        for text in CASES["good"]:
            self.assertIsNone(syntax.check(text), text)

    def test_each_mistake_is_found_where_it_is(self):
        for case in CASES["bad"]:
            e = syntax.check(case["text"])
            self.assertIsNotNone(e, case["text"])
            self.assertEqual((e["start"], e["message"]), (case["start"], case["message"]), case["text"])


class Notation(unittest.TestCase):
    def test_components(self):
        kinds = [k for k, _ in notation.tokenize('004.8:61(460)=134.2"18"')]
        self.assertEqual(kinds, ["main", "rel", "main", "paren", "lang", "time"])

    def test_nodes_for(self):
        known = {"004.8", "61", "(46)"}
        self.assertEqual(notation.nodes_for("004.85:61(460)", known), ["004.8", "61", "(46)"])


if __name__ == "__main__":
    unittest.main()
