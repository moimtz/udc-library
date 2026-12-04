"""UDC analyzer: what each piece of a UDC number means, and whether it is a real UDC class.

The reference implementation; the app's port (client/app/lib/core/udc_notation.dart) follows it, and both pass
the shared cases in shared/contracts/udc_analysis_cases.json.

Two levels:

lex(text) -> [Piece]
    The pieces of a number, without the tree: main numbers, auxiliaries, relation signs. Each piece knows its
    kind and where it is in the text. A range end after "/" is completed with the stem of the piece before it:
    in 517.2/.3 the piece ".3" stands for 517.3 (`value`), in 62-1/-9 the piece "-9" stands for -9 of 62.

analyze(text, known, cancelled=None) -> [Part]
    One part per meaning, in order, looked up in the tree. `known` is any container of the tree's codes (a set,
    a dict, a database-backed object with __contains__); `cancelled` maps cancelled notations to
    {"year": ..., "replaced_by": [...]} (optional). Rules, in this order:
      1. pre-composed classes first: the longest run of pieces (up to the next relation sign) that is a tree code
         is one part: 821.134.2(720), 94(460), 62-1;
      2. ranges: the end of a range is looked up as its completed value (517.2/.3 -> 517.3);
      3. a main number that is not in the tree is split into main + special when that gives a real class
         (621.08 -> 621 + .08, as the AI does);
      4. otherwise the nearest broader class.
    Each part has a status: exact, broader (legitimately more detailed than the tree: a special auxiliary of a
    broader class, a year inside a century), not_in_tables, cancelled, malformed. `message` is a key and `args`
    its arguments (no text), so each program writes it in its own language.

nodes_for(text, known) -> [code]
    The tree classes where an item with this number appears (item_udc_nodes): every part's class, and for a
    pre-composed class also the classes of its pieces, so the item is found from either side.

Points: a point goes after every three digits (517.2, 821.134.2); a shorter group may only be followed by a
special auxiliary that starts with 0 (53.08, 025.4.01, 06.01). The whole UDC Summary keeps this rule; a number
that breaks it (5.1888888, 51.7, 5171) is malformed.
"""
from __future__ import annotations

import re
from dataclasses import dataclass, field

# Version of nodes_for: the server rebuilds item_udc_nodes once when it changes.
NODES_VERSION = "2"

SIGNS = ("::", ":", "+", "/", "[", "]")

# Exact, the class itself. Broader: the meaning of a broader class, as UDC intends. The rest: a warning or an error.
EXACT, BROADER, NOT_IN_TABLES, CANCELLED, MALFORMED = "exact", "broader", "not_in_tables", "cancelled", "malformed"
# Valid, but most likely a slip: a form auxiliary alone after "+" (61+(075), for 61(075)).
UNUSUAL = "unusual"


@dataclass
class Piece:
    kind: str          # main special view common language place form ethnic time letters nonudc sign unknown
    text: str          # as typed
    start: int
    end: int
    value: str = ""    # what it stands for: the text, or the completed end of a range
    range_from: str | None = None   # after "/": the value of the piece before it (the start of the range)
    error: str | None = None        # malformed: a message key

    def __post_init__(self):
        self.value = self.value or self.text


@dataclass
class Part:
    kind: str
    text: str          # as typed (several pieces for a pre-composed class)
    start: int
    end: int
    value: str         # what it stands for (the completed range end, else the text)
    code: str          # the tree class that gives the meaning ('' = none)
    status: str
    message: str | None = None
    args: dict = field(default_factory=dict)
    range_from: str | None = None
    composed: bool = False   # a pre-composed class made of several pieces

    def to_json(self) -> dict:
        out = {"kind": self.kind, "text": self.text, "start": self.start, "end": self.end, "code": self.code,
               "status": self.status}
        if self.value != self.text:
            out["value"] = self.value
        if self.message:
            out["message"] = self.message
        if self.args:
            out["args"] = self.args
        if self.range_from is not None:
            out["range_from"] = self.range_from
        if self.composed:
            out["composed"] = True
        return out


# ------------------------------------------------------------------------------------------------ lexer
_RUN = re.compile(r"[0-9][0-9.]*")
_LETTERS = re.compile(r"[A-Z][A-Za-z0-9]*(?:\.[A-Za-z][A-Za-z0-9]*)*")
_NONUDC = re.compile(r"\*[A-Za-z0-9.\-]+")


def _digit(ch: str) -> bool:
    """An ASCII digit (str.isdigit() also accepts other scripts' digits and superscripts, which UDC does not use)."""
    return len(ch) == 1 and "0" <= ch <= "9"


def _digits(text: str) -> bool:
    return bool(text) and all(_digit(c) for c in text)


def points_ok(run: str) -> bool:
    """Digits grouped by points as UDC writes them: groups of 1-3 digits; a group shorter than 3 is the last one,
    or is followed by a group that starts with 0 (a special auxiliary .0...)."""
    groups = run.split(".")
    if any(not g or len(g) > 3 or not _digits(g) for g in groups):
        return False
    return all(len(groups[j]) == 3 or groups[j + 1].startswith("0") for j in range(len(groups) - 1))


def _special_start(run: str) -> int:
    """Where a special auxiliary .0... starts inside a run of digits ('53.08' -> 2, '025.4.01' -> 5), or -1: after a
    group shorter than three digits a point can only start one."""
    pos = 0
    groups = run.split(".")
    for j in range(len(groups) - 1):
        pos += len(groups[j])
        if 0 < len(groups[j]) < 3 and groups[j + 1].startswith("0"):
            return pos
        pos += 1
    return -1


def _paren_kind(text: str) -> str:
    inner = text[1:2]
    return "form" if inner == "0" else "ethnic" if inner == "=" else "place"


def _kind_of(value: str) -> str:
    """Kind of a completed range end ('517.3' main, '.05' special, '-9' special, '-05' common)."""
    if _digit(value[:1]):
        return "main"
    if value.startswith(".00"):
        return "view"
    if value.startswith("-0"):
        return "common"
    return "special"


def time_ok(run: str) -> bool:
    """A run of digits inside a time "...": a date (it starts with 0, 1 or 2) is a year of up to four digits, then
    month, day, hour... of two digits each ("1939", "1939.09.01"); a period (3 to 9: seasons, "327.5") follows the
    rule of points."""
    if run[:1] not in ("0", "1", "2"):
        return points_ok(run)
    groups = run.split(".")
    if not (1 <= len(groups[0]) <= 4) or len(groups) > 6 or any(len(g) != 2 for g in groups[1:]):
        return False
    if not all(_digits(g) for g in groups):
        return False
    month = int(groups[1]) if len(groups) > 1 else 1
    day = int(groups[2]) if len(groups) > 2 else 1
    return 1 <= month <= 12 and 1 <= day <= 31


def _run_error(piece: Piece) -> str | None:
    """'malformed' when a run of digits in the piece breaks the rule of points; 'bad_time' for a time that is not a
    real date or period ("19999999")."""
    if piece.kind == "time":
        body = piece.text[1:-1]
        return "bad_time" if any(not time_ok(m.group().rstrip(".")) for m in _RUN.finditer(body)) else None
    if piece.kind in ("letters", "nonudc", "sign", "unknown"):
        return None
    body = piece.text
    if piece.kind in ("special", "view", "common", "language"):
        body = body[1:]   # . - ' ` =
    for m in _RUN.finditer(body):
        if not points_ok(m.group()):
            return MALFORMED
    return None


def lex(text: str) -> list[Piece]:
    """The pieces of a UDC number, without the tree. Characters that are not UDC notation become 'unknown'."""
    s = text or ""
    out: list[Piece] = []
    i = 0
    while i < len(s):
        c = s[i]
        if c.isspace():
            i += 1
            continue
        sign = next((g for g in SIGNS if s.startswith(g, i)), None)
        if sign:
            out.append(Piece("sign", sign, i, i + len(sign)))
            i += len(sign)
            continue
        after_slash = len(out) >= 2 and out[-1].text == "/" and out[-1].end == i and out[-2].kind != "sign"
        p: Piece | None = None
        if _digit(c):
            run = _RUN.match(s, i).group()
            k = _special_start(run)
            j = i + (k if k > 0 else len(run))
            p = Piece("main", s[i:j], i, j)
        elif c == "." and _digit(s[i + 1:i + 2]):
            m = _RUN.match(s, i + 1)
            j = m.end()
            kind = "view" if s.startswith(".00", i) else "special" if s[i + 1] == "0" else "main"
            p = Piece(kind, s[i:j], i, j)
            if kind == "main" and not after_slash:
                p.error = "range_no_start"   # '.3' alone: the end of a range with no start
        elif c == "-" and _digit(s[i + 1:i + 2]):
            j = _RUN.match(s, i + 1).end()
            p = Piece("common" if s[i + 1] == "0" else "special", s[i:j], i, j)
        elif c in "'`" and _digit(s[i + 1:i + 2]):
            j = _RUN.match(s, i + 1).end()
            p = Piece("special", s[i:j], i, j, value="`" + s[i + 1:j])   # the tree writes `; people type ' too
        elif c == "=" and _digit(s[i + 1:i + 2]):
            j = _RUN.match(s, i + 1).end()
            p = Piece("language", s[i:j], i, j)
        elif c == "(":
            m = re.compile(r"\([^()]*\)").match(s, i)
            if m and len(m.group()) > 2:
                p = Piece(_paren_kind(m.group()), m.group(), i, m.end())
        elif c == '"':
            j = s.find('"', i + 1)
            if j > i + 1:
                p = Piece("time", s[i:j + 1], i, j + 1)
        elif c == "*":
            m = _NONUDC.match(s, i)
            if m:
                p = Piece("nonudc", m.group(), i, m.end())
        elif "A" <= c <= "Z":
            m = _LETTERS.match(s, i)
            p = Piece("letters", m.group(), i, m.end())
        if p is None:
            out.append(Piece("unknown", c, i, i + 1, error="not_udc"))
            i += 1
            continue
        if after_slash:
            _complete_range(p, out[-2])
        p.error = p.error or _run_error(p)
        out.append(p)
        i = p.end
    return out


def _complete_range(p: Piece, prev: Piece) -> None:
    """After '/': the range starts at `prev`. An end that starts with '.' or '-' takes the stem of the start:
    517.2/.3 -> 517.3, 622.341.1/.2 -> 622.341.2, 62-1/-9 -> -9 (of 62), 06.01/.05 -> .05."""
    p.range_from = prev.value
    lead = p.text[0]
    if lead not in ".-":
        return
    stem = prev.value.rfind(lead)
    if stem < 0 or not _digits(prev.value[stem + 1:].replace(".", "")):
        if p.kind == "main":   # '.3' needs a start to mean anything
            p.error = "range_no_start"
        return
    p.value = prev.value[:stem] + p.value
    p.kind = _kind_of(p.value)
    p.error = None


# ------------------------------------------------------------------------------------------------ analyzer
def _prefixes(code: str) -> list[str]:
    """'821.134' -> 821.134, 821.13, 821.1, 821, 82, 8"""
    out = []
    while code:
        out.append(code)
        code = code[:-1].rstrip(".")
    return out


def _shorter(text: str) -> list[str]:
    """Candidates from the most to the least specific, keeping the wrapper: '(460.1)' -> (460.1), (460),
    (46), (4); '"1850"' -> "1850", "185", "18", "1"; '004.8' -> 004.8, 004, 00, 0; '-057.2' -> ... -0."""
    if text[:1] in "(\"" and len(text) > 2:
        pre, body, post = text[0], text[1:-1], text[-1]
    else:
        pre, body, post = "", text, ""
    lead = re.match(r"^[^0-9]*", body).group()
    out = []
    while len(body) > len(lead):
        out.append(pre + body + post)
        body = body[:-1].rstrip(".")
    return out


def _sign_code(text: str, known) -> str:
    code = "[]" if text in "[]" else text
    return code if code in known else ""


def _nearest(p: Piece, last_main: str, known) -> tuple[str, str]:
    """(code, how): the most specific tree class for one piece. how = 'exact' (the class itself; a special next to
    its own main class: 62 + -9 -> 62-9), 'attached' (the whole special found at a broader main class: 621.3-1 ->
    62-1, which UDC intends: specials apply to every subdivision) or 'near' (a broader class)."""
    if p.kind in ("special", "view") and last_main:
        for m in _prefixes(last_main):   # the whole auxiliary, at its class or at a broader one
            if m + p.value in known:
                return m + p.value, ("exact" if m == last_main else "attached")
        synth = _synthesis(p.value, last_main, known)
        if synth:
            return synth, "synthesis"
        for s in _shorter(p.value)[1:]:   # a broader auxiliary
            for m in _prefixes(last_main):
                if m + s in known:
                    return m + s, "near"
    if p.kind == "letters":
        return ("A/Z" if "A/Z" in known else ""), "exact"
    if p.kind == "nonudc":
        return ("*" if "*" in known else ""), "exact"
    if p.value in known:
        return p.value, "exact"
    return next((c for c in _shorter(p.value) if c in known), ""), "near"


def _synthesis(value: str, last_main: str, known) -> str:
    """The apostrophe that combines two classes of the same base (UDC: the digits after ' are those of another class
    without their common beginning, the class of three digits): 546.33'131 = 546.33 Sodium with 546.131 Chlorides
    (sodium chloride). Only for an apostrophe the tree has no table for (81'342 is a special auxiliary of 81).
    '' when it gives no class."""
    if not value.startswith("`"):
        return ""
    tail = value[1:].replace(".", "")
    stem = last_main.replace(".", "")[:3]
    if len(stem) < 3 or not _digits(tail):
        return ""
    digits = stem + tail
    code = ".".join(digits[k:k + 3] for k in range(0, len(digits), 3))
    return code if code in known and code != last_main else ""


def _split_special(value: str, known) -> tuple[str, str] | None:
    """Rule 3: a main number not in the tree, read as main + special .0... when both are real ('621.08' -> 621 +
    .08 when some 62.08 / 6.08 exists)."""
    for m in re.finditer(r"\.0", value):
        base, spec = value[:m.start()], value[m.start():]
        if base in known and any(b + spec in known for b in _prefixes(base)):
            return base, spec
    return None


def analyze(text: str, known, cancelled=None, compose: bool = True) -> list[Part]:
    """The parts of a UDC number with their meaning class and status (see the module's docstring)."""
    cancelled = cancelled or {}
    pieces = lex(text)
    parts: list[Part] = []
    last_main = ""
    i = 0
    while i < len(pieces):
        p = pieces[i]
        if p.kind == "sign":
            parts.append(Part("sign", p.text, p.start, p.end, p.text, _sign_code(p.text, known), EXACT))
            i += 1
            continue
        if p.kind == "unknown":
            parts.append(Part("unknown", p.text, p.start, p.end, p.text, "", MALFORMED, "not_udc", {"char": p.text}))
            i += 1
            continue

        # 1. pre-composed: the longest run of touching pieces (no sign in between) that is a tree code
        if compose and not p.error:
            last = i
            while (last + 1 < len(pieces) and pieces[last + 1].kind not in ("sign", "unknown")
                   and pieces[last + 1].start == pieces[last].end and not pieces[last + 1].error):
                last += 1
            hit = None
            for j in range(last, i, -1):
                cand = "".join(q.value for q in pieces[i:j + 1])
                if cand in known or cand in cancelled:
                    hit = (j, cand)
                    break
            if hit:
                j, cand = hit
                for q in pieces[i:j + 1]:
                    if q.kind == "main":
                        last_main = q.value
                part = Part(p.kind, text[p.start:pieces[j].end], p.start, pieces[j].end, cand, cand, EXACT,
                            range_from=p.range_from, composed=True)
                if cand not in known:
                    _mark_cancelled(part, cancelled[cand], known)
                parts.append(part)
                i = j + 1
                continue

        # 3. main + special
        if p.kind == "main" and not p.error and p.value not in known and p.value not in cancelled:
            split = _split_special(p.value, known) if p.value == p.text else None
            if split:
                base, spec = split
                k = p.start + len(base)
                parts.append(Part("main", base, p.start, k, base, base, EXACT))
                last_main = base
                q = Piece(_kind_of(spec), spec, k, p.end)
                code, _ = _nearest(q, last_main, known)
                parts.append(Part(q.kind, spec, k, p.end, spec, code, BROADER, "broader", {"nearest": code}))
                i += 1
                continue

        # 2 and 4. one piece: itself, or the nearest broader class
        if p.kind == "main":
            last_main = p.value
        parts.append(_one(p, last_main, known, cancelled))
        i += 1
    # valid but most likely a slip: a form alone after "+" when the term before it has a class (61+(075))
    for k in range(2, len(parts)):
        p = parts[k]
        if p.kind == "form" and parts[k - 1].text == "+" and p.status in (EXACT, BROADER):
            start = next((q.end for q in reversed(parts[:k - 1]) if q.kind == "sign" and q.text in SIGNS), 0)
            before = text[start:parts[k - 1].start]
            if any(q.kind == "main" and q.start >= start for q in parts[:k - 1]):
                p.status, p.message, p.args = UNUSUAL, "form_after_plus", {"suggest": before + p.text}
    # the start of a range is the whole part before "/" (62-1/-9: 62-1, not -1)
    for k in range(2, len(parts)):
        if parts[k].range_from is not None and parts[k - 1].text == "/" and parts[k - 2].kind != "sign":
            parts[k].range_from = parts[k - 2].code if parts[k - 2].composed else parts[k - 2].value
    return parts


def _mark_cancelled(part: Part, info: dict, known) -> None:
    near = next((c for c in _shorter(part.value) if c in known), "")
    part.status, part.message, part.code = CANCELLED, "cancelled", near
    part.args = {"year": info.get("year"), "replaced_by": list(info.get("replaced_by") or []), "nearest": near}


def _one(p: Piece, last_main: str, known, cancelled) -> Part:
    part = Part(p.kind, p.text, p.start, p.end, p.value, "", EXACT, range_from=p.range_from)
    code, how = _nearest(p, last_main, known)
    part.code = code
    if p.error:
        part.status, part.message, part.args = MALFORMED, p.error, {"nearest": code}
    elif (how == "exact" and code) or p.kind in ("letters", "nonudc"):
        pass   # (a name in capitals or a non-UDC notation is free by design)
    elif how == "synthesis":
        part.args = {"with": code}   # exact: the meaning of the class it is combined with
    elif p.value in cancelled:
        _mark_cancelled(part, cancelled[p.value], known)
        if p.kind in ("special", "view") and code:
            part.args["nearest"] = part.code = code
    elif how == "attached" or (p.kind == "time" and code):
        part.status, part.message, part.args = BROADER, "broader", {"nearest": code}
    else:
        part.status, part.message, part.args = NOT_IN_TABLES, "not_in_tables", {"nearest": code}
    return part


def nodes_for(notation: str, known) -> list[str]:
    """Tree classes for one notation (item_udc_nodes): each part's class (the nearest one when the number is more
    detailed than the tree) and, for a pre-composed class, also the classes of its pieces."""
    found: list[str] = []

    def add(code: str):
        if code and code not in found:
            found.append(code)

    skip = ("sign", "letters", "nonudc")   # signs, names (GOE) and non-UDC notations (*Fe2O3) are not classes
    for part in analyze(notation, known):
        if part.kind in skip:
            continue
        if part.composed:   # its pieces first (from general to specific: 62, 62-1)
            for sub in analyze(part.value, known, compose=False):
                if sub.kind not in skip:
                    add(sub.code)
        add(part.code)
    return found
