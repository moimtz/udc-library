import 'models.dart';
import 'query.dart';
import 'udc_notation.dart';

/// Search in the UDC tree with the language of the search panel's text box (core/query.dart): words, "a phrase",
/// AND / OR / -NOT with parentheses (AND before OR), electr*, and UDC numbers. The tree is never filtered: the caller
/// opens the way to the matches and paints them (Number builder).
///
/// Adapted to the tree (short names, thousands of related words): a word or phrase matches **whole words** of a
/// class name or of its "Including" note: `chemist` finds "chemist" but not "chemistry"; `chemist*` finds both.
/// A number (61, (460), =134, "19") matches the start of a class code, so its subdivisions too, as the UDC box of the
/// search panel does; 821.134.2(720) and 517.2/.3 also go through the UDC analyzer and find their classes.

/// Where one class matched: offsets in its code, name and note (the folded texts keep the length).
class TreeHit {
  final List<List<int>> code;
  final List<List<int>> label;
  final List<List<int>> including;

  /// The alternatives of the OR ([TreeSearchResult.chips]) that this class matched.
  final Set<int> chips;
  const TreeHit(this.code, this.label, this.including, this.chips);

  /// Only the "Including" note matched (the row gets a small mark).
  bool get noteOnly => code.isEmpty && label.isEmpty && including.isNotEmpty;
}

class TreeSearchResult {
  final ParsedQuery query;

  /// The matching classes in tree order (top to bottom).
  final List<String> order;
  final Map<String, TreeHit> hits;

  /// One chip per alternative of the ORs searched ([ParsedQuery.alternatives]: `(metal OR chemistry) -alloy` ->
  /// "metal", "chemistry"), as typed, with how many classes it matched.
  final List<String> chips;
  final List<int> chipCounts;
  const TreeSearchResult(this.query, this.order, this.hits, this.chips, this.chipCounts);

  static const empty = TreeSearchResult(ParsedQuery(null), [], {}, [], []);
  bool get isEmpty => query.isEmpty;

  /// The matches to walk: all of them, or only those of one chip.
  List<String> walk(int? chip) =>
      chip == null ? order : [for (final c in order) if (hits[c]!.chips.contains(chip)) c];
}

/// The folded texts of a tree in one language, made once (72,000 classes).
class _Folded {
  final List<UdcNode> nodes;
  final List<String> code, label, including;
  _Folded(this.nodes, this.code, this.label, this.including);
}

final _cache = Expando<Map<String, _Folded>>();

_Folded _folded(UdcIndex index, String lang) {
  final byLang = _cache[index] ??= {};
  return byLang[lang] ??= () {
    final nodes = index.byCode.values.toList(); // in tree order (ord)
    return _Folded(nodes, [for (final n in nodes) foldText(n.displayCode)], [for (final n in nodes) foldText(n.label(lang))],
        [for (final n in nodes) foldText(n.includingIn(lang))]);
  }();
}

/// A term that can be a code: a number or an auxiliary sign at its start (61, (460), =134, "19", -05, .08).
bool _codeLike(String t) => t.isNotEmpty && '0123456789(="-\'`.'.contains(t[0]);

/// The descendants of [scope] (the classes themselves left out): the search is limited to them.
Set<String> scopeDescendants(UdcIndex index, Iterable<String> scope) {
  final out = <String>{};
  final stack = <String>[];
  for (final s in scope) {
    stack.addAll((index.children[s] ?? const <UdcNode>[]).map((n) => n.code));
  }
  while (stack.isNotEmpty) {
    final c = stack.removeLast();
    if (out.add(c)) stack.addAll((index.children[c] ?? const <UdcNode>[]).map((n) => n.code));
  }
  return out;
}

TreeSearchResult searchTree(UdcIndex index, String text, String lang, {Set<String> scope = const {}}) {
  final q = parseQuery(text);
  if (q.isEmpty || index.isEmpty) return TreeSearchResult(q, const [], const {}, const [], const []);
  final f = _folded(index, lang);
  final allowed = scope.isEmpty ? null : scopeDescendants(index, scope);
  final all = q.terms(positive: false);
  final shown = q.terms().toSet();
  final alternatives = q.alternatives;
  // the classes a UDC number stands for (821.134.2(720) -> that class; 517.2/.3 -> 517.2 and 517.3)
  final analyzed = <QueryTerm, Set<String>>{
    for (final t in all)
      if (t.kind == 'notation')
        t: {
          for (final p in analyzeUdc(t.text, index.byCode.containsKey))
            if (!p.isSign && p.code.isNotEmpty && p.status == UdcStatus.exact) p.code
        }
  };
  final words = {for (final t in all) t: t.wordRegExp};
  final codes = {for (final t in all) t: t.regExp};

  final order = <String>[];
  final hits = <String, TreeHit>{};
  final counts = List.filled(alternatives.length, 0);
  for (var i = 0; i < f.nodes.length; i++) {
    final n = f.nodes[i];
    if (allowed != null && !allowed.contains(n.code)) continue;
    if (n.isHeading || n.isInfo) continue;
    final memo = <QueryTerm, (List<List<int>>, List<List<int>>, List<List<int>>)?>{};
    // where term [t] matches this class: (code, name, note) spans, or null
    (List<List<int>>, List<List<int>>, List<List<int>>)? match(QueryTerm t) => memo.putIfAbsent(t, () {
          final code = <List<int>>[];
          if (_codeLike(t.text)) {
            final m = codes[t]!.matchAsPrefix(f.code[i]);
            if (m != null && m.end > 0) code.add([0, m.end]);
          }
          if (code.isEmpty && (analyzed[t]?.contains(n.code) ?? false)) code.add([0, f.code[i].length]);
          List<List<int>> spans(String s) => [
                for (final m in words[t]!.allMatches(s))
                  if (m.end > m.start) [m.start, m.end]
              ];
          final label = spans(f.label[i]);
          final incl = f.including[i].isEmpty ? const <List<int>>[] : spans(f.including[i]);
          return code.isEmpty && label.isEmpty && incl.isEmpty ? null : (code, label, incl);
        });
    if (!q.evaluate((t) => match(t) != null)) continue;
    final code = <List<int>>[], label = <List<int>>[], incl = <List<int>>[];
    for (final t in shown) {
      final m = match(t);
      if (m == null) continue;
      code.addAll(m.$1);
      label.addAll(m.$2);
      incl.addAll(m.$3);
    }
    final chipHits = <int>{
      for (var k = 0; k < alternatives.length; k++)
        if (alternatives[k].evaluate((t) => match(t) != null)) k
    };
    order.add(n.code);
    hits[n.code] = TreeHit(code, label, incl, chipHits);
    for (final k in chipHits) {
      counts[k]++;
    }
  }
  return TreeSearchResult(q, order, hits, [for (final a in alternatives) a.label()], counts);
}

/// The way down to [code]: its ancestors, from the root (the class itself left out).
List<String> udcAncestors(UdcIndex index, String code) {
  final out = <String>[];
  var p = index.byCode[code]?.parent;
  while (p != null && index.byCode.containsKey(p) && !out.contains(p)) {
    out.insert(0, p);
    p = index.byCode[p]?.parent;
  }
  return out;
}
