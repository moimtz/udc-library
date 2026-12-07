import 'udc_notation.dart';

/// How the Number builder changes the number when a class of the tree or a sign is clicked: at the place where the
/// person left the cursor in the box ([c]), not always at the end.
///
/// A number is made of terms (a main class with its auxiliaries) joined by signs: 622(075)=111 : 61(460).
/// - A main class replaces the main class of the term at the cursor and keeps its auxiliaries (61(460) + 62 ->
///   62(460)); a special auxiliary listed under its class (62-1, 53.08) is added right after the class.
/// - An auxiliary goes into the term at the cursor in the UDC citation order (special, general -0, place, ethnic
///   grouping, time, form, language): 622=111 + (075) -> 622(075)=111. One of the same table next to the
///   cursor, or a broader / narrower one of the same table, is replaced: (46) -> (460).
/// - Right after a sign (an empty place), the class goes there.
/// The cursor ends right after what was added.

class UdcEdit {
  final String text;
  final int cursor;
  final int? selectEnd; // a selection from [cursor] to here (the "..." of a pattern)
  const UdcEdit(this.text, this.cursor, {this.selectEnd});
}

/// The citation order of the kinds of piece in a term.
int _rank(String kind) => switch (kind) {
      'main' => 0,
      'special' || 'view' => 1,
      'common' => 2,
      'place' => 3,
      'ethnic' => 4,
      'time' => 5,
      'form' => 6,
      'language' => 7,
      _ => 8, // names in capitals, non-UDC notations
    };

class _Term {
  final int start, end;
  final List<UdcPiece> pieces;
  _Term(this.pieces)
      : start = pieces.first.start,
        end = pieces.last.end;
}

List<_Term> _terms(List<UdcPiece> pieces) {
  final out = <_Term>[];
  var cur = <UdcPiece>[];
  for (final p in pieces) {
    if (p.kind == 'sign') {
      if (cur.isNotEmpty) out.add(_Term(cur));
      cur = [];
    } else {
      cur.add(p);
    }
  }
  if (cur.isNotEmpty) out.add(_Term(cur));
  return out;
}

int _clamp(String t, int c) => c < 0 || c > t.length ? t.length : c;

/// The cursor is in an empty place: right after a sign (not "]") with no term touching it, or the box is empty.
bool udcEmptySlot(String t, int c) {
  c = _clamp(t, c);
  final pieces = lexUdc(t);
  if (pieces.isEmpty) return true;
  UdcPiece? prev, next;
  for (final p in pieces) {
    if (p.end <= c) prev = p;
    if (p.start >= c && next == null) next = p;
  }
  final inside = pieces.any((p) => p.start < c && c < p.end);
  if (inside) return false;
  final afterSign = prev == null ? false : (prev.kind == 'sign' && prev.text != ']');
  return afterSign && (next == null || next.kind == 'sign');
}

/// The term at the cursor: the one it is in or touches; else the one before it; else the first.
_Term? _termAt(String t, int c) {
  final terms = _terms(lexUdc(t));
  if (terms.isEmpty) return null;
  for (final x in terms) {
    if (x.start <= c && c <= x.end) return x;
  }
  _Term? before;
  for (final x in terms) {
    if (x.end <= c) before = x;
  }
  return before ?? terms.first;
}

String _bare(String s) => s.replaceAll(RegExp(r'[)"]$'), '');

/// A click on node [node] of the tree, wherever the tree is (Number builder, main screen): a pattern "=...-23", a
/// sign of the tree (":", "+") or a class.
UdcEdit udcClickNode(String t, int c, String node) {
  if (node.contains('...')) return udcInsertPattern(t, c, node);
  final clicked = lexUdc(node);
  if (clicked.isEmpty) return UdcEdit(t, _clamp(t, c));
  if (clicked.length == 1 && clicked.first.kind == 'sign') return udcInsertSign(t, c, node);
  return udcInsertClass(t, c, node);
}

/// The end of a range written as UDC shortens it: after "111.1/", the class 111.8 is written ".8"; after "52-1/",
/// 52-8 is "-8". The shortest end that the lexer reads back as [code] (core/udc_notation.dart, a range end takes the
/// stem of its start); [code] itself when there is none.
String _rangeEnd(String t, int c, String code) {
  final before = [for (final p in lexUdc(t)) if (p.end <= c) p];
  if (before.length < 2 || before.last.text != '/' || before[before.length - 2].kind == 'sign') return code;
  final from = before[before.length - 2];
  // the term the range starts in: "52-1" for the start "-1"
  var k = before.length - 2;
  while (k > 0 && before[k - 1].kind != 'sign') {
    k--;
  }
  final lead = t.substring(before[k].start, from.start);
  final head = t.substring(0, c);
  for (var i = code.length - 1; i > 0; i--) {
    if (code[i] != '.' && code[i] != '-') continue;
    final end = code.substring(i);
    final read = lexUdc(head + end).last;
    if (read.error == null && read.start == c && lead + read.value == code) return end;
  }
  return code;
}

UdcEdit udcInsertClass(String t, int c, String code) {
  c = _clamp(t, c);
  if (t.trim().isEmpty) return UdcEdit(code, code.length);
  if (udcEmptySlot(t, c)) {
    final ins = _rangeEnd(t, c, code);
    return UdcEdit(t.substring(0, c) + ins + t.substring(c), c + ins.length);
  }
  final term = _termAt(t, c)!;
  final clicked = lexUdc(code);
  if (clicked.isEmpty) return UdcEdit(t, c);
  final first = clicked.first;
  final tp = term.pieces;

  if (first.kind == 'main') {
    // the class part of the term: its main number and the special auxiliaries right after it
    final main = tp.first.kind == 'main' ? tp.first : null;
    var classEnd = term.start;
    var k = 0;
    if (main != null) {
      classEnd = main.end;
      k = 1;
      while (k < tp.length && (tp[k].kind == 'special' || tp[k].kind == 'view')) {
        classEnd = tp[k].end;
        k++;
      }
    }
    final clickedAux = clicked.where((p) => !const {'main', 'special', 'view'}.contains(p.kind)).toList();
    if (clicked.length > 1 && clickedAux.isEmpty && main != null && main.value.startsWith(first.text)) {
      // a special auxiliary listed under its class (62-1, 53.08): only the auxiliary is added
      final ins = code.substring(first.end);
      return UdcEdit(t.substring(0, classEnd) + ins + t.substring(classEnd), classEnd + ins.length);
    }
    // another class: it replaces the class part; the auxiliaries stay (but those the clicked class brings itself)
    final kinds = {for (final p in clickedAux) p.kind};
    final rest = [for (final p in tp.skip(k)) if (!kinds.contains(p.kind)) p.text].join();
    return UdcEdit(t.substring(0, term.start) + code + rest + t.substring(term.end), term.start + code.length);
  }

  // an auxiliary: replace one of the same table next to the cursor, or a broader / narrower one of that table
  UdcPiece? same;
  for (final p in tp) {
    if (p.kind == first.kind && p.start < c && c <= p.end) same = p;
  }
  if (same == null && clicked.length == 1) {
    for (final p in tp) {
      final a = _bare(p.text), b = _bare(code);
      if (p.kind == first.kind && (a.startsWith(b) || b.startsWith(a))) same = p;
    }
  }
  if (same != null && clicked.length == 1) {
    return UdcEdit(t.substring(0, same.start) + code + t.substring(same.end), same.start + code.length);
  }
  // else in its place of the citation order
  final r = _rank(first.kind);
  var pos = term.end;
  for (final p in tp) {
    if (_rank(p.kind) > r) {
      pos = p.start;
      break;
    }
  }
  return UdcEdit(t.substring(0, pos) + code + t.substring(pos), pos + code.length);
}

/// A class written with "..." stands for a whole table: "=...-23" (Living languages) is "-23" added to a language.
/// If the term at the cursor has a part of that table (a language "=134.2"), the rest is added right after it:
/// 811=134.2 -> 811=134.2-23. If not, the whole pattern goes in its place with "..." selected, so typing the
/// language replaces it.
UdcEdit udcInsertPattern(String t, int c, String node) {
  c = _clamp(t, c);
  final i = node.indexOf('...');
  final prefix = node.substring(0, i);
  final rest = node.substring(i + 3);
  final term = udcEmptySlot(t, c) ? null : _termAt(t, c);
  UdcPiece? host;
  if (prefix.isNotEmpty && term != null) {
    for (final p in term.pieces) {
      if (p.text.startsWith(prefix)) host = p;
    }
  }
  if (host != null) {
    return UdcEdit(t.substring(0, host.end) + rest + t.substring(host.end), host.end + rest.length);
  }
  final pos = term == null ? c : term.end;
  final start = pos + i;
  return UdcEdit(t.substring(0, pos) + node + t.substring(pos), start, selectEnd: start + 3);
}

/// A sign goes after the term at the cursor ("[" before it); in an empty place, a sign right after another one
/// replaces it.
UdcEdit udcInsertSign(String t, int c, String sign) {
  c = _clamp(t, c);
  if (t.trim().isEmpty) return sign == '[' ? const UdcEdit('[', 1) : UdcEdit(t, c);
  if (udcEmptySlot(t, c)) {
    final prev = lexUdc(t).lastWhere((p) => p.end <= c);
    if (sign != '[' && prev.kind == 'sign' && prev.text != ']') {
      return UdcEdit(t.substring(0, prev.start) + sign + t.substring(c), prev.start + sign.length);
    }
    return UdcEdit(t.substring(0, c) + sign + t.substring(c), c + sign.length);
  }
  final term = _termAt(t, c)!;
  final pos = sign == '[' ? term.start : term.end;
  return UdcEdit(t.substring(0, pos) + sign + t.substring(pos), pos + sign.length);
}

/// Removes the part at the cursor (the one it is in or right after); at the end, the last part.
UdcEdit udcBackspace(String t, int c) {
  c = _clamp(t, c);
  final pieces = lexUdc(t);
  UdcPiece? target;
  for (final p in pieces) {
    if (p.start < c && c <= p.end) target = p;
  }
  target ??= pieces.where((p) => p.end <= c).lastOrNull ?? pieces.firstOrNull;
  if (target == null) return const UdcEdit('', 0);
  return UdcEdit(t.substring(0, target.start) + t.substring(target.end), target.start);
}
