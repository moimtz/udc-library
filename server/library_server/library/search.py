"""Search used by the app from v0.2: a UDC-number box and a text box, both free by default.

Text box (smart_text_matcher)
    Free search (default), always ignoring case and accents:
      words          every word must appear (in any field chosen), in any order: `redes neuronales`
      "a phrase"     the words together, in this order
      a OR b         either of them (also `a | b`)
      a AND b        both (the same as `a b`; also `a & b`)
      ( )            grouping; without them AND goes before OR: `a b OR c` = (a AND b) OR c
      978-84-...     ISBN, ISSN and other long numbers match with or without hyphens or spaces
      -word          items with that word are left out (also -"a phrase", -(a OR b))
      *  ?           wildcards: `electr*` = electr + any letters, `organi?ation` = one character
    A term matches anywhere in a field ("red" also finds "redes"); the language is udc_core/query.py's.
    With OR, each item also says which alternatives it matches (`alts`: their order in query.alternatives), so the
    app shows one chip per alternative with its count and can list only its items.
    Exact search: the whole text is one phrase that must appear as whole words (wildcards still work).

UDC box (udc_filter)
    Free search (default): every component typed must appear in one of the item's UDC numbers, itself or one
    of its subdivisions. `61` finds 616.1 and 004.8:61; `004.8:61` finds items that have both (the signs between
    the components are not compared, so the user narrows the search component by component); `(460)` finds
    616(460.1). A trailing * is accepted (it means the same).
    Exact search: the item's UDC number is exactly the one typed (spaces ignored); * and ? are wildcards.
    Include cancelled: an item classed with a cancelled number whose replacement falls under the searched one is
    also found (e.g. a book classed with an old 568.1 is found when searching for its replacement).
"""
import json
import re

from udc_core import analyze, query
from udc_core.query import fold


# ------------------------------------------------------------------------------------------------ text
def smart_text_matcher(text: str, exact: bool = False):
    """match(fields: {code: text}, alts=None) -> {code: spans} when the item matches, else None. The language is
    udc_core/query.py's (AND, OR, -, parentheses, phrases, wildcards); a term matches anywhere in a field. The spans
    are those of the terms that are not under a NOT; offsets refer to the original text (fold keeps the length).
    alts: a list that receives the indexes of the alternatives of the ORs (query.alternatives) the item matches;
    match.alternatives says how many the query has (0 without OR)."""
    expr = query.parse(text, exact)
    if expr is None:
        return None
    regex = {id(t): query.term_regex(t) for t in query.terms(expr, positive=False)}
    shown = {id(t) for t in query.terms(expr)}
    alternatives = query.alternatives(expr)

    def match(fields: dict[str, str], alts: list | None = None):
        folded = {k: fold(v) for k, v in fields.items() if v}
        found: dict[int, dict[str, list[list[int]]]] = {}   # term -> field -> spans

        def test(t: dict) -> bool:
            if id(t) not in found:
                rx = regex[id(t)]
                found[id(t)] = {k: [[m.start(), m.end()] for m in rx.finditer(v) if m.end() > m.start()][:100]
                                for k, v in folded.items()}
                found[id(t)] = {k: v for k, v in found[id(t)].items() if v}
            return bool(found[id(t)])

        if not query.evaluate(expr, test):
            return None
        if alts is not None:
            alts.extend(i for i, a in enumerate(alternatives) if query.evaluate(a, test))
        for t in query.terms(expr):   # every term shown, also those the evaluation did not need (a OR b)
            test(t)
        hits: dict[str, list[list[int]]] = {}
        for tid, by_field in found.items():
            if tid in shown:
                for k, spans in by_field.items():
                    room = 100 - len(hits.get(k, []))
                    if room > 0:
                        hits.setdefault(k, []).extend(spans[:room])
        return hits

    match.alternatives = len(alternatives)
    return match


# ------------------------------------------------------------------------------------------------ UDC
def _key(kind: str, text: str) -> str:
    """Comparable form of one component: no dots or spaces, and without the closing ) or " so that a prefix
    means a subdivision: (46 is a prefix of (460, "18 of "1850."""
    t = text.replace(" ", "")
    if kind in ("place", "form", "ethnic"):
        kind = "paren"
    if kind in ("paren", "time") and len(t) > 1 and t[-1] in ')"':
        t = t[:-1]
    return kind + ":" + t.replace(".", "")


def components(udc_text: str) -> list[tuple[str, str]]:
    """[(key, original text)] of the components of one UDC number (signs left out). The end of a range counts as
    what it stands for: in 517.2/.3, ".3" is 517.3 (not class 3)."""
    return [(_key(p.kind, p.value), p.text) for p in analyze.lex(udc_text) if p.kind not in ("sign", "unknown")]


def _component_spans(udc_text: str, wanted: list[str]) -> list[list[int]]:
    """Offsets in udc_text of the components whose key starts with one of `wanted`."""
    out = []
    for p in analyze.lex(udc_text):
        if p.kind in ("sign", "unknown"):
            continue
        if any(_key(p.kind, p.value).startswith(w) for w in wanted):
            out.append([p.start, p.end])
    return out


def _wild_full(text: str) -> re.Pattern:
    body = "".join(".*" if c == "*" else "." if c == "?" else re.escape(c) for c in text)
    return re.compile(f"^{body}$", re.I)


_cancelled_cache: tuple[tuple, list[tuple[str, list[str]]]] | None = None


def _cancelled_pairs(conn) -> list[tuple[str, list[str]]]:
    """[(key of the cancelled notation, keys of its replacements)], parsed once while the table is unchanged
    (parsing the ~12 000 rows takes most of a second)."""
    global _cancelled_cache
    stamp = tuple(conn.execute("SELECT COUNT(*), COALESCE(MAX(rowid), 0) FROM udc_cancelled").fetchone())
    if _cancelled_cache and _cancelled_cache[0] == stamp:
        return _cancelled_cache[1]
    pairs = []
    for code, replaced_by in conn.execute("SELECT code, replaced_by FROM udc_cancelled"):
        try:
            targets = json.loads(replaced_by)
        except ValueError:
            continue
        old = components(code)
        if old:
            pairs.append((old[0][0], [k for t in targets for k, _ in components(t)]))
    _cancelled_cache = (stamp, pairs)
    return pairs


def _cancelled_alternatives(conn, query_keys: list[str]) -> dict[str, list[str]]:
    """For each query component: keys of cancelled notations replaced by a class under it."""
    out: dict[str, list[str]] = {k: [] for k in query_keys}
    for old, targets in _cancelled_pairs(conn):
        for q in query_keys:
            if old not in out[q] and any(k.startswith(q) for k in targets):
                out[q].append(old)
    return out


def udc_filter(conn, query: str, exact: bool = False, include_cancelled: bool = False):
    """keep(item) -> spans in item['udc_text'] (possibly empty) when the item matches, else None."""
    q = query.strip()
    if not q:
        return None
    if exact:
        wanted = [q.replace(" ", "")]
        if include_cancelled:
            for code, replaced_by in conn.execute("SELECT code, replaced_by FROM udc_cancelled"):
                try:
                    if q.replace(" ", "") in [t.replace(" ", "") for t in json.loads(replaced_by)]:
                        wanted.append(code.replace(" ", ""))
                except ValueError:
                    pass
        patterns = [_wild_full(w) for w in wanted]

        def keep_exact(item):
            text = item["udc_text"]
            spans, pos = [], 0
            for n in [u["notation"] for u in item["udc"]]:
                start = text.find(n, pos)
                if any(p.match(n.replace(" ", "")) for p in patterns):
                    spans.append([max(start, 0), max(start, 0) + len(n)])
                pos = max(start, 0) + len(n)
            return spans or None

        return keep_exact

    q = q.rstrip("*")
    keys = [k for k, _ in components(q)]
    if not keys:
        # only signs (a tree node such as ':' or '+'): items whose number uses that sign
        sign = q

        def keep_sign(item):
            i = item["udc_text"].find(sign)
            return [[i, i + len(sign)]] if i >= 0 else None

        return keep_sign
    alts = _cancelled_alternatives(conn, keys) if include_cancelled else {k: [] for k in keys}

    def keep(item):
        have = [k for u in item["udc"] for k, _ in components(u["notation"])]
        wanted = []
        for q_key in keys:
            options = [q_key, *alts[q_key]]
            if not any(h.startswith(o) for h in have for o in options):
                return None
            wanted.extend(options)
        return _component_spans(item["udc_text"], wanted)

    return keep
