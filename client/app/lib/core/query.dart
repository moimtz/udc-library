import 'fold_table.dart';
import 'udc_syntax.dart';

/// The query language of the search boxes: a port of shared/python/udc_core/query.py (the reference; both pass
/// shared/contracts/query_cases.json).
///
///     words          every word must appear, in any order: `redes neuronales`
///     "a phrase"     the words together, in this order
///     a | b          either of them (also `a OR b`)
///     a AND b        both (the same as `a b`; also `a & b`)
///     978-84-...     ISBN, ISSN and other long numbers match with or without hyphens or spaces
///     -word          leave out what has that word
///     *  ?           wildcards: `electr*` = electr + any letters, `organi?ation` = one character
///     exact          the whole text is one phrase that must appear as whole words (wildcards still work)
///
/// [parseQuery] only reads the query; each caller decides where to match ([QueryTerm.regExp] on folded text).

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
  const QueryTerm(this.text, this.kind, {this.wild = false, this.whole = false});

  Map<String, dynamic> toJson() => {'text': text, 'kind': kind, 'wild': wild, if (whole) 'whole': true};

  /// The pattern of this term, for folded text.
  RegExp get regExp {
    String body;
    if (kind == 'number') {
      body = [for (final c in text.split('')) if (c != '-' && c != ' ' && c != '\t') _escape(c)].join(r'[-\s]?');
    } else {
      body = _wild(text);
    }
    if (whole) body = '(?<!$_w)$body(?!$_w)';
    return RegExp(body, unicode: true);
  }
}

/// Groups of OR terms (every group must match) and excluded terms (none may match).
class ParsedQuery {
  final List<List<QueryTerm>> groups;
  final List<QueryTerm> excluded;
  const ParsedQuery(this.groups, this.excluded);
  bool get isEmpty => groups.isEmpty && excluded.isEmpty;

  Map<String, dynamic> toJson() => {
        'groups': [
          for (final g in groups) [for (final t in g) t.toJson()]
        ],
        'excluded': [for (final t in excluded) t.toJson()],
      };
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

final _termRe = RegExp(r'"([^"]*)"|(\S+)');
final _numberRe = RegExp(r'^[0-9Xx][0-9Xx\s-]*$');
final _notationStart = RegExp(r'^[0-9(="]');

String _kind(String text, bool phrase) {
  if (_numberRe.hasMatch(text) && RegExp(r'[0-9]').allMatches(text).length >= 8) return 'number';
  if (phrase) return 'phrase';
  if (_notationStart.hasMatch(text) && checkUdcSyntax(text) == null) return 'notation';
  return 'word';
}

QueryTerm _term(String text, {bool phrase = false, bool whole = false}) =>
    QueryTerm(text, _kind(text, phrase), wild: text.contains('*') || text.contains('?'), whole: whole);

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

/// Reads a query of the search boxes (see the top of this file).
ParsedQuery parseQuery(String query, {bool exact = false}) {
  final q = foldText(query.trim());
  if (q.isEmpty) return const ParsedQuery([], []);
  if (exact) {
    return ParsedQuery([
      [_term(_strip(q, '"'), phrase: true, whole: true)]
    ], const []);
  }
  final groups = <List<QueryTerm>>[];
  final excluded = <QueryTerm>[];
  var pendingOr = false;
  for (final m in _termRe.allMatches(q)) {
    final phrase = m.group(1), word = m.group(2);
    if (word == '|' || word == 'or') {
      pendingOr = groups.isNotEmpty;
      continue;
    }
    if (word == 'and' || word == '&' || word == '&&') {
      pendingOr = false; // every word is required anyway: AND only reads better
      continue;
    }
    final negative = word != null && word.startsWith('-') && word.length > 1;
    final text = phrase ?? (negative ? word.substring(1) : word!);
    if (_strip(text, '*?').isEmpty) continue;
    final t = _term(text, phrase: phrase != null);
    if (negative) {
      excluded.add(t);
    } else if (pendingOr) {
      groups.last.add(t);
    } else {
      groups.add([t]);
    }
    pendingOr = false;
  }
  return ParsedQuery(groups, excluded);
}
