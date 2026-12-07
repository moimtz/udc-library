"""Syntax check of a UDC number (the same rules as the app: app/lib/core/udc_syntax.dart).

One pass from left to right, no backtracking: time proportional to the length of the number.

    number  := term (sign term)*                 sign: +  /  :  ::
    term    := '[' number ']' piece* | piece+
    piece   := main          004.8   (digits, a point only between digits)
             | language      =134.2
             | parenthesis   (460)  (075)  (=112.2)  (4/9)  (0.034.2PDF)   -> a number inside
             | time          "19"  "1939/1945"
             | general       -05  -057.2                  (-0...)
             | special       -1  .03  `17  '23            only after another piece (or right after '/')
             | letters       GOE  PDF                     only after another piece (A/Z)
             | non-UDC       *Fe2O3                       only after another piece

A range (start/end) must go from one class to a later one of the same list: its end may not be the same class,
a subdivision of its start (572.02/.024) or come before it (572.05/.02). The end written short takes the stem of
the start (572.02/.05 is 572.02 to 572.05). Ranges of different levels are fine (593.5/599). Only main numbers,
-... and =... are compared.

check(text) returns None when the number is fine, or {start, end, message} for the first error (offsets in the
text as given; message in English, translated by the app).
"""

SIGNS = "+/:"


# the same characters as the app (udc_syntax.dart): ASCII digits; letters of the Latin alphabets
def _digit(c: str) -> bool:
    return len(c) == 1 and "0" <= c <= "9"


def _letter(c: str) -> bool:
    return len(c) == 1 and ("A" <= c <= "Z" or "a" <= c <= "z" or 0xC0 <= ord(c) <= 0x24F)


def _alnum(c: str) -> bool:
    return _digit(c) or _letter(c)


class _Fail(Exception):
    def __init__(self, start: int, end: int, message: str):
        super().__init__(message)
        self.start, self.end, self.message = start, end, message


class _Parser:
    def __init__(self, s: str):
        self.s = s
        self.i = 0
        self.by_start: dict[int, int] = {}   # the pieces read: start -> end
        self.by_end: dict[int, int] = {}     # end -> start

    # ------------------------------------------------------------------ helpers
    def at_end(self) -> bool:
        return self.i >= len(self.s)

    def ch(self, k: int = 0) -> str:
        j = self.i + k
        return self.s[j] if j < len(self.s) else ""

    def fail(self, start: int, end: int, message: str):
        raise _Fail(start, max(end, start + 1), message)

    def digits_and_points(self, start: int):
        """Digits, with points only between digits: 004.8 / 0.034.2. Stops before anything else."""
        if not _digit(self.ch()):
            self.fail(self.i, self.i + 1, "A digit is missing here")
        while not self.at_end():
            c = self.ch()
            if _digit(c):
                self.i += 1
            elif c == ".":
                if self.s.startswith("...", self.i):
                    self.fail(self.i, self.i + 3, 'Replace "..." with a number')
                if not _digit(self.ch(1)):
                    self.fail(self.i, self.i + 1, "A point must be followed by digits")
                self.i += 1
            else:
                break

    # ------------------------------------------------------------------ grammar
    def number(self, closing: str = ""):
        self.term(after_slash=False)
        while not self.at_end():
            c = self.ch()
            if closing and c == closing:
                return
            if c in SIGNS:
                start = self.i
                sign = "::" if self.s.startswith("::", self.i) else c
                self.i += len(sign)
                if self.at_end() or (closing and self.ch() == closing):
                    self.fail(start, self.i, f'The sign "{sign}" must be followed by a number')
                if self.ch() in SIGNS:
                    self.fail(self.i, self.i + 1, "Two signs in a row")
                after = self.i
                self.term(after_slash=sign == "/")
                if sign == "/" and start in self.by_end and after in self.by_start:
                    self.check_range(self.by_end[start], start, after, self.by_start[after])
            elif c == "[":
                self.fail(self.i, self.i + 1, 'A sign (+ / : ::) is missing before "["')
            elif c in ")]":
                opening = "(" if c == ")" else "["
                self.fail(self.i, self.i + 1, f'"{c}" has no "{opening}" before it')
            else:
                self.fail(self.i, self.i + 1, f'"{c}" cannot go here')

    def term(self, after_slash: bool):
        if self.at_end():
            self.fail(self.i, self.i + 1, "A number is missing")
        c = self.ch()
        if c in SIGNS:
            self.fail(self.i, self.i + 1, f'A number is missing before "{c}"')
        if c in ")]":
            opening = "(" if c == ")" else "["
            self.fail(self.i, self.i + 1, f'"{c}" has no "{opening}" before it')
        if c == "[":
            start = self.i
            self.i += 1
            if self.ch() == "]":
                self.fail(start, self.i + 1, "Empty brackets")
            self.number(closing="]")
            if self.at_end():
                self.fail(start, start + 1, 'The "[" is never closed')
            self.i += 1
            self.pieces(attached=True, after_slash=False)
            return
        if self.pieces(attached=False, after_slash=after_slash) == 0:
            self.fail(self.i, self.i + 1, "A number is missing")

    def check_range(self, a0: int, a1: int, b0: int, b1: int):
        """The two ends of a range: start s[a0:a1], end s[b0:b1] (see the top of this file)."""
        x, typed = self.s[a0:a1], self.s[b0:b1]
        y = typed

        def family(t: str) -> str:
            return "main" if _digit(t[0]) else t[0]

        stem = ""
        if y[0] in ".-" and (y[0] == "." or family(x) != "-"):
            k = x.rfind(y[0])
            if k < 0:
                return
            stem = x[:k]
            y = stem + y   # the end written short: 572.02/.05 -> 572.05
        if family(x) not in ("main", "-", "=") or family(x) != family(y):
            return
        da = "".join(c for c in x if _digit(c))
        db = "".join(c for c in y if _digit(c))

        def at(k: int) -> int:
            """Where digit k of the end (the whole end, stem included) is in the text; the end's start if it is in
            the stem or beyond the end."""
            k -= sum(1 for c in stem if _digit(c))
            seen = 0
            for j, c in enumerate(typed):
                if _digit(c):
                    if seen == k:
                        return b0 + j
                    seen += 1
            return b0

        if da == db:
            self.fail(b0, b1, "Both ends of the range are the same class")
        if db.startswith(da):   # the first digit that makes it a subdivision
            self.fail(at(len(da)), b1, "The end of the range is a subdivision of its start: a range goes from one "
                                       "class to a later one of the same list (572.02/.05)")
        if da.startswith(db) or db < da:   # the first digit that puts it before the start
            k = next((j for j in range(len(db)) if da[j] != db[j]), len(db))
            self.fail(at(k), b1, "The end of the range comes before its start: a range goes from one class to a "
                                 "later one of the same list (572.02/.05)")

    def pieces(self, attached: bool, after_slash: bool) -> int:
        n = 0
        while not self.at_end() and self.ch() not in SIGNS + "[])":
            self.piece(attached or n > 0, after_slash and n == 0)
            n += 1
        return n

    def piece(self, attached: bool, after_slash: bool):
        start = self.i
        self.read_piece(attached, after_slash)
        self.by_start[start] = self.i
        self.by_end[self.i] = start

    def read_piece(self, attached: bool, after_slash: bool):
        s, start, c = self.s, self.i, self.ch()
        may_attach = attached or after_slash

        def needs_number(what: str):
            if not may_attach:
                self.fail(start, self.i, f"{what} goes after a number")

        if _digit(c):
            self.digits_and_points(start)
        elif c == ".":
            if s.startswith("...", self.i):
                self.fail(self.i, self.i + 3, 'Replace "..." with a number')
            if not _digit(self.ch(1)):
                self.fail(self.i, self.i + 1, "A point must be followed by digits")
            self.i += 1
            self.digits_and_points(start)
            needs_number("A special auxiliary (.0...)")
        elif c == "-":
            if not _digit(self.ch(1)):
                self.fail(self.i, self.i + 1, 'A "-" must be followed by digits')
            general = self.ch(1) == "0"
            self.i += 1
            self.digits_and_points(start)
            if not general:
                needs_number("A special auxiliary (-1 to -9)")
        elif c in "`'":
            if not _digit(self.ch(1)):
                self.fail(self.i, self.i + 1, f'"{c}" must be followed by digits')
            self.i += 1
            self.digits_and_points(start)
            needs_number(f"A special auxiliary ({c}...)")
        elif c == "=":
            if s.startswith("...", self.i + 1):
                self.fail(self.i + 1, self.i + 4, 'Replace "..." with a number')
            if not _digit(self.ch(1)):
                self.fail(self.i, self.i + 1, '"=" must be followed by the number of a language')
            self.i += 1
            self.digits_and_points(start)
        elif c == "(":
            self.i += 1
            if self.ch() == ")":
                self.fail(start, self.i + 1, "Empty parentheses")
            if s.startswith("...", self.i) or s.startswith("=...", self.i):
                k = self.i + (1 if self.ch() == "=" else 0)
                self.fail(k, k + 3, 'Replace "..." with a number')
            if not (_digit(self.ch()) or self.ch() == "="):
                self.fail(self.i, self.i + 1, 'A place, form or group in parentheses starts with a digit or "="')
            self.number(closing=")")
            if self.at_end():
                self.fail(start, start + 1, 'The "(" is never closed')
            self.i += 1
        elif c == '"':
            end = s.find('"', self.i + 1)
            if end < 0:
                self.fail(start, start + 1, "The quotation mark is never closed")
            body = s[self.i + 1:end]
            # digits with . / + : - ; "..." for an open range ("19/...", ".../1066"); * or letters after the
            # digits for a non-UDC notation or a name ("520*1", "383NY")
            if not any(_digit(ch) for ch in body) or any(not (_alnum(ch) or ch in "./+:-*") for ch in body):
                self.fail(start, end + 1, 'A time in quotation marks contains digits, as "19" or "1939/1945"')
            self.i = end + 1
        elif c == "*":
            self.i += 1
            k = self.i
            while not self.at_end() and (_alnum(self.ch()) or self.ch() in ".-"):
                self.i += 1
            if self.i == k:
                self.fail(start, start + 1, '"*" must be followed by a notation (e.g. *Fe2O3)')
            needs_number('A notation with "*"')
        elif "A" <= c <= "Z":
            # letters and digits; a point only between letters (B.anth)
            while not self.at_end() and (_alnum(self.ch()) or (self.ch() == "." and _letter(self.ch(1)))):
                self.i += 1
            needs_number("A name in capital letters (A/Z)")
        elif c.isspace():
            self.fail(self.i, self.i + 1, "Spaces are not used inside a UDC number")
        else:
            self.fail(self.i, self.i + 1, f'"{c}" is not used in UDC numbers')


def check(text: str) -> dict | None:
    """None if the UDC number is well formed; else {start, end, message} of the first error."""
    s = text or ""
    lead = len(s) - len(s.lstrip())
    s = s.strip()
    if not s:
        return None
    p = _Parser(s)
    try:
        p.number()
    except _Fail as f:
        return {"start": f.start + lead, "end": f.end + lead, "message": f.message}
    return None
