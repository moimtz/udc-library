"""The query language of the search boxes, shared by every search (the library server, the app's tree search).

    words          every word must appear, in any order: `redes neuronales` (the same as `redes AND neuronales`)
    "a phrase"     the words together, in this order
    a OR b         either of them (also `a | b`)
    -word          leave out what has that word (also -"a phrase", -(a OR b))
    ( )            grouping: `(chemistry OR metallurgy) process`
    978-84-...     ISBN, ISSN and other long numbers match with or without hyphens or spaces
    *  ?           wildcards: `electr*` = electr + any letters, `organi?ation` = one character
    exact          the whole text is one phrase that must appear as whole words (wildcards still work)

The usual logic: NOT (-) binds first, then AND (written or not), then OR; parentheses change it.
`metallurgy AND process OR chip` = (metallurgy AND process) OR chip. A UDC number keeps its parentheses:
`61(460)` and `(460)` are terms, not groups.

parse(query, exact) only reads the query into an expression: {"term": t}, {"and": [...]}, {"or": [...]},
{"not": e}, or None when there is nothing to search. A term has its folded text, its kind (word, phrase, number,
notation) and whether it has wildcards. Each caller decides where and how to match it (the server: the fields of an
item, with term_regex(); the app's tree: codes and names, whole words) and evaluates the expression with evaluate().
fold() is the comparison form of a text: lower case, no accents, the same length (so the offsets of a match in the
folded text are valid in the original).

The Dart port (client/app/lib/core/query.dart) follows this file; both pass shared/contracts/query_cases.json.
"""
from __future__ import annotations

import re
import unicodedata

from udc_core.syntax import check as _udc_syntax


def fold(s: str) -> str:
    """Lower-case and remove accents while keeping the exact same length, also in UTF-16 (the app's strings).
    Left as they are: Korean syllables (their decomposition is not an accent: two syllables must not become the
    same letter) and the few characters whose folded form would change length in UTF-16 (CJK compatibility
    ideographs)."""
    out = []
    for ch in s:
        if 0xAC00 <= ord(ch) <= 0xD7A3:   # Hangul syllables
            out.append(ch)
            continue
        base = unicodedata.normalize("NFD", ch)[0]
        low = base.lower()
        f = low if len(low) == 1 else base
        out.append(f if (ord(f) > 0xFFFF) == (ord(ch) > 0xFFFF) else ch)
    return "".join(out)


_NUMBER_RE = re.compile(r"^[0-9Xx][0-9Xx\s-]*$")
_NOTATION_START = re.compile(r'^[0-9(="]')
_OR = ("|", "or")
_AND = ("and", "&", "&&")


def _kind(text: str, phrase: bool) -> str:
    if _NUMBER_RE.match(text) and sum(c.isdigit() for c in text) >= 8:
        return "number"      # ISBN, ISSN: hyphens and spaces do not count
    if phrase:
        return "phrase"
    if _is_notation(text):
        return "notation"    # 61, 4.5, 821.134.2(720), 517.2/.3: the UDC analyzer reads it
    return "word"


def _is_notation(text: str) -> bool:
    return bool(_NOTATION_START.match(text)) and _udc_syntax(text) is None


def _term(text: str, phrase: bool = False, whole: bool = False) -> dict:
    t = {"text": text, "kind": _kind(text, phrase), "wild": "*" in text or "?" in text}
    if whole:
        t["whole"] = True    # exact search: whole words only
    return t


def _lex(q: str) -> list:
    """Tokens of a folded query: ("term", term), ("or",), ("and",), ("not",), ("(",), (")",)."""
    out: list = []
    i, n = 0, len(q)
    while i < n:
        c = q[i]
        if c.isspace():
            i += 1
            continue
        if c == '"':
            j = q.find('"', i + 1)
            j = n if j < 0 else j
            text = q[i + 1:j]
            i = j + 1
            if text.strip(" *?"):
                out.append(("term", _term(text, phrase=True)))
            continue
        if c == ")":
            out.append((")",))
            i += 1
            continue
        if c == "-" and i + 1 < n and q[i + 1] in "\"(":
            out.append(("not",))
            i += 1
            continue
        j = i
        while j < n and not q[j].isspace():
            j += 1
        raw = q[i:j]
        if c == "(" and not _is_notation(raw):
            out.append(("(",))
            i += 1
            continue
        if not _is_notation(raw) and ")" in raw:
            raw = raw[:raw.index(")")]   # chip) -> chip, then ")"
        i += len(raw)
        if raw in _OR:
            out.append(("or",))
        elif raw in _AND:
            out.append(("and",))
        elif raw.startswith("-") and len(raw) > 1:
            if raw[1:].strip("*?"):
                out.extend([("not",), ("term", _term(raw[1:]))])
        elif raw.strip("*?"):
            out.append(("term", _term(raw)))
    return out


class _Parser:
    def __init__(self, tokens: list):
        self.t, self.i = tokens, 0

    def peek(self):
        return self.t[self.i][0] if self.i < len(self.t) else None

    def take(self):
        self.i += 1
        return self.t[self.i - 1]

    def expr(self):
        items = [x for x in [self.conj()] if x]
        while self.peek() == "or":
            self.take()
            x = self.conj()
            if x:
                items.append(x)
        return _join("or", items)

    def conj(self):
        items = []
        while self.peek() not in (None, "or", ")"):
            if self.peek() == "and":
                self.take()
                continue
            x = self.unary()
            if x:
                items.append(x)
        return _join("and", items)

    def unary(self):
        k = self.peek()
        if k == "not":
            self.take()
            x = self.unary()
            return {"not": x} if x else None
        if k == "(":
            self.take()
            x = self.expr()
            if self.peek() == ")":
                self.take()
            return x
        if k == "term":
            return {"term": self.take()[1]}
        self.take()   # an operator where a term should be
        return None


def _join(op: str, items: list):
    flat = []
    for x in items:
        flat.extend(x[op] if op in x else [x])   # a AND (b AND c) = a AND b AND c
    if not flat:
        return None
    return flat[0] if len(flat) == 1 else {op: flat}


def parse(query: str, exact: bool = False):
    """The expression of a query (see the top of this file), or None when there is nothing to search."""
    q = fold((query or "").strip())
    if not q:
        return None
    if exact:
        text = q.strip('"')
        return {"term": _term(text, phrase=True, whole=True)} if text.strip(" *?") else None
    p = _Parser(_lex(q))
    parts = []
    while p.peek() is not None:   # a ")" with no "(" is skipped
        x = p.expr()
        if x:
            parts.append(x)
        if p.peek() == ")":
            p.take()
    return _join("and", parts)


def terms(expr, positive: bool = True) -> list[dict]:
    """The terms of an expression; positive=True leaves out those under a NOT (they are never highlighted)."""
    if expr is None:
        return []
    if "term" in expr:
        return [expr["term"]]
    if "not" in expr:
        return [] if positive else terms(expr["not"], False)
    return [t for x in expr.get("and", expr.get("or", [])) for t in terms(x, positive)]


def evaluate(expr, test) -> bool:
    """Whether something matches the expression; test(term) says whether one term matches it."""
    if expr is None:
        return False
    if "term" in expr:
        return bool(test(expr["term"]))
    if "not" in expr:
        return not evaluate(expr["not"], test)
    if "and" in expr:
        return all(evaluate(x, test) for x in expr["and"])
    return any(evaluate(x, test) for x in expr["or"])


def alternatives(expr) -> list:
    """The alternatives of the ORs that are part of what is searched (a chip each in the app): `a b OR c` ->
    [a b, c]; `(metal OR chemistry) -alloy` -> [metal, chemistry]; `(a OR b) (c OR d)` -> [a, b, c, d]. Not those
    under a NOT, nor ORs inside an alternative. None without OR."""
    out = []

    def visit(x):
        if x is None:
            return
        if "or" in x:
            out.extend(x["or"])
        elif "and" in x:
            for y in x["and"]:
                visit(y)

    visit(expr)
    return out


def describe(expr) -> str:
    """The expression written back (the chips of the app): metallurgy process, -social, (a OR b)."""
    if expr is None:
        return ""
    if "term" in expr:
        t = expr["term"]
        return f'"{t["text"]}"' if t["kind"] == "phrase" and " " in t["text"] else t["text"]
    if "not" in expr:
        inner = expr["not"]
        return "-" + (describe(inner) if "term" in inner else f"({describe(inner)})")
    if "and" in expr:
        return " ".join(f"({describe(x)})" if "or" in x else describe(x) for x in expr["and"])
    return " OR ".join(describe(x) for x in expr["or"])


def _wild(text: str) -> str:
    """Regex for one folded text: * -> letters/digits, ? -> one character, spaces -> any whitespace."""
    out = []
    for ch in text:
        if ch == "*":
            out.append(r"\w*")
        elif ch == "?":
            out.append(".")
        elif ch.isspace():
            out.append(r"\s+")
        else:
            out.append(re.escape(ch))
    return "".join(out)


def term_regex(term: dict) -> re.Pattern:
    """The regex of one term, for folded text."""
    text = term["text"]
    if term["kind"] == "number":
        body = r"[-\s]?".join(re.escape(c) for c in text if c not in "- \t")
    else:
        body = _wild(text)
    if term.get("whole"):
        body = rf"(?<!\w){body}(?!\w)"
    return re.compile(body)
