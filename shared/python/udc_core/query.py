"""The query language of the search boxes, shared by every search (the library server, the app's tree search).

    words          every word must appear, in any order: `redes neuronales`
    "a phrase"     the words together, in this order
    a | b          either of them (also `a OR b`)
    a AND b        both (the same as `a b`; also `a & b`)
    978-84-...     ISBN, ISSN and other long numbers match with or without hyphens or spaces
    -word          leave out what has that word
    *  ?           wildcards: `electr*` = electr + any letters, `organi?ation` = one character
    exact          the whole text is one phrase that must appear as whole words (wildcards still work)

parse(query, exact) only reads the query: groups of OR terms (every group must match) and excluded terms, each term
with its kind (word, phrase, number, notation) and whether it has wildcards. Each caller decides where to match
(the server: the fields of an item; the app: the codes and labels of the tree), with term_regex() or its own port.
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


_TERM_RE = re.compile(r'"([^"]*)"|(\S+)')
_NUMBER_RE = re.compile(r"^[0-9Xx][0-9Xx\s-]*$")
_NOTATION_START = re.compile(r'^[0-9(="]')


def _kind(text: str, phrase: bool) -> str:
    if _NUMBER_RE.match(text) and sum(c.isdigit() for c in text) >= 8:
        return "number"      # ISBN, ISSN: hyphens and spaces do not count
    if phrase:
        return "phrase"
    if _NOTATION_START.match(text) and _udc_syntax(text) is None:
        return "notation"    # 61, 4.5, 821.134.2(720), 517.2/.3: the UDC analyzer reads it
    return "word"


def _term(text: str, phrase: bool = False, whole: bool = False) -> dict:
    t = {"text": text, "kind": _kind(text, phrase), "wild": "*" in text or "?" in text}
    if whole:
        t["whole"] = True    # exact search: whole words only
    return t


def parse(query: str, exact: bool = False) -> dict:
    """{'groups': [[term, ...], ...], 'excluded': [term, ...]}; a term is {'text' (folded), 'kind', 'wild'
    [, 'whole']}. Something matches when every group has one term that matches and no excluded term does."""
    q = fold((query or "").strip())
    if not q:
        return {"groups": [], "excluded": []}
    if exact:
        return {"groups": [[_term(q.strip('"'), phrase=True, whole=True)]], "excluded": []}
    groups: list[list[dict]] = []
    excluded: list[dict] = []
    pending_or = False
    for m in _TERM_RE.finditer(q):
        phrase, word = m.group(1), m.group(2)
        if word in ("|", "or"):
            pending_or = bool(groups)
            continue
        if word in ("and", "&", "&&"):   # every word is required anyway: AND only reads better
            pending_or = False
            continue
        negative = word is not None and word.startswith("-") and len(word) > 1
        text = phrase if phrase is not None else (word[1:] if negative else word)
        if not text.strip("*?"):
            continue
        t = _term(text, phrase=phrase is not None)
        if negative:
            excluded.append(t)
        elif pending_or:
            groups[-1].append(t)
        else:
            groups.append([t])
        pending_or = False
    return {"groups": groups, "excluded": excluded}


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
