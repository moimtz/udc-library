"""udc_core against the shared cases (shared/contracts/*.json), which the app's tests read too: the syntax check, the
UDC analyzer and the query parser.

Run from the repository root (any of the Python environments works, udc_core has no dependencies):
    server\\.venv\\Scripts\\python.exe -m unittest discover -s shared/python/tests -t shared/python/tests
"""
import json
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))

from udc_core import analyze, query, syntax  # noqa: E402

CONTRACTS = HERE.parents[1] / "contracts"


def cases(name: str) -> dict:
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


SYNTAX = cases("udc_syntax_cases.json")
ANALYSIS = cases("udc_analysis_cases.json")
QUERY = cases("query_cases.json")


class Syntax(unittest.TestCase):
    def test_good_numbers_pass(self):
        for text in SYNTAX["good"]:
            self.assertIsNone(syntax.check(text), text)

    def test_each_mistake_is_found_where_it_is(self):
        for case in SYNTAX["bad"]:
            e = syntax.check(case["text"])
            self.assertIsNotNone(e, case["text"])
            self.assertEqual((e["start"], e["message"]), (case["start"], case["message"]), case["text"])


class Analysis(unittest.TestCase):
    tree = set(ANALYSIS["tree"])
    cancelled = ANALYSIS["cancelled"]

    def test_shared_cases(self):
        for case in ANALYSIS["cases"]:
            got = [p.to_json() for p in analyze.analyze(case["text"], self.tree, self.cancelled)]
            self.assertEqual(got, case["parts"], case["text"])

    def test_nodes_for(self):
        for case in ANALYSIS["cases"]:
            self.assertEqual(analyze.nodes_for(case["text"], self.tree), case["nodes"], case["text"])

    def test_nodes_version_in_the_cases(self):
        self.assertEqual(ANALYSIS["nodes_version"], analyze.NODES_VERSION)

    def test_parts_cover_the_text(self):
        for case in ANALYSIS["cases"]:
            text = case["text"]
            for p in case["parts"]:
                self.assertEqual(text[p["start"]:p["end"]], p["text"], text)

    def test_every_tree_code_is_itself(self):
        # every code of the fixture (but the signs and the A/Z group) reads as one exact part with its own class
        for code in self.tree - {"+", "/", ":", "::", "[]", "*", "A/Z"}:
            parts = analyze.analyze(code, self.tree)
            self.assertEqual([(p.code, p.status) for p in parts], [(code, "exact")], code)

    def test_points(self):
        for good in ["5", "51", "517", "517.2", "821.134.2", "004.8", "53.08", "025.4.01", "0.021.2", "621.039"]:
            self.assertTrue(analyze.points_ok(good), good)
        for bad in ["5.1888888", "51.7", "5171", "517.", "517..2", "821.1342"]:
            self.assertFalse(analyze.points_ok(bad), bad)

    def test_lex_completes_ranges_without_the_tree(self):
        pieces = [(p.kind, p.text, p.value) for p in analyze.lex("517.2/.3") if p.kind != "sign"]
        self.assertEqual(pieces, [("main", "517.2", "517.2"), ("main", ".3", "517.3")])
        self.assertEqual([p.value for p in analyze.lex("622.341.1/.2")][-1], "622.341.2")


class Query(unittest.TestCase):
    def test_shared_parse_cases(self):
        for case in QUERY["parse"]:
            got = query.parse(case["query"], case["exact"])
            self.assertEqual(got, case["expr"], case["query"])
            self.assertEqual(query.describe(got), case["describe"], case["query"])

    def test_shared_alternatives(self):
        for case in QUERY["alternatives"]:
            got = query.alternatives(query.parse(case["query"], case["exact"]))
            self.assertEqual([query.describe(x) for x in got], case["alternatives"], case["query"])

    def test_logic(self):
        e = query.parse("metallurgy AND process OR chip")

        def has(*words):
            return lambda t: t["text"] in words
        self.assertTrue(query.evaluate(e, has("chip")))
        self.assertTrue(query.evaluate(e, has("metallurgy", "process")))
        self.assertFalse(query.evaluate(e, has("metallurgy")))
        n = query.parse("-(a OR b) c")
        self.assertTrue(query.evaluate(n, has("c")))
        self.assertFalse(query.evaluate(n, has("a", "c")))
        self.assertEqual([t["text"] for t in query.terms(n)], ["c"])   # the NOT terms are not painted

    def test_fold_keeps_the_length(self):
        for case in QUERY["fold"]:
            self.assertEqual(query.fold(case["text"]), case["folded"], case["text"])
            self.assertEqual(len(case["folded"]), len(case["text"]))

    def test_term_regex(self):
        isbn = query.term_regex(query.parse("978-84-291-4340-9")["term"])
        self.assertTrue(isbn.search("isbn 9788429143409"))
        self.assertTrue(isbn.search("978 84 291 4340 9"))
        wild = query.term_regex(query.parse("electr*")["term"])
        self.assertTrue(wild.search("electronica"))
        whole = query.term_regex(query.parse("red", exact=True)["term"])
        self.assertTrue(whole.search("una red neuronal"))
        self.assertFalse(whole.search("redes"))
        self.assertIsInstance(whole, re.Pattern)


if __name__ == "__main__":
    unittest.main()
