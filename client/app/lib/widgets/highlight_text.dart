import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/theme.dart';

/// Text with search matches painted in a highlight colour.
class HighlightText extends StatelessWidget {
  final String text;
  final Spans? spans;
  final TextStyle? style;
  final int? maxLines;

  const HighlightText(this.text, {super.key, this.spans, this.style, this.maxLines});

  @override
  Widget build(BuildContext context) {
    final base = style ?? DefaultTextStyle.of(context).style;
    final list = spans;
    if (list == null || list.isEmpty) {
      return Text(text, style: base, maxLines: maxLines, overflow: maxLines == null ? null : TextOverflow.ellipsis);
    }
    final p = paletteOf(context); // colour of the current palette (theme.dart)
    final hl = base.copyWith(backgroundColor: p.highlight, color: p.text);
    final sorted = [...list]..sort((a, b) => a[0].compareTo(b[0]));
    final children = <TextSpan>[];
    var pos = 0;
    for (final s in sorted) {
      final start = s[0].clamp(0, text.length);
      final end = s[1].clamp(0, text.length);
      if (start < pos || end <= start) continue;
      if (start > pos) children.add(TextSpan(text: text.substring(pos, start)));
      children.add(TextSpan(text: text.substring(start, end), style: hl));
      pos = end;
    }
    if (pos < text.length) children.add(TextSpan(text: text.substring(pos)));
    return Text.rich(TextSpan(style: base, children: children),
        maxLines: maxLines, overflow: maxLines == null ? TextOverflow.clip : TextOverflow.ellipsis);
  }
}

/// The terms of a search, for the texts below it (the class window opened from a search in the tree): any
/// [markedSpans] painted inside it shows them with the highlight colour.
class SearchMarks extends InheritedWidget {
  final List<RegExp> patterns; // for folded text (core/query.dart: QueryTerm.wordRegExp)
  const SearchMarks({super.key, required this.patterns, required super.child});

  static List<RegExp> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SearchMarks>()?.patterns ?? const [];

  @override
  bool updateShouldNotify(SearchMarks old) => old.patterns != patterns;
}

/// [text] as spans, with the matches of the [SearchMarks] above painted (accents and capitals do not matter).
List<InlineSpan> markedSpans(BuildContext context, String text, {TextStyle? style}) {
  final patterns = SearchMarks.of(context);
  if (patterns.isEmpty || text.isEmpty) return [TextSpan(text: text, style: style)];
  final folded = foldText(text);
  final hits = <List<int>>[
    for (final p in patterns)
      for (final m in p.allMatches(folded))
        if (m.end > m.start) [m.start, m.end]
  ]..sort((a, b) => a[0].compareTo(b[0]));
  if (hits.isEmpty) return [TextSpan(text: text, style: style)];
  final pal = paletteOf(context);
  final hl = (style ?? const TextStyle()).copyWith(backgroundColor: pal.highlight, color: pal.text);
  final out = <InlineSpan>[];
  var pos = 0;
  for (final h in hits) {
    if (h[1] <= pos) continue;
    final a = h[0] < pos ? pos : h[0];
    if (a > pos) out.add(TextSpan(text: text.substring(pos, a), style: style));
    out.add(TextSpan(text: text.substring(a, h[1]), style: hl));
    pos = h[1];
  }
  if (pos < text.length) out.add(TextSpan(text: text.substring(pos), style: style));
  return out;
}
