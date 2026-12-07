import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'highlight_text.dart';

/// Long UDC notes made readable: the text is split where the note enumerates ("A. ...", "(a) ...", "1. ..."),
/// "Examples:" / "e.g." are emphasised, UDC notations and signs are shown as code (and open their class when
/// [onCode] says it exists) and "Table 1e" opens its table. Used by the windows of the app (class information,
/// the checks of the item form).

// notations inside running text: 62-1/-9  .01/.09  `0/`9  (410)  =112.2  "18"  329.17`23`12  547.426.24`171
final _notationRe = RegExp(r'''(?<![\w])(?:\([0-9=][^()\s]*\)|"[0-9][0-9./]*"|=[0-9][0-9.]*|[-.`'][0-9][0-9.]*(?:/[-.`']?[0-9][0-9.]*)?|[0-9]{1,3}(?:\.[0-9]+)*(?:[-`'.:+/][0-9][0-9.]*)*)(?![\w])''');
final _emphRe = RegExp(r'\b(Examples?:|e\.g\.|Ejemplos?:|p\. ?ej\.|Note:|Nota:|AN:|SN:)');

// signs and groups of tables written alone in the text: "the plus sign (+)", "Square brackets [ ]", "(=...)"
final _signRe = RegExp(r'''(?<=^|[\s(])(\[ \]|\[\]|::|A/Z|"\.\.\."|=\.\.\.|-0\.\.\.|[+/:*])(?=$|[\s),.;])''');

// "Table 1e", "Tabla 1e"
final _tableRe = RegExp(r'\b(?:Tables?|Tablas?) (1[a-k])\b');

/// The code in the tree of a sign, a group or a table as the texts write them.
const _treeCodes = {
  '[ ]': '[]', '( )': '(1/9)', '" "': '"..."', '=': '=...', //
  '1a': '+, /', '1b': ':, ::, []', '1c': '=...', '1d': '(0...)', '1e': '(1/9)', '1f': '(=...)', '1g': '"..."',
  '1h': '*, A/Z', '1k': '-0...',
};

/// The code of the tree for [shown] (a notation, a sign or a table as written in a text).
String udcTreeCode(String shown) => _treeCodes[shown] ?? shown.replaceAll("'", '`');

/// One paragraph (or bullet) of a note.
class _Piece {
  final String marker; // 'A.', '(a)', '' for plain text
  final String text;
  _Piece(this.marker, this.text);
}

List<_Piece> _split(String text) {
  final out = <_Piece>[];
  // a new block starts at "A. ", "B. "... or "(a) ", "(b) "... preceded by the start or a sentence end
  final re = RegExp(r'(?:^|(?<=[.;:]\s))(\([a-z]\)|[A-H]\.|\d\))\s');
  var last = 0;
  var marker = '';
  for (final m in re.allMatches(text)) {
    final before = text.substring(last, m.start).trim();
    if (before.isNotEmpty) out.add(_Piece(marker, before));
    marker = m.group(1)!;
    last = m.end;
  }
  final rest = text.substring(last).trim();
  if (rest.isNotEmpty) out.add(_Piece(marker, rest));
  return out;
}

class RichNote extends StatelessWidget {
  final String text;

  /// Tapping a notation; return false when the class is not in the tree (it is then painted but not tappable).
  final bool Function(String code)? exists;
  final void Function(String code)? onCode;
  const RichNote(this.text, {super.key, this.exists, this.onCode});

  @override
  Widget build(BuildContext context) {
    final pieces = _split(text);
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final p in pieces)
        Padding(
          padding: EdgeInsets.only(bottom: 8, left: p.marker.isEmpty ? 0 : 4),
          child: p.marker.isEmpty
              ? richLine(context, p.text, exists: exists, onCode: onCode)
              : Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Container(
                    margin: const EdgeInsets.only(right: 8, top: 1),
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: cs.primaryContainer,
                      borderRadius: BorderRadius.circular(kRadius),
                    ),
                    child: Text(p.marker,
                        style: TextStyle(
                            fontSize: kInfoFontSize - 1, fontWeight: FontWeight.w700, color: cs.onPrimaryContainer)),
                  ),
                  Expanded(child: richLine(context, p.text, exists: exists, onCode: onCode)),
                ]),
        ),
    ]);
  }
}

/// A line of text with notations painted, `code` in back-quotes shown as code, and **bold**.
Widget richLine(BuildContext context, String text,
    {bool Function(String code)? exists, void Function(String code)? onCode, TextStyle? style}) {
  final cs = Theme.of(context).colorScheme;
  final base = style ?? const TextStyle(fontSize: kInfoFontSize, height: 1.4);
  final spans = <InlineSpan>[];
  final marked = RegExp(r'\*\*([^*]+)\*\*|«([^»]+)»');
  var pos = 0;

  void plain(String t) {
    var p = 0;
    final hits = <(int, int, String)>[];
    void add(int a, int b, String kind) {
      if (!hits.any((h) => a < h.$2 && b > h.$1)) hits.add((a, b, kind));
    }
    for (final m in _notationRe.allMatches(t)) {
      add(m.start, m.end, 'code');
    }
    for (final m in _signRe.allMatches(t)) {
      add(m.start, m.end, 'code');
    }
    for (final m in _tableRe.allMatches(t)) {
      add(m.start, m.end, 'table');
    }
    for (final m in _emphRe.allMatches(t)) {
      add(m.start, m.end, 'emph');
    }
    hits.sort((a, b) => a.$1.compareTo(b.$1));
    for (final h in hits) {
      if (h.$1 < p) continue;
      if (h.$1 > p) spans.addAll(markedSpans(context, t.substring(p, h.$1)));
      final s = t.substring(h.$1, h.$2);
      if (h.$3 == 'emph') {
        spans.addAll(markedSpans(context, s,
            style: const TextStyle(fontWeight: FontWeight.w700, fontStyle: FontStyle.italic)));
      } else if (h.$3 == 'table') {
        final code = udcTreeCode(_tableRe.firstMatch(s)!.group(1)!);
        spans.add(_link(context, s, onCode != null && (exists?.call(code) ?? false) ? () => onCode(code) : null));
      } else {
        spans.add(_code(context, s, exists, onCode));
      }
      p = h.$2;
    }
    if (p < t.length) spans.addAll(markedSpans(context, t.substring(p)));
  }

  for (final m in marked.allMatches(text)) {
    if (m.start > pos) plain(text.substring(pos, m.start));
    if (m.group(1) != null) {
      spans.addAll(markedSpans(context, m.group(1)!, style: const TextStyle(fontWeight: FontWeight.w700)));
    } else {
      spans.add(_code(context, m.group(2)!, exists, onCode, chip: true));
    }
    pos = m.end;
  }
  if (pos < text.length) plain(text.substring(pos));
  return Text.rich(TextSpan(style: base.copyWith(color: base.color ?? cs.onSurface), children: spans));
}

InlineSpan _code(BuildContext context, String code, bool Function(String)? exists, void Function(String)? onCode,
    {bool chip = false}) {
  final tree = udcTreeCode(code);
  final tappable = onCode != null && (exists?.call(tree) ?? false);
  return WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: InlineCode(code, onTap: tappable ? () => onCode(tree) : null),
  );
}

/// A link inside a text ("Table 1e"): underlined, in the colour of links. Plain text when [onTap] is null.
InlineSpan _link(BuildContext context, String text, VoidCallback? onTap) {
  final cs = Theme.of(context).colorScheme;
  if (onTap == null) return TextSpan(text: text);
  return WidgetSpan(
    alignment: PlaceholderAlignment.baseline,
    baseline: TextBaseline.alphabetic,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Text(text,
            style: TextStyle(
                fontSize: kInfoFontSize,
                height: 1.4,
                color: cs.primary,
                fontWeight: FontWeight.w600,
                decoration: TextDecoration.underline,
                decorationColor: cs.primary.withValues(alpha: 0.5))),
      ),
    ),
  );
}

/// Code inside a text, as in Markdown: monospace on a soft background with a thin frame. When it opens something
/// ([onTap]) it is in the colour of links and underlined; [struck]: a cancelled notation.
class InlineCode extends StatelessWidget {
  final String text;
  final VoidCallback? onTap;
  final bool struck;
  final double fontSize;
  const InlineCode(this.text, {super.key, this.onTap, this.struck = false, this.fontSize = kInfoFontSize - 1});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final decorations = [
      if (onTap != null) TextDecoration.underline,
      if (struck) TextDecoration.lineThrough,
    ];
    final label = Container(
      margin: const EdgeInsets.symmetric(horizontal: 1),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 0.5),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.7)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text,
          style: TextStyle(
            fontFamily: 'monospace',
            fontSize: fontSize,
            height: 1.25,
            fontWeight: FontWeight.w600,
            color: struck ? cs.onSurfaceVariant : (onTap == null ? cs.onSurface : cs.primary),
            decoration: decorations.isEmpty ? null : TextDecoration.combine(decorations),
            decorationColor: onTap == null ? null : cs.primary.withValues(alpha: 0.5),
          )),
    );
    if (onTap == null) return label;
    return MouseRegion(cursor: SystemMouseCursors.click, child: GestureDetector(onTap: onTap, child: label));
  }
}
