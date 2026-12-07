import 'i18n.dart';

/// Syntax check of a UDC number: the same rules as the server (shared/python/udc_core/syntax.py; cases in shared/contracts/udc_syntax_cases.json).
///
/// One pass from left to right, no backtracking: time proportional to the length of the number, so it can run
/// on every key press.
///
///     number  := term (sign term)*                 sign: +  /  :  ::
///     term    := '[' number ']' piece* | piece+
///     piece   := main          004.8   (digits, a point only between digits)
///              | language      =134.2
///              | parenthesis   (460)  (075)  (=112.2)  (4/9)  (0.034.2PDF)   -> a number inside
///              | time          "19"  "1939/1945"  "19/..."
///              | general       -05  -057.2
///              | special       -1  .03  `17  '23            only after another piece (or right after '/')
///              | letters       GOE  PDF  B.anth             only after another piece (A/Z)
///              | non-UDC       *Fe2O3                       only after another piece
///
/// A range (start/end) must go from one class to a later one of the same list: its end may not be the same class,
/// a subdivision of its start (572.02/.024) or come before it (572.05/.02). The end written short takes the stem of
/// the start (572.02/.05 is 572.02 to 572.05). Ranges of different levels are fine (593.5/599). Only main numbers,
/// -... and =... are compared.
///
/// [checkUdcSyntax] returns null when the number is fine, or the first error: where it is and what is wrong.

class UdcSyntaxError {
  final int start; // offsets in the text as given
  final int end;
  final String message; // already in the interface language
  const UdcSyntaxError(this.start, this.end, this.message);

  /// "The "(" is never closed (character 3)".
  String get text => tr('{m} (character {p})', {'m': message, 'p': start + 1});
}

class _Fail implements Exception {
  final int start;
  final int end;
  final String message;
  _Fail(this.start, this.end, this.message);
}

const _signs = '+/:';

bool _digit(String c) => c.length == 1 && c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;
bool _upper(String c) => c.length == 1 && c.codeUnitAt(0) >= 65 && c.codeUnitAt(0) <= 90;
bool _letter(String c) => c.length == 1 && RegExp(r'[A-Za-zÀ-ɏ]').hasMatch(c);
bool _alnum(String c) => _digit(c) || _letter(c);

class _Parser {
  final String s;
  int i = 0;
  final Map<int, int> byStart = {}; // the pieces read: start -> end
  final Map<int, int> byEnd = {}; // end -> start
  _Parser(this.s);

  bool get atEnd => i >= s.length;
  String ch([int k = 0]) => i + k < s.length ? s[i + k] : '';

  Never fail(int start, int end, String message) => throw _Fail(start, end > start ? end : start + 1, message);

  /// Digits, with points only between digits: 004.8 / 0.034.2.
  void digitsAndPoints() {
    if (!_digit(ch())) fail(i, i + 1, tr('A digit is missing here'));
    while (!atEnd) {
      final c = ch();
      if (_digit(c)) {
        i++;
      } else if (c == '.') {
        if (s.startsWith('...', i)) fail(i, i + 3, tr('Replace "..." with a number'));
        if (!_digit(ch(1))) fail(i, i + 1, tr('A point must be followed by digits'));
        i++;
      } else {
        break;
      }
    }
  }

  void number([String closing = '']) {
    term(afterSlash: false);
    while (!atEnd) {
      final c = ch();
      if (closing.isNotEmpty && c == closing) return;
      if (_signs.contains(c)) {
        final start = i;
        final sign = s.startsWith('::', i) ? '::' : c;
        i += sign.length;
        if (atEnd || (closing.isNotEmpty && ch() == closing)) {
          fail(start, i, tr('The sign "{s}" must be followed by a number', {'s': sign}));
        }
        if (_signs.contains(ch())) fail(i, i + 1, tr('Two signs in a row'));
        final after = i;
        term(afterSlash: sign == '/');
        final a0 = byEnd[start], b1 = byStart[after];
        if (sign == '/' && a0 != null && b1 != null) checkRange(a0, start, after, b1);
      } else if (c == '[') {
        fail(i, i + 1, tr('A sign (+ / : ::) is missing before "["'));
      } else if (c == ')' || c == ']') {
        fail(i, i + 1, tr('"{c}" has no "{o}" before it', {'c': c, 'o': c == ')' ? '(' : '['}));
      } else {
        fail(i, i + 1, tr('"{c}" cannot go here', {'c': c}));
      }
    }
  }

  void term({required bool afterSlash}) {
    if (atEnd) fail(i, i + 1, tr('A number is missing'));
    final c = ch();
    if (_signs.contains(c)) fail(i, i + 1, tr('A number is missing before "{c}"', {'c': c}));
    if (c == ')' || c == ']') {
      fail(i, i + 1, tr('"{c}" has no "{o}" before it', {'c': c, 'o': c == ')' ? '(' : '['}));
    }
    if (c == '[') {
      final start = i;
      i++;
      if (ch() == ']') fail(start, i + 1, tr('Empty brackets'));
      number(']');
      if (atEnd) fail(start, start + 1, tr('The "[" is never closed'));
      i++;
      pieces(attached: true, afterSlash: false);
      return;
    }
    if (pieces(attached: false, afterSlash: afterSlash) == 0) fail(i, i + 1, tr('A number is missing'));
  }

  /// The two ends of a range: start s[a0, a1), end s[b0, b1) (see the top of this file).
  void checkRange(int a0, int a1, int b0, int b1) {
    final x = s.substring(a0, a1), typed = s.substring(b0, b1);
    var y = typed;
    String family(String t) => _digit(t[0]) ? 'main' : t[0];
    var stem = '';
    if ((y[0] == '.' || y[0] == '-') && (y[0] == '.' || family(x) != '-')) {
      final k = x.lastIndexOf(y[0]);
      if (k < 0) return;
      stem = x.substring(0, k);
      y = stem + y; // the end written short: 572.02/.05 -> 572.05
    }
    if (!const {'main', '-', '='}.contains(family(x)) || family(x) != family(y)) return;
    String digits(String t) => t.split('').where(_digit).join();
    final da = digits(x), db = digits(y);
    // where digit k of the end (the whole end, stem included) is in the text; the end's start if it is in the
    // stem or beyond the end
    int at(int k) {
      k -= digits(stem).length;
      var seen = 0;
      for (var j = 0; j < typed.length; j++) {
        if (_digit(typed[j])) {
          if (seen == k) return b0 + j;
          seen++;
        }
      }
      return b0;
    }

    if (da == db) fail(b0, b1, tr('Both ends of the range are the same class'));
    if (db.startsWith(da)) {
      // the first digit that makes it a subdivision
      fail(at(da.length), b1,
          tr('The end of the range is a subdivision of its start: a range goes from one class to a later one of the same list (572.02/.05)'));
    }
    if (da.startsWith(db) || db.compareTo(da) < 0) {
      // the first digit that puts it before the start
      var k = 0;
      while (k < db.length && da[k] == db[k]) {
        k++;
      }
      fail(at(k), b1,
          tr('The end of the range comes before its start: a range goes from one class to a later one of the same list (572.02/.05)'));
    }
  }

  int pieces({required bool attached, required bool afterSlash}) {
    var n = 0;
    while (!atEnd && !'$_signs[])'.contains(ch())) {
      piece(attached: attached || n > 0, afterSlash: afterSlash && n == 0);
      n++;
    }
    return n;
  }

  void piece({required bool attached, required bool afterSlash}) {
    final start = i;
    readPiece(attached: attached, afterSlash: afterSlash);
    byStart[start] = i;
    byEnd[i] = start;
  }

  void readPiece({required bool attached, required bool afterSlash}) {
    final start = i;
    final c = ch();
    final mayAttach = attached || afterSlash;
    void needsNumber(String message) {
      if (!mayAttach) fail(start, i, message);
    }

    if (_digit(c)) {
      digitsAndPoints();
    } else if (c == '.') {
      if (s.startsWith('...', i)) fail(i, i + 3, tr('Replace "..." with a number'));
      if (!_digit(ch(1))) fail(i, i + 1, tr('A point must be followed by digits'));
      i++;
      digitsAndPoints();
      needsNumber(tr('A special auxiliary (.0...) goes after a number'));
    } else if (c == '-') {
      if (!_digit(ch(1))) fail(i, i + 1, tr('A "-" must be followed by digits'));
      final general = ch(1) == '0';
      i++;
      digitsAndPoints();
      if (!general) needsNumber(tr('A special auxiliary (-1 to -9) goes after a number'));
    } else if (c == '`' || c == "'") {
      if (!_digit(ch(1))) fail(i, i + 1, tr('"{c}" must be followed by digits', {'c': c}));
      i++;
      digitsAndPoints();
      needsNumber(tr('A special auxiliary ({c}...) goes after a number', {'c': c}));
    } else if (c == '=') {
      if (s.startsWith('...', i + 1)) fail(i + 1, i + 4, tr('Replace "..." with a number'));
      if (!_digit(ch(1))) fail(i, i + 1, tr('"=" must be followed by the number of a language'));
      i++;
      digitsAndPoints();
    } else if (c == '(') {
      i++;
      if (ch() == ')') fail(start, i + 1, tr('Empty parentheses'));
      if (s.startsWith('...', i) || s.startsWith('=...', i)) {
        final k = i + (ch() == '=' ? 1 : 0);
        fail(k, k + 3, tr('Replace "..." with a number'));
      }
      if (!(_digit(ch()) || ch() == '=')) {
        fail(i, i + 1, tr('A place, form or group in parentheses starts with a digit or "="'));
      }
      number(')');
      if (atEnd) fail(start, start + 1, tr('The "(" is never closed'));
      i++;
    } else if (c == '"') {
      final end = s.indexOf('"', i + 1);
      if (end < 0) fail(start, start + 1, tr('The quotation mark is never closed'));
      final body = s.substring(i + 1, end);
      // digits with . / + : - ; "..." for an open range ("19/..."); * or letters for a non-UDC notation or name
      final ok = body.split('').any(_digit) && body.split('').every((x) => _alnum(x) || './+:-*'.contains(x));
      if (!ok) fail(start, end + 1, tr('A time in quotation marks contains digits, as "19" or "1939/1945"'));
      i = end + 1;
    } else if (c == '*') {
      i++;
      final k = i;
      while (!atEnd && (_alnum(ch()) || ch() == '.' || ch() == '-')) {
        i++;
      }
      if (i == k) fail(start, start + 1, tr('"*" must be followed by a notation (e.g. *Fe2O3)'));
      needsNumber(tr('A notation with "*" goes after a number'));
    } else if (_upper(c)) {
      // letters and digits; a point only between letters (B.anth)
      while (!atEnd && (_alnum(ch()) || (ch() == '.' && _letter(ch(1))))) {
        i++;
      }
      needsNumber(tr('A name in capital letters (A/Z) goes after a number'));
    } else if (c.trim().isEmpty) {
      fail(i, i + 1, tr('Spaces are not used inside a UDC number'));
    } else {
      fail(i, i + 1, tr('"{c}" is not used in UDC numbers', {'c': c}));
    }
  }
}

/// null if the UDC number is well formed (or empty); else the first error.
UdcSyntaxError? checkUdcSyntax(String text) {
  final lead = text.length - text.trimLeft().length;
  final s = text.trim();
  if (s.isEmpty) return null;
  try {
    _Parser(s).number();
  } on _Fail catch (f) {
    return UdcSyntaxError(f.start + lead, f.end + lead, f.message);
  }
  return null;
}

/// Several numbers separated by ";" (the item form): the first error, with the number it is in.
UdcSyntaxError? checkUdcList(String text) {
  var pos = 0;
  for (final part in text.split(';')) {
    final e = checkUdcSyntax(part);
    if (e != null) return UdcSyntaxError(e.start + pos, e.end + pos, '${part.trim()}: ${e.message}');
    pos += part.length + 1;
  }
  return null;
}
