import 'fold_table.dart';
import 'udc_syntax.dart';

/// The query language of the search boxes: a port of shared/python/udc_core/query.py (the reference; both pass
/// shared/contracts/query_cases.json).
///
///     words          every word must appear, in any order: `redes neuronales` (the same as `redes AND neuronales`)
///     "a phrase"     the words together, in this order
///     a OR b         either of them (also `a | b`)
///     -word          leave out what has that word (also -"a phrase", -(a OR b))
///     ( )            grouping: `(chemistry OR metallurgy) process`
///     978-84-...     ISBN, ISSN and other long numbers match with or without hyphens or spaces
///     *  ?           wildcards: `electr*` = electr + any letters, `organi?ation` = one character
///     exact          the whole text is one phrase that must appear as whole words (wildcards still work)
///
/// NOT (-) binds first, then AND (written or not), then OR: `metallurgy AND process OR chip` = (metallurgy AND
/// process) OR chip. A UDC number keeps its parentheses: `61(460)` and `(460)` are terms, not groups.
/// [parseQuery] only reads the query into an expression; each caller decides where and how to match the terms.

Map<int, int>? _foldMap;

/// The comparison form of a text: lower case, no accents, the same length (so the offsets of a match in the folded
/// text are valid in the original). The same answer as Python's fold(), through the table that
/// tool/make_fold_table.py writes from it.
String foldText(String s) {
  final m = _foldMap ??= {for (var i = 0; i + 1 < kFoldPairs.length; i += 2) kFoldPairs[i]: kFoldPairs[i + 1]};
  final b = StringBuffer();
  for (final r in s.runes) {
    b.writeCharCode(m[r] ?? r);
  }
  return b.toString();
}

/// One term of a query. [kind]: word, phrase, number (ISBN, ISSN: hyphens and spaces do not count) or notation
/// (61, 4.5, 821.134.2(720): the UDC analyzer reads it). [wild]: has * or ?. [whole]: exact search, whole words.
class QueryTerm {
  final String text; // folded
  final String kind;
  final bool wild;
  final bool whole;
  final String raw; // as typed (accents and capitals), for the chips
  const QueryTerm(this.text, this.kind, {this.wild = false, this.whole = false, String? raw}) : raw = raw ?? text;

  Map<String, dynamic> toJson() => {'text': text, 'kind': kind, 'wild': wild, if (whole) 'whole': true};

  String get _body => kind == 'number'
      ? [for (final c in text.split('')) if (c != '-' && c != ' ' && c != '\t') _escape(c)].join(r'[-\s]?')
      : _wild(text);

  /// The pattern of this term for folded text, as the server matches it: anywhere ("red" also finds "redes").
  RegExp get regExp => RegExp(whole ? '(?<!$_w)$_body(?!$_w)' : _body, unicode: true);

  /// The same term as whole words ("chemist" finds "chemist", not "chemistry"; "chemist*" finds both).
  RegExp get wordRegExp => RegExp('(?<!$_w)$_body(?!$_w)', unicode: true);
}

/// A query read into an expression: a term, AND / OR of several, or NOT of one.
class QueryNode {
  final String op; // term, and, or, not
  final QueryTerm? term;
  final List<QueryNode> items;
  const QueryNode.term(QueryTerm this.term)
      : op = 'term',
        items = const [];
  const QueryNode(this.op, this.items) : term = null;

  Map<String, dynamic> toJson() => switch (op) {
        'term' => {'term': term!.toJson()},
        'not' => {'not': items.single.toJson()},
        _ => {op: [for (final x in items) x.toJson()]},
      };

  /// Whether something matches; [test] says whether one term matches it.
  bool evaluate(bool Function(QueryTerm t) test) => switch (op) {
        'term' => test(term!),
        'not' => !items.single.evaluate(test),
        'and' => items.every((x) => x.evaluate(test)),
        _ => items.any((x) => x.evaluate(test)),
      };

  /// The terms; [positive] leaves out those under a NOT (they are never painted).
  List<QueryTerm> terms({bool positive = true}) => switch (op) {
        'term' => [term!],
        'not' => positive ? const [] : items.single.terms(positive: false),
        _ => [for (final x in items) ...x.terms(positive: positive)],
      };

  /// The expression written back with the folded terms (as Python's describe()): metallurgy process, -(a OR b).
  String describe() => _write(false);

  /// The same with the terms as typed (the chips): química, not quimica.
  String label() => _write(true);

  String _write(bool raw) {
    String w(QueryNode x) => x._write(raw);
    return switch (op) {
      'term' => () {
          final t = raw ? term!.raw : term!.text;
          return term!.kind == 'phrase' && t.contains(' ') ? '"$t"' : t;
        }(),
      'not' => '-${items.single.op == 'term' ? w(items.single) : '(${w(items.single)})'}',
      'and' => [for (final x in items) x.op == 'or' ? '(${w(x)})' : w(x)].join(' '),
      _ => [for (final x in items) w(x)].join(' OR '),
    };
  }
}

/// A query read: its expression (null = nothing to search).
class ParsedQuery {
  final QueryNode? expr;
  const ParsedQuery(this.expr);
  bool get isEmpty => expr == null;

  Map<String, dynamic>? toJson() => expr?.toJson();
  bool evaluate(bool Function(QueryTerm t) test) => expr?.evaluate(test) ?? false;
  List<QueryTerm> terms({bool positive = true}) => expr?.terms(positive: positive) ?? const [];
  String describe() => expr?.describe() ?? '';

  /// The alternatives of the ORs that are part of what is searched (a chip each): `a b OR c` -> [a b, c];
  /// `(metal OR chemistry) -alloy` -> [metal, chemistry]; `(a OR b) (c OR d)` -> [a, b, c, d]. Not those under a NOT,
  /// nor ORs inside an alternative. None without OR.
  List<QueryNode> get alternatives {
    final out = <QueryNode>[];
    void visit(QueryNode x) {
      if (x.op == 'or') {
        out.addAll(x.items);
      } else if (x.op == 'and') {
        x.items.forEach(visit);
      }
    }

    if (expr != null) visit(expr!);
    return out;
  }
}

// Python's \w (letters, digits, _ of every script); in Dart \w is ASCII only
const _w = r'[\p{L}\p{N}_]';

/// Escapes the characters that mean something in a pattern (in unicode mode no other character may be escaped).
String _escape(String c) => r'\^$.|?*+()[]{}/'.contains(c) ? '\\$c' : c;

String _wild(String text) {
  final b = StringBuffer();
  for (final c in text.split('')) {
    if (c == '*') {
      b.write('$_w*');
    } else if (c == '?') {
      b.write('.');
    } else if (c.trim().isEmpty) {
      b.write(r'\s+');
    } else {
      b.write(_escape(c));
    }
  }
  return b.toString();
}

final _numberRe = RegExp(r'^[0-9Xx][0-9Xx\s-]*$');
final _notationStart = RegExp(r'^[0-9(="]');

bool _isNotation(String text) => _notationStart.hasMatch(text) && checkUdcSyntax(text) == null;

String _kind(String text, bool phrase) {
  if (_numberRe.hasMatch(text) && RegExp(r'[0-9]').allMatches(text).length >= 8) return 'number';
  if (phrase) return 'phrase';
  if (_isNotation(text)) return 'notation';
  return 'word';
}

QueryTerm _term(String text, {bool phrase = false, bool whole = false, String? raw}) =>
    QueryTerm(text, _kind(text, phrase), wild: text.contains('*') || text.contains('?'), whole: whole, raw: raw);

/// Python's str.strip(chars).
String _strip(String s, String chars) {
  var a = 0, b = s.length;
  while (a < b && chars.contains(s[a])) {
    a++;
  }
  while (b > a && chars.contains(s[b - 1])) {
    b--;
  }
  return s.substring(a, b);
}

bool _space(String c) => c.trim().isEmpty;

/// Tokens: ('term', term) ('or') ('and') ('not') ('(') (')').
/// [orig] is the query as typed: fold keeps the length, so its offsets give each term as typed.
List<(String, QueryTerm?)> _lex(String q, String orig) {
  final out = <(String, QueryTerm?)>[];
  var i = 0;
  final n = q.length;
  while (i < n) {
    final c = q[i];
    if (_space(c)) {
      i++;
      continue;
    }
    if (c == '"') {
      var j = q.indexOf('"', i + 1);
      if (j < 0) j = n;
      final text = q.substring(i + 1, j);
      final raw = orig.substring(i + 1, j);
      i = j + 1;
      if (_strip(text, ' *?').isNotEmpty) out.add(('term', _term(text, phrase: true, raw: raw)));
      continue;
    }
    if (c == ')') {
      out.add((')', null));
      i++;
      continue;
    }
    if (c == '-' && i + 1 < n && (q[i + 1] == '"' || q[i + 1] == '(')) {
      out.add(('not', null));
      i++;
      continue;
    }
    var j = i;
    while (j < n && !_space(q[j])) {
      j++;
    }
    var raw = q.substring(i, j);
    if (c == '(' && !_isNotation(raw)) {
      out.add(('(', null));
      i++;
      continue;
    }
    if (!_isNotation(raw) && raw.contains(')')) raw = raw.substring(0, raw.indexOf(')')); // chip) -> chip, ")"
    final typed = orig.substring(i, i + raw.length);
    i += raw.length;
    if (raw == '|' || raw == 'or') {
      out.add(('or', null));
    } else if (raw == 'and' || raw == '&' || raw == '&&') {
      out.add(('and', null));
    } else if (raw.startsWith('-') && raw.length > 1) {
      if (_strip(raw.substring(1), '*?').isNotEmpty) {
        out.addAll([('not', null), ('term', _term(raw.substring(1), raw: typed.substring(1)))]);
      }
    } else if (_strip(raw, '*?').isNotEmpty) {
      out.add(('term', _term(raw, raw: typed)));
    }
  }
  return out;
}

class _Parser {
  final List<(String, QueryTerm?)> t;
  var i = 0;
  _Parser(this.t);

  String? get peek => i < t.length ? t[i].$1 : null;
  (String, QueryTerm?) take() => t[i++];

  QueryNode? expr() {
    final items = <QueryNode>[];
    final first = conj();
    if (first != null) items.add(first);
    while (peek == 'or') {
      take();
      final x = conj();
      if (x != null) items.add(x);
    }
    return _join('or', items);
  }

  QueryNode? conj() {
    final items = <QueryNode>[];
    while (peek != null && peek != 'or' && peek != ')') {
      if (peek == 'and') {
        take();
        continue;
      }
      final x = unary();
      if (x != null) items.add(x);
    }
    return _join('and', items);
  }

  QueryNode? unary() {
    final k = peek;
    if (k == 'not') {
      take();
      final x = unary();
      return x == null ? null : QueryNode('not', [x]);
    }
    if (k == '(') {
      take();
      final x = expr();
      if (peek == ')') take();
      return x;
    }
    if (k == 'term') return QueryNode.term(take().$2!);
    take(); // an operator where a term should be
    return null;
  }
}

QueryNode? _join(String op, List<QueryNode> items) {
  final flat = <QueryNode>[for (final x in items) ...(x.op == op ? x.items : [x])];
  if (flat.isEmpty) return null;
  return flat.length == 1 ? flat.single : QueryNode(op, flat);
}

/// Reads a query of the search boxes (see the top of this file).
ParsedQuery parseQuery(String query, {bool exact = false}) {
  final orig = query.trim();
  final q = foldText(orig);
  if (q.isEmpty) return const ParsedQuery(null);
  if (exact) {
    final text = _strip(q, '"');
    return ParsedQuery(_strip(text, ' *?').isEmpty ? null : QueryNode.term(_term(text, phrase: true, whole: true)));
  }
  final p = _Parser(_lex(q, orig));
  final parts = <QueryNode>[];
  while (p.peek != null) {
    final x = p.expr();
    if (x != null) parts.add(x);
    if (p.peek == ')') p.take(); // a ")" with no "(" is skipped
  }
  return ParsedQuery(_join('and', parts));
}
