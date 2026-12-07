import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/theme.dart';
import '../core/tree_search.dart';
import '../core/udc_notation.dart';
import 'udc_info_dialog.dart';

/// Scrollable UDC tree with guide lines (├ └ │). Used by the main screen and by the Number builder.
///
/// Look: row height [kTreeRowHeight], indentation [kTreeIndent] and colours in core/theme.dart.
///
/// A search (Number builder, core/tree_search.dart) never hides classes: [hits] are painted with the highlight
/// colour, the [current] one stronger, those in [dim] paler; [query] also lists the cancelled notations that match,
/// after the classes. [scoped]: classes the search is limited to (a funnel on the row).
class UdcTreeView extends StatelessWidget {
  final UdcIndex index;
  final Set<String> expanded;
  final String? selected;
  final String lang;
  final bool showUnclassified; // the "Unclassified" row at the end (main screen only)
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onToggle;
  final ScrollController? controller;
  final Map<String, TreeHit> hits;
  final String? current;
  final Set<String> dim;
  final Set<String> scoped;
  final ParsedQuery? query;

  /// Choosing classes for the funnel: every class can be clicked (groups such as (4/9) too), and a click does not
  /// open it.
  final bool picking;

  const UdcTreeView({
    super.key,
    required this.index,
    required this.expanded,
    required this.selected,
    required this.lang,
    required this.onSelect,
    required this.onToggle,
    this.showUnclassified = true,
    this.controller,
    this.hits = const {},
    this.current,
    this.dim = const {},
    this.scoped = const {},
    this.query,
    this.picking = false,
  });

  @override
  Widget build(BuildContext context) {
    final rows = index.rows(expanded, lang: lang);
    final searching = query != null && !query!.isEmpty;
    final unclassifiedRow = showUnclassified && !searching;
    final cancelled = _cancelledMatches(context);
    final extra = cancelled.isEmpty ? 0 : cancelled.length + 1; // section header + rows, after the classes
    final total = rows.length + (unclassifiedRow ? 1 : 0) + extra;
    if (index.isEmpty) {
      return Center(child: Text(tr('The UDC tree is empty.')));
    }
    if (total == 0) {
      return Center(child: Text(tr('No class matches this text.')));
    }
    var maxDepth = 1;
    for (final r in rows) {
      if (r.depth > maxDepth) maxDepth = r.depth;
    }
    return LayoutBuilder(builder: (context, c) {
      // deep branches in a narrow pane: the indentation shrinks so the names stay readable
      final indent = ((c.maxWidth * 0.45) / maxDepth).clamp(6.0, kTreeIndent).toDouble();
      return ListView.builder(
        controller: controller,
        itemCount: total,
        itemExtent: kTreeRowHeight,
        itemBuilder: (context, i) {
          if (i >= total - extra) {
            final k = i - (total - extra);
            if (k == 0) return const _CancelledHeader();
            final e = cancelled[k - 1];
            return _CancelledRow(e, onTap: () => showCancelledInfo(context, e.code));
          }
          if (unclassifiedRow && i == rows.length) {
            return _Row(
              row: null,
              indent: indent,
              code: '',
              label: tr('Unclassified'),
              muted: true,
              selected: selected == 'none',
              onTap: () => onSelect('none'),
            );
          }
          final r = rows[i];
          final n = r.node;
          // groups such as "+, /" (Table 1a), "(1/9)" or "=..." gather classes but are not classes themselves
          final group = !n.isHeading && !n.isInfo && isUdcGroup(n.code);
          final open = expanded.contains(n.code);
          return _Row(
            row: r,
            indent: indent,
            open: open,
            code: n.displayCode,
            label: n.label(lang),
            including: n.includingIn(lang),
            hit: hits[n.code],
            current: current == n.code,
            dim: dim.contains(n.code),
            scoped: scoped.contains(n.code),
            selected: selected == n.code,
            heading: n.isHeading || n.isInfo,
            onToggle: () => onToggle(n.code),
            // headings and informative nodes are not classes: they cannot be selected
            onInfo: n.hasInfo ? () => showUdcInfo(context, n.code, highlight: query) : null,
            onTap: () {
              if (picking && !n.isInfo && !n.isHeading) {
                onSelect(n.code);
              } else if (n.isInfo) {
                showUdcInfo(context, n.code, highlight: query);
              } else if (n.isHeading || group) {
                // a collection of subdivisions (52-1/-8) or a heading: a click opens or closes it
                if (r.hasChildren) onToggle(n.code);
              } else {
                onSelect(n.code); // a class: chosen, not opened (only its [+] opens it)
              }
            },
          );
        },
      );
    });
  }

  static const _maxCancelled = 50;

  /// Cancelled notations (not in the current tree) matching the search: a term at the start of the notation, or in
  /// the old label (terms of 3 characters or more). They are listed after the classes, greyed out.
  List<CancelledEntry> _cancelledMatches(BuildContext context) {
    final q = query;
    if (q == null || q.isEmpty) return const [];
    final terms = q.terms();
    final s = context.watch<AppState>();
    s.ensureCancelledIndex();
    final all = s.cancelledIndex;
    if (all == null) return const [];
    final out = <CancelledEntry>[];
    for (final e in all) {
      final code = foldText(e.code), label = foldText(e.label);
      if (terms.any((t) =>
          t.regExp.matchAsPrefix(code) != null || (t.text.length >= 3 && t.regExp.hasMatch(label)))) {
        out.add(e);
        if (out.length == _maxCancelled) break;
      }
    }
    return out;
  }
}

class _CancelledHeader extends StatelessWidget {
  const _CancelledHeader();

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 0),
      child: Text(tr('Cancelled notations (no longer in the UDC)'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w700, color: cs.onSurfaceVariant)),
    );
  }
}

/// "568  [2011] Sauropsida (fossil)...  -> 56; 598", greyed out.
class _CancelledRow extends StatelessWidget {
  final CancelledEntry e;
  final VoidCallback onTap;
  const _CancelledRow(this.e, {required this.onTap});

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(left: 24, right: 8),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                  text: '${e.code}  ',
                  style: TextStyle(fontWeight: FontWeight.w600, decoration: TextDecoration.lineThrough)),
              TextSpan(text: '[${e.year ?? '?'}] ${e.label}'),
              if (e.replacedBy.isNotEmpty) TextSpan(text: '  →  ${e.replacedBy.join('; ')}'),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: muted, fontSize: kTreeFontSize, fontStyle: FontStyle.italic),
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final TreeRow? row; // null = the "Unclassified" row
  final double indent;
  final bool open;
  final String code;
  final String label;
  final String including; // "Including ..." text, shown after a square as in UDC Online
  final TreeHit? hit; // a search match: painted
  final bool current; // the match the search is on: painted stronger
  final bool dim; // a match of another term (a chip is chosen): painted paler
  final bool scoped; // the search is limited to this class (funnel)
  final bool selected;
  final bool heading;
  final bool muted;
  final VoidCallback onTap;
  final VoidCallback? onToggle;
  final VoidCallback? onInfo; // shows the information window (notes, examples)

  const _Row({
    required this.row,
    required this.indent,
    this.open = false,
    required this.code,
    required this.label,
    this.including = '',
    this.hit,
    this.current = false,
    this.dim = false,
    this.scoped = false,
    required this.selected,
    this.heading = false,
    this.muted = false,
    required this.onTap,
    this.onToggle,
    this.onInfo,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final r = row;
    final depth = r?.depth ?? 0;
    final faint = cs.onSurfaceVariant.withValues(alpha: kFaintAlpha);
    // informative texts inside the tree (headings, informative nodes, "Including"): grey as the pane headers
    final info = cs.onSurfaceVariant.withValues(alpha: 0.6);
    final chevron = r?.hasChildren ?? false;
    final phone = MediaQuery.sizeOf(context).width < kWideLayout;

    // a search match: the highlight colour, stronger on the current one, paler on another chip's
    final pal = paletteOf(context);
    final hlColor = current
        ? Color.lerp(pal.highlight, pal.warning, 0.6)!
        : (dim ? pal.highlight.withValues(alpha: 0.35) : pal.highlight);
    final h = hit;
    final codeStyle = TextStyle(fontWeight: FontWeight.w600, color: heading ? info : cs.primary);
    final rowStyle = TextStyle(
      fontSize: kTreeFontSize,
      fontStyle: muted ? FontStyle.italic : null,
      color: muted ? faint : (heading ? info : null),
      fontWeight: heading ? FontWeight.w600 : null,
      letterSpacing: heading ? 0.3 : null,
    );
    // the row: code, name and "Including" note, with the matches of [lh] / [ih] painted
    Widget textOf(String label, List<List<int>>? lh, String including, List<List<int>>? ih) => Text.rich(
      TextSpan(children: [
        if (scoped)
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Icon(Icons.filter_alt, size: 12, color: cs.primary),
            ),
          ),
        if (code.isNotEmpty) ...[
          ..._marked(code, h?.code, codeStyle, hlColor, pal.text),
          TextSpan(text: '  ', style: codeStyle),
        ],
        if (lh == null || lh.isEmpty) ..._labelSpans(label, cs) else ..._marked(label, lh, null, hlColor, pal.text),
        if (including.isNotEmpty) ...[
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 5),
              // only the note matched: the square takes the highlight colour
              child: Icon(h != null && h.noteOnly ? Icons.square : Icons.crop_square,
                  size: 10, color: h != null && h.noteOnly ? hlColor : info),
            ),
          ),
          ..._marked(including, ih, TextStyle(color: info), hlColor, pal.text),
        ],
      ]),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: rowStyle,
    );

    // The current match never hides behind the "...": when it falls beyond the room of the row, the row shows the
    // name as usual until almost the end, then "…" and the word found, right before the (i):
    //     341.67  Disarmament. Permanent, durable peace. Limitation of… chemical
    // A match in the "Including" note: the name until almost the end, the square, "…" and the word. The tooltip
    // keeps the whole text.
    Widget textFor(double room) {
      final normal = textOf(label, h?.label, including, h?.including);
      if (!current || h == null || (h.label.isEmpty && h.including.isEmpty)) return normal;
      final base = DefaultTextStyle.of(context).style.merge(rowStyle);
      final scaler = MediaQuery.textScalerOf(context);
      double w(String t, [TextStyle? st]) => (TextPainter(
              text: TextSpan(text: t, style: st == null ? base : base.merge(st)),
              textDirection: TextDirection.ltr,
              textScaler: scaler)
            ..layout())
          .width;
      final before = (scoped ? 16 : 0) + (code.isEmpty ? 0 : w('$code  ', codeStyle));
      List<int> first(List<List<int>> spans) => ([...spans]..sort((a, b) => a[0].compareTo(b[0]))).first;
      final inLabel = h.label.isNotEmpty;
      final m = first(inLabel ? h.label : h.including);
      final source = inLabel ? label : including;
      final fits = inLabel
          ? before + w(label.substring(0, m[1])) <= room
          : before + w(label) + 20 + w(including.substring(0, m[1])) <= room;
      if (fits) return normal;
      final word = source.substring(m[0], _wordEnd(source, m[1]));
      // the room left for the name: the row minus the code, the word and its "… " (and the square of a note)
      final tail = w('… $word') + (inLabel ? 0 : 20 + w('…')) + 6;
      final prefix = _fitting(label, room - before - tail, w);
      if (inLabel) {
        final shown = '$prefix… $word';
        return textOf(shown, [
          [prefix.length + 2, prefix.length + 2 + (m[1] - m[0])]
        ], '', null);
      }
      return textOf('$prefix…', null, '… $word', [
        [2, 2 + (m[1] - m[0])]
      ]);
    }

    // full name on hover (long press on a phone), for names cut by a narrow pane
    final tip = [
      if (code.isNotEmpty) code,
      label,
      if (including.isNotEmpty) '\n${tr('Including')}: $including',
    ].join('  ');

    return Material(
      color: selected ? cs.secondaryContainer : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Row(children: [
          SizedBox(
            width: 4 + indent * depth + 22,
            child: Stack(fit: StackFit.expand, children: [
              CustomPaint(painter: r == null ? null : _GuidePainter(r, indent, open, cs.outlineVariant)),
              if (chevron)
                // the touch area of the [+] is wider than the box on a phone (kPhoneToggleWidth), so a finger
                // that misses the box by a little still opens it instead of choosing the class
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: phone ? kPhoneToggleWidth : 22,
                  child: InkResponse(
                    onTap: onToggle,
                    radius: phone ? 20 : 12,
                    containedInkWell: phone,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 11 - _box / 2),
                        child: _ToggleBox(open: open),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: LayoutBuilder(
              builder: (context, c) => Tooltip(message: tip, preferBelow: false, child: textFor(c.maxWidth)),
            ),
          ),
          if (onInfo != null)
            SmallIconButton(
              icon: Icons.info_outline,
              tooltip: tr('Class information'),
              color: cs.primary.withValues(alpha: kFaintAlpha),
              onPressed: onInfo,
            ),
          // room for the scroll bar, so the (i) never sits under it (on a phone the bar is thin and hides itself)
          SizedBox(width: phone ? 2 : kScrollbarGap),
        ]),
      ),
    );
  }
}

/// "Table 1a - Connecting symbols" -> "Table 1a" in light translucent grey bold, a space, then the name.
final _tableRe = RegExp(
    r'^((?:Table|Tabla|Tableau|Tabelle|Tabella|Tabela|Tabel|Tabulka|Tablica|Taulukko)\s+\d+[a-z]?)\s*[-–—]\s*',
    caseSensitive: false);

/// The end of the word that ends at or after [end] (the whole word around a match: "chemi" -> "chemical").
int _wordEnd(String text, int end) {
  var e = end;
  while (e < text.length && _wordChar.hasMatch(text[e])) {
    e++;
  }
  return e;
}

final _wordChar = RegExp(r'[\p{L}\p{N}_]', unicode: true);

/// The longest start of [text] (cut at a word, no trailing spaces or commas) that is at most [room] wide.
String _fitting(String text, double room, double Function(String) width) {
  if (room <= 0) return '';
  var lo = 0, hi = text.length;
  while (lo < hi) {
    final mid = (lo + hi + 1) ~/ 2;
    if (width(text.substring(0, mid)) <= room) {
      lo = mid;
    } else {
      hi = mid - 1;
    }
  }
  if (lo == text.length) return text;
  final space = text.lastIndexOf(' ', lo);
  final cut = space > lo ~/ 2 ? space : lo; // at a word when it does not lose too much
  return text.substring(0, cut).replaceAll(RegExp(r'[\s,;:.]+$'), '');
}

/// [text] with the [spans] of a search match on a [bg] background.
List<InlineSpan> _marked(String text, List<List<int>>? spans, TextStyle? style, Color bg, Color fg) {
  if (spans == null || spans.isEmpty) return [TextSpan(text: text, style: style)];
  final hl = (style ?? const TextStyle()).copyWith(backgroundColor: bg, color: fg);
  final sorted = [...spans]..sort((a, b) => a[0].compareTo(b[0]));
  final out = <InlineSpan>[];
  var pos = 0;
  for (final s in sorted) {
    final a = s[0].clamp(0, text.length), b = s[1].clamp(0, text.length);
    if (a < pos || b <= a) continue;
    if (a > pos) out.add(TextSpan(text: text.substring(pos, a), style: style));
    out.add(TextSpan(text: text.substring(a, b), style: hl));
    pos = b;
  }
  if (pos < text.length) out.add(TextSpan(text: text.substring(pos), style: style));
  return out;
}

List<InlineSpan> _labelSpans(String label, ColorScheme cs) {
  final m = _tableRe.firstMatch(label);
  if (m == null) return [TextSpan(text: label)];
  return [
    TextSpan(
        text: m.group(1),
        style: TextStyle(fontWeight: FontWeight.w700, color: cs.onSurfaceVariant.withValues(alpha: kTableAlpha))),
    const TextSpan(text: '  '), // two spaces where the dash was
    TextSpan(text: label.substring(m.end)),
  ];
}

/// Side of the [+] / [-] box of a class with subdivisions.
const _box = 11.0;

/// [+] closed, [-] open: a small framed square, as in classic file trees.
class _ToggleBox extends StatelessWidget {
  final bool open;
  const _ToggleBox({required this.open});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Tooltip(
      message: open ? tr('Collapse') : tr('Expand'),
      child: Container(
        width: _box,
        height: _box,
        decoration: BoxDecoration(
          color: cs.surface,
          border: Border.all(color: cs.onSurfaceVariant.withValues(alpha: 0.75)),
          borderRadius: BorderRadius.circular(2),
        ),
        child: CustomPaint(painter: _SignPainter(open, cs.onSurface)),
      ),
    );
  }
}

class _SignPainter extends CustomPainter {
  final bool open;
  final Color color;
  _SignPainter(this.open, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1.2;
    final c = size.center(Offset.zero);
    const arm = 2.6;
    canvas.drawLine(c.translate(-arm, 0), c.translate(arm, 0), p);
    if (!open) canvas.drawLine(c.translate(0, -arm), c.translate(0, arm), p);
  }

  @override
  bool shouldRepaint(_SignPainter old) => old.open != open || old.color != color;
}

/// Draws the guide lines: | for the ancestors that continue below, the elbow (|- or L) that joins the row to
/// its parent, and the line going down from an open box to its first subdivision.
class _GuidePainter extends CustomPainter {
  final TreeRow row;
  final double indent;
  final bool open;
  final Color color;
  _GuidePainter(this.row, this.indent, this.open, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = color
      ..strokeWidth = 1;
    final midY = size.height / 2;
    double c(int level) => 4 + indent * level + 11; // centre of the box of a row at this depth
    final d = row.depth;
    for (var i = 1; i < d; i++) {
      if (i < row.continues.length && row.continues[i]) {
        canvas.drawLine(Offset(c(i - 1), 0), Offset(c(i - 1), size.height), p);
      }
    }
    if (d > 0) {
      final px = c(d - 1);
      canvas.drawLine(Offset(px, 0), Offset(px, row.isLast ? midY : size.height), p);
      final end = row.hasChildren ? c(d) - _box / 2 : c(d) + 3;
      canvas.drawLine(Offset(px, midY), Offset(end, midY), p);
    }
    if (row.hasChildren && open) {
      canvas.drawLine(Offset(c(d), midY + _box / 2), Offset(c(d), size.height), p);
    }
  }

  @override
  bool shouldRepaint(_GuidePainter old) =>
      old.row != row || old.indent != indent || old.open != open || old.color != color;
}
