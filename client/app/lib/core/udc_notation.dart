import 'i18n.dart';
import 'models.dart';

/// Splitting of a UDC number into its components, as the server does (server/notation.py, same regex).
///
/// '004.8:61(460)=134.2' -> 004.8 | : | 61 | (460) | =134.2. Each component knows its kind (main number,
/// relation sign, place, language...), which the card and the Number builder use to explain it.

enum UdcKind { time, paren, lang, view, special, common, rel, main, other }

class UdcPart {
  final UdcKind kind;
  final String text;
  final int start;
  final int end;
  const UdcPart(this.kind, this.text, this.start, this.end);
  bool get isSign => kind == UdcKind.rel;
}

final _tokenRe = RegExp(r'("[^"]*")' // time
    r'|(\([^()]*\))' // place, form, ethnic grouping...
    r'|(=[0-9][0-9.]*)' // language
    r'|(\.00[0-9.]*)' // point of view
    r"|(\.0[0-9]+|-[1-9][0-9.]*|['`][0-9][0-9.]*)" // special auxiliaries
    r'|(-0[0-9.]*)' // common auxiliaries of general characteristics
    r'|(::|[:+/])' // relation signs
    r'|([0-9][0-9.]*)'); // main number

const _kinds = [
  UdcKind.time, UdcKind.paren, UdcKind.lang, UdcKind.view, UdcKind.special, UdcKind.common, UdcKind.rel,
  UdcKind.main
];

/// Components of a UDC number; characters that are not UDC notation are skipped.
List<UdcPart> tokenizeUdc(String s) {
  final out = <UdcPart>[];
  var pos = 0;
  while (pos < s.length) {
    final m = _tokenRe.matchAsPrefix(s, pos);
    if (m == null) {
      if (s[pos] == '[' || s[pos] == ']') out.add(UdcPart(UdcKind.rel, s[pos], pos, pos + 1));
      pos++;
      continue;
    }
    for (var g = 1; g <= 8; g++) {
      if (m.group(g) != null) {
        out.add(UdcPart(_kinds[g - 1], m.group(0)!, m.start, m.end));
        break;
      }
    }
    pos = m.end;
  }
  return out;
}

/// Tree nodes that group classes without being one: "+, /" (Table 1a), ":, ::, []", "(1/9)", "=...",
/// "(0...)", "62-1/-9", "*, A/Z"... Clicking them only opens or closes them, in the main tree and in the
/// Number builder (choosing one would put a range or a list in the box, which is not a UDC number).
bool isUdcGroup(String code) {
  const signs = {'+', '/', ':', '::', '[]'};
  if (signs.contains(code)) return false; // the signs themselves can be used (they act as the buttons)
  if (code.contains(', ') || code == '*' || code == 'A/Z') return true; // lists of signs (Table 1a, 1b, 1h)
  // the root of a table: =...  (0...)  (=...)  "..."  -0...
  if (RegExp(r'\.\.\.[)"]?$').hasMatch(code)) return true;
  // a range: (1/9), =1/=9, 62-1/-9, .01/.09 (choose one of its members instead)
  return code.contains('/');
}


/// Name of a relation sign (also used for the buttons of the Number builder).
String udcSignName(String sign) => switch (sign) {
      '+' => tr('Addition (coordination)'),
      '/' => tr('Consecutive extension'),
      ':' => tr('Simple relation'),
      '::' => tr('Order-fixing relation'),
      '[' || ']' || '[]' => tr('Subgrouping'),
      _ => sign,
    };

/// Generic name of a kind of component, when the class itself is not in the tree.
String udcKindName(UdcKind k, String text) => switch (k) {
      UdcKind.time => tr('time'),
      UdcKind.lang => tr('language'),
      UdcKind.view => tr('point of view'),
      UdcKind.special => tr('special auxiliary'),
      UdcKind.common => tr('general characteristics'),
      UdcKind.paren => text.startsWith('(0')
          ? tr('form')
          : text.startsWith('(=')
              ? tr('ethnic grouping, nationality')
              : tr('place'),
      UdcKind.main => tr('main number'),
      _ => '',
    };

/// One line of the breakdown: '004.8' -> 'Artificial intelligence'. [exact] is false when the meaning is the
/// one of a broader class (the number is more specific than the tree).
class UdcMeaning {
  final UdcPart part;
  final String code; // class of the tree that gives the meaning ('' = none)
  final String label;
  final bool exact;
  const UdcMeaning(this.part, this.code, this.label, this.exact);
}

/// Candidates from the most to the least specific, keeping the wrapper: (460.1) -> (460.1), (460), (46), (4).
List<String> _shorter(String text) {
  var pre = '', body = text, post = '';
  if ((text.startsWith('(') || text.startsWith('"')) && text.length > 2) {
    pre = text[0];
    body = text.substring(1, text.length - 1);
    post = text[text.length - 1];
  }
  final lead = RegExp(r'^[^0-9]*').firstMatch(body)!.group(0)!;
  final out = <String>[];
  while (body.length > lead.length) {
    out.add('$pre$body$post');
    body = body.substring(0, body.length - 1);
    while (body.endsWith('.')) {
      body = body.substring(0, body.length - 1);
    }
  }
  return out;
}

/// Meaning of every component of [udc], looked up in the tree in [lang].
List<UdcMeaning> explainUdc(UdcIndex index, String udc, String lang) {
  final out = <UdcMeaning>[];
  var lastMain = '';
  for (final p in tokenizeUdc(udc)) {
    if (p.isSign) {
      final node = index.byCode[p.text == '[' || p.text == ']' ? '[]' : p.text];
      out.add(UdcMeaning(p, '', node?.label(lang) ?? udcSignName(p.text), true));
      continue;
    }
    final cands = <String>[];
    if (p.kind == UdcKind.main) lastMain = p.text;
    if ((p.kind == UdcKind.special || p.kind == UdcKind.view) && lastMain.isNotEmpty) {
      // special auxiliaries sit next to their main class in the tree ('62-1')
      var m = lastMain;
      while (m.isNotEmpty) {
        cands.add('$m${p.text}');
        m = m.substring(0, m.length - 1);
        while (m.endsWith('.')) {
          m = m.substring(0, m.length - 1);
        }
      }
    }
    cands.addAll(_shorter(p.text));
    String? hit;
    for (final c in cands) {
      if (index.byCode.containsKey(c)) {
        hit = c;
        break;
      }
    }
    if (hit == null) {
      out.add(UdcMeaning(p, '', udcKindName(p.kind, p.text), false));
    } else {
      final exact = hit == p.text || hit.endsWith(p.text);
      out.add(UdcMeaning(p, hit, index.byCode[hit]!.label(lang), exact));
    }
  }
  return out;
}

// ============================================================================================================
// UDC analyzer: a port of shared/python/udc_core/analyze.py (the reference; both pass
// shared/contracts/udc_analysis_cases.json). What each piece of a UDC number means, and whether it is a real class.
//
// lexUdc(text)                         the pieces, without the tree (a range end completed: 517.2/.3 -> 517.3)
// analyzeUdc(text, known, cancelled)   one part per meaning: pre-composed classes first (821.134.2(720)), ranges,
//                                      main + special (531.08 -> 531 + .08), else the nearest broader class; each
//                                      with a status: exact, broader, not_in_tables, cancelled, malformed
// udcNodesFor(text, known)             the tree classes where an item with this number appears
//
// Points: a point after every three digits (517.2, 821.134.2); a shorter group only before a special .0
// (53.08, 025.4.01). 5.1888888, 51.7 and 5171 are malformed.

/// What a part of a number is worth. broader = the meaning of a broader class, as UDC intends (a special auxiliary
/// of a broader main class, a year inside its century).
enum UdcStatus { exact, broader, notInTables, cancelled, malformed }

const _statusNames = {
  UdcStatus.exact: 'exact',
  UdcStatus.broader: 'broader',
  UdcStatus.notInTables: 'not_in_tables',
  UdcStatus.cancelled: 'cancelled',
  UdcStatus.malformed: 'malformed',
};

/// A cancelled notation: when, and what replaces it.
class UdcCancelInfo {
  final int? year;
  final List<String> replacedBy;
  const UdcCancelInfo(this.year, this.replacedBy);
}

/// A piece of a number as the lexer reads it (no tree). [kind]: main special view common language place form ethnic
/// time letters nonudc sign unknown.
class UdcPiece {
  String kind;
  final String text; // as typed
  final int start;
  final int end;
  String value; // what it stands for: the text, or the completed end of a range
  String? rangeFrom; // after "/": the start of the range
  String? error; // malformed: a message key
  UdcPiece(this.kind, this.text, this.start, this.end, {String? value, this.error}) : value = value ?? text;
}

/// One part of an analyzed number. [message] is a key (malformed, range_no_start, not_udc, not_in_tables, broader,
/// cancelled) and [args] its arguments (nearest, char, year, replaced_by): each screen writes it in its language.
class UdcAnalyzedPart {
  final String kind;
  final String text; // as typed (several pieces for a pre-composed class)
  final int start;
  final int end;
  final String value; // what it stands for (the completed range end, else the text)
  String code; // the tree class that gives the meaning ('' = none)
  UdcStatus status;
  String? message;
  Map<String, Object?> args;
  String? rangeFrom; // the start of the range this part ends
  final bool composed; // a pre-composed class made of several pieces

  UdcAnalyzedPart(this.kind, this.text, this.start, this.end, this.value, this.code, this.status,
      {this.message, Map<String, Object?>? args, this.rangeFrom, this.composed = false})
      : args = args ?? {};

  bool get isSign => kind == 'sign';

  /// The same form as the shared cases (fields left out when empty).
  Map<String, Object?> toJson() => {
        'kind': kind,
        'text': text,
        'start': start,
        'end': end,
        'code': code,
        'status': _statusNames[status],
        if (value != text) 'value': value,
        if (message != null) 'message': message,
        if (args.isNotEmpty) 'args': args,
        if (rangeFrom != null) 'range_from': rangeFrom,
        if (composed) 'composed': true,
      };
}

/// Version of [udcNodesFor] (the server rebuilds its index when Python's changes).
const kUdcNodesVersion = '2';

final _run = RegExp(r'[0-9][0-9.]*');
final _lettersRe = RegExp(r'[A-Z][A-Za-z0-9]*(?:\.[A-Za-z][A-Za-z0-9]*)*');
final _nonUdcRe = RegExp(r'\*[A-Za-z0-9.\-]+');
final _parenRe = RegExp(r'\([^()]*\)');
const _signTexts = ['::', ':', '+', '/', '[', ']'];

bool _digit(String c) => c.length == 1 && c.codeUnitAt(0) >= 48 && c.codeUnitAt(0) <= 57;
bool _digits(String t) => t.isNotEmpty && t.split('').every(_digit);
String _at(String s, int i) => i < s.length ? s[i] : '';

/// Digits grouped by points as UDC writes them (see the top of this section).
bool udcPointsOk(String run) {
  final g = run.split('.');
  if (g.any((x) => x.isEmpty || x.length > 3 || !_digits(x))) return false;
  for (var j = 0; j < g.length - 1; j++) {
    if (g[j].length != 3 && !g[j + 1].startsWith('0')) return false;
  }
  return true;
}

/// Where a special auxiliary .0... starts inside a run of digits ('53.08' -> 2), or -1.
int _specialStart(String run) {
  var pos = 0;
  final g = run.split('.');
  for (var j = 0; j < g.length - 1; j++) {
    pos += g[j].length;
    if (g[j].isNotEmpty && g[j].length < 3 && g[j + 1].startsWith('0')) return pos;
    pos += 1;
  }
  return -1;
}

String _parenKind(String text) {
  final inner = _at(text, 1);
  return inner == '0' ? 'form' : inner == '=' ? 'ethnic' : 'place';
}

String _kindOf(String value) {
  if (_digit(_at(value, 0))) return 'main';
  if (value.startsWith('.00')) return 'view';
  if (value.startsWith('-0')) return 'common';
  return 'special';
}

String? _runError(UdcPiece p) {
  if (const {'time', 'letters', 'nonudc', 'sign', 'unknown'}.contains(p.kind)) return null;
  var body = p.text;
  if (const {'special', 'view', 'common', 'language'}.contains(p.kind)) body = body.substring(1);
  for (final m in _run.allMatches(body)) {
    if (!udcPointsOk(m.group(0)!)) return 'malformed';
  }
  return null;
}

/// The pieces of a UDC number, without the tree. Characters that are not UDC notation become 'unknown'.
List<UdcPiece> lexUdc(String s) {
  final out = <UdcPiece>[];
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (c.trim().isEmpty) {
      i++;
      continue;
    }
    final sign = _signTexts.where((g) => s.startsWith(g, i)).firstOrNull;
    if (sign != null) {
      out.add(UdcPiece('sign', sign, i, i + sign.length));
      i += sign.length;
      continue;
    }
    final afterSlash = out.length >= 2 && out.last.text == '/' && out.last.end == i && out[out.length - 2].kind != 'sign';
    final next = _at(s, i + 1);
    UdcPiece? p;
    if (_digit(c)) {
      final run = _run.matchAsPrefix(s, i)!.group(0)!;
      final k = _specialStart(run);
      final j = i + (k > 0 ? k : run.length);
      p = UdcPiece('main', s.substring(i, j), i, j);
    } else if (c == '.' && _digit(next)) {
      final j = _run.matchAsPrefix(s, i + 1)!.end;
      final kind = s.startsWith('.00', i) ? 'view' : next == '0' ? 'special' : 'main';
      p = UdcPiece(kind, s.substring(i, j), i, j);
      if (kind == 'main' && !afterSlash) p.error = 'range_no_start'; // '.3' alone
    } else if (c == '-' && _digit(next)) {
      final j = _run.matchAsPrefix(s, i + 1)!.end;
      p = UdcPiece(next == '0' ? 'common' : 'special', s.substring(i, j), i, j);
    } else if ((c == "'" || c == '`') && _digit(next)) {
      final j = _run.matchAsPrefix(s, i + 1)!.end;
      p = UdcPiece('special', s.substring(i, j), i, j, value: '`${s.substring(i + 1, j)}'); // the tree writes `
    } else if (c == '=' && _digit(next)) {
      final j = _run.matchAsPrefix(s, i + 1)!.end;
      p = UdcPiece('language', s.substring(i, j), i, j);
    } else if (c == '(') {
      final m = _parenRe.matchAsPrefix(s, i);
      if (m != null && m.group(0)!.length > 2) p = UdcPiece(_parenKind(m.group(0)!), m.group(0)!, i, m.end);
    } else if (c == '"') {
      final j = s.indexOf('"', i + 1);
      if (j > i + 1) p = UdcPiece('time', s.substring(i, j + 1), i, j + 1);
    } else if (c == '*') {
      final m = _nonUdcRe.matchAsPrefix(s, i);
      if (m != null) p = UdcPiece('nonudc', m.group(0)!, i, m.end);
    } else if (c.codeUnitAt(0) >= 65 && c.codeUnitAt(0) <= 90) {
      final m = _lettersRe.matchAsPrefix(s, i)!;
      p = UdcPiece('letters', m.group(0)!, i, m.end);
    }
    if (p == null) {
      out.add(UdcPiece('unknown', c, i, i + 1, error: 'not_udc'));
      i++;
      continue;
    }
    if (afterSlash) _completeRange(p, out[out.length - 2]);
    p.error ??= _runError(p);
    out.add(p);
    i = p.end;
  }
  return out;
}

/// After '/': an end that starts with '.' or '-' takes the stem of the start (517.2/.3 -> 517.3, 62-1/-9 -> -9).
void _completeRange(UdcPiece p, UdcPiece prev) {
  p.rangeFrom = prev.value;
  final lead = p.text[0];
  if (lead != '.' && lead != '-') return;
  final stem = prev.value.lastIndexOf(lead);
  if (stem < 0 || !_digits(prev.value.substring(stem + 1).replaceAll('.', ''))) {
    if (p.kind == 'main') p.error = 'range_no_start';
    return;
  }
  p.value = prev.value.substring(0, stem) + p.value;
  p.kind = _kindOf(p.value);
  p.error = null;
}

String _dropLast(String code) {
  var c = code.substring(0, code.length - 1);
  while (c.endsWith('.')) {
    c = c.substring(0, c.length - 1);
  }
  return c;
}

/// '821.134' -> 821.134, 821.13, 821.1, 821, 82, 8
List<String> _prefixes(String code) => [for (var c = code; c.isNotEmpty; c = _dropLast(c)) c];

/// Candidates from the most to the least specific, keeping the wrapper: (460.1) -> (460.1), (460), (46), (4).
List<String> _shorterCodes(String text) {
  var pre = '', body = text, post = '';
  if ((text.startsWith('(') || text.startsWith('"')) && text.length > 2) {
    pre = text[0];
    body = text.substring(1, text.length - 1);
    post = text[text.length - 1];
  }
  final lead = RegExp(r'^[^0-9]*').firstMatch(body)!.group(0)!;
  final out = <String>[];
  while (body.length > lead.length) {
    out.add('$pre$body$post');
    body = _dropLast(body);
  }
  return out;
}

/// (code, how): how = exact, attached (the whole special at a broader main class: 621.3-1 -> 62-1) or near.
(String, String) _nearestCode(UdcPiece p, String lastMain, bool Function(String) known) {
  if ((p.kind == 'special' || p.kind == 'view') && lastMain.isNotEmpty) {
    final shorter = _shorterCodes(p.value);
    for (var i = 0; i < shorter.length; i++) {
      for (final m in _prefixes(lastMain)) {
        if (known(m + shorter[i])) return (m + shorter[i], i > 0 ? 'near' : m == lastMain ? 'exact' : 'attached');
      }
    }
  }
  if (p.kind == 'letters') return (known('A/Z') ? 'A/Z' : '', 'exact');
  if (p.kind == 'nonudc') return (known('*') ? '*' : '', 'exact');
  if (known(p.value)) return (p.value, 'exact');
  return (_shorterCodes(p.value).where(known).firstOrNull ?? '', 'near');
}

/// Rule 3: a main number not in the tree read as main + special .0... when both are real (531.08 -> 531 + .08).
(String, String)? _splitSpecial(String value, bool Function(String) known) {
  for (final m in RegExp(r'\.0').allMatches(value)) {
    final base = value.substring(0, m.start), spec = value.substring(m.start);
    if (known(base) && _prefixes(base).any((b) => known(b + spec))) return (base, spec);
  }
  return null;
}

void _markCancelled(UdcAnalyzedPart part, UdcCancelInfo info, bool Function(String) known) {
  final near = _shorterCodes(part.value).where(known).firstOrNull ?? '';
  part
    ..status = UdcStatus.cancelled
    ..message = 'cancelled'
    ..code = near
    ..args = {'year': info.year, 'replaced_by': [...info.replacedBy], 'nearest': near};
}

UdcAnalyzedPart _one(UdcPiece p, String lastMain, bool Function(String) known, Map<String, UdcCancelInfo> cancelled) {
  final (code, how) = _nearestCode(p, lastMain, known);
  final part = UdcAnalyzedPart(p.kind, p.text, p.start, p.end, p.value, code, UdcStatus.exact, rangeFrom: p.rangeFrom);
  if (p.error != null) {
    part
      ..status = UdcStatus.malformed
      ..message = p.error
      ..args = {'nearest': code};
  } else if ((how == 'exact' && code.isNotEmpty) || p.kind == 'letters' || p.kind == 'nonudc') {
    // the class itself (a name in capitals or a non-UDC notation is free by design)
  } else if (cancelled.containsKey(p.value)) {
    _markCancelled(part, cancelled[p.value]!, known);
    if ((p.kind == 'special' || p.kind == 'view') && code.isNotEmpty) {
      part.code = code;
      part.args['nearest'] = code;
    }
  } else if (how == 'attached' || (p.kind == 'time' && code.isNotEmpty)) {
    part
      ..status = UdcStatus.broader
      ..message = 'broader'
      ..args = {'nearest': code};
  } else {
    part
      ..status = UdcStatus.notInTables
      ..message = 'not_in_tables'
      ..args = {'nearest': code};
  }
  return part;
}

/// The parts of a UDC number with their meaning class and status. [known]: is this code in the tree (e.g.
/// `index.byCode.containsKey`); [cancelled]: cancelled notations not in the tree.
List<UdcAnalyzedPart> analyzeUdc(String text, bool Function(String code) known,
    {Map<String, UdcCancelInfo> cancelled = const {}, bool compose = true}) {
  final pieces = lexUdc(text);
  final parts = <UdcAnalyzedPart>[];
  var lastMain = '';
  var i = 0;
  bool inTree(String c) => known(c) || cancelled.containsKey(c);
  while (i < pieces.length) {
    final p = pieces[i];
    if (p.kind == 'sign') {
      final c = (p.text == '[' || p.text == ']') ? '[]' : p.text;
      parts.add(UdcAnalyzedPart('sign', p.text, p.start, p.end, p.text, known(c) ? c : '', UdcStatus.exact));
      i++;
      continue;
    }
    if (p.kind == 'unknown') {
      parts.add(UdcAnalyzedPart('unknown', p.text, p.start, p.end, p.text, '', UdcStatus.malformed,
          message: 'not_udc', args: {'char': p.text}));
      i++;
      continue;
    }

    // 1. pre-composed: the longest run of touching pieces (no sign in between) that is a tree code
    if (compose && p.error == null) {
      var last = i;
      while (last + 1 < pieces.length &&
          pieces[last + 1].kind != 'sign' &&
          pieces[last + 1].kind != 'unknown' &&
          pieces[last + 1].start == pieces[last].end &&
          pieces[last + 1].error == null) {
        last++;
      }
      int? hit;
      String cand = '';
      for (var j = last; j > i; j--) {
        cand = pieces.sublist(i, j + 1).map((q) => q.value).join();
        if (inTree(cand)) {
          hit = j;
          break;
        }
      }
      if (hit != null) {
        for (final q in pieces.sublist(i, hit + 1)) {
          if (q.kind == 'main') lastMain = q.value;
        }
        final part = UdcAnalyzedPart(p.kind, text.substring(p.start, pieces[hit].end), p.start, pieces[hit].end, cand,
            cand, UdcStatus.exact,
            rangeFrom: p.rangeFrom, composed: true);
        if (!known(cand)) _markCancelled(part, cancelled[cand]!, known);
        parts.add(part);
        i = hit + 1;
        continue;
      }
    }

    // 3. main + special
    if (p.kind == 'main' && p.error == null && !inTree(p.value) && p.value == p.text) {
      final split = _splitSpecial(p.value, known);
      if (split != null) {
        final (base, spec) = split;
        final k = p.start + base.length;
        parts.add(UdcAnalyzedPart('main', base, p.start, k, base, base, UdcStatus.exact));
        lastMain = base;
        final q = UdcPiece(_kindOf(spec), spec, k, p.end);
        final (code, _) = _nearestCode(q, lastMain, known);
        parts.add(UdcAnalyzedPart(q.kind, spec, k, p.end, spec, code, UdcStatus.broader,
            message: 'broader', args: {'nearest': code}));
        i++;
        continue;
      }
    }

    // 2 and 4. one piece: itself, or the nearest broader class
    if (p.kind == 'main') lastMain = p.value;
    parts.add(_one(p, lastMain, known, cancelled));
    i++;
  }
  // the start of a range is the whole part before "/" (62-1/-9: 62-1, not -1)
  for (var k = 2; k < parts.length; k++) {
    if (parts[k].rangeFrom != null && parts[k - 1].text == '/' && parts[k - 2].kind != 'sign') {
      parts[k].rangeFrom = parts[k - 2].composed ? parts[k - 2].code : parts[k - 2].value;
    }
  }
  return parts;
}

/// Tree classes for one notation: each part's class (the nearest one when the number is more detailed than the
/// tree) and, for a pre-composed class, also the classes of its pieces (from general to specific: 62, 62-1).
List<String> udcNodesFor(String notation, bool Function(String code) known) {
  final found = <String>[];
  void add(String c) {
    if (c.isNotEmpty && !found.contains(c)) found.add(c);
  }

  const skip = {'sign', 'letters', 'nonudc'};
  for (final part in analyzeUdc(notation, known)) {
    if (skip.contains(part.kind)) continue;
    if (part.composed) {
      for (final sub in analyzeUdc(part.value, known, compose: false)) {
        if (!skip.contains(sub.kind)) add(sub.code);
      }
    }
    add(part.code);
  }
  return found;
}
