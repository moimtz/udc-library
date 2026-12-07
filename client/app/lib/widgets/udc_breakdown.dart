import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/theme.dart';
import '../core/udc_notation.dart';
import '../core/udc_syntax.dart';
import 'udc_info_dialog.dart';

/// Breakdown of a UDC number, one line per part, with its meaning taken from the tree (core/udc_notation.dart):
///
///     004.8           Artificial intelligence
///     :               Simple relation
///     821.134.2(720)  Spanish literature in Mexico        (a pre-composed class: one line)
///     517.2           Differential calculus
///     /.3             Integral calculus                   (the end of a range: 517.3)
///
/// A meaning in grey italics belongs to a broader class (the number is more detailed than the tree, as UDC allows).
/// A part that is not a real class is marked: red with (!) when it is not valid notation (5.1888888), amber with
/// /!\ when it is well written but not in the tables (517.99) or cancelled. Tapping a part opens its class
/// information. Several numbers separated by ' ; ' are shown one after another.
class UdcBreakdown extends StatelessWidget {
  final String udc;
  final bool compact;
  const UdcBreakdown(this.udc, {super.key, this.compact = false});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    s.ensureCancelledIndex(); // once, in the background: cancelled notations are told apart when it arrives
    final cs = Theme.of(context).colorScheme;
    final warn = paletteOf(context).warning;
    final numbers = splitUdcNumbers(udc);
    const size = kFsSmall;
    const codeStyle = TextStyle(fontFamily: 'monospace', fontSize: size, fontWeight: FontWeight.w700);
    final explained = [for (final n in numbers) explainUdc(s.udc, n, s.udcLang, cancelled: s.udcCancelled)];
    // the column of the codes is as wide as the longest code plus one space (never narrower than the usual
    // width), so every meaning starts at the same place and a long code pushes the whole column, not its text
    final base = DefaultTextStyle.of(context).style.merge(codeStyle);
    double w(String t) => (TextPainter(
            text: TextSpan(text: t, style: base),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context))
          ..layout())
        .width;
    var codeWidth = compact ? 72.0 : 84.0;
    final space = w(' ');
    for (final list in explained) {
      for (final m in list) {
        final need = w(m.shown) + space;
        if (need > codeWidth) codeWidth = need.ceilToDouble();
      }
    }
    final rows = <Widget>[];
    for (var k = 0; k < numbers.length; k++) {
      if (k > 0) rows.add(Divider(height: compact ? 8 : 12, color: cs.outlineVariant.withValues(alpha: 0.5)));
      for (final m in explained[k]) {
        final sign = m.isSign;
        final marked = m.isError || m.isWarning;
        final mark = m.isError ? cs.error : warn;
        final muted = sign || !m.exact;
        final cancelled = m.status == UdcStatus.cancelled; // the whole line slanted, the number struck through
        final label = Text(
          m.cancelledLabel.isNotEmpty ? m.cancelledLabel : m.label,
          maxLines: compact ? 1 : 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: size,
            color: muted ? cs.onSurfaceVariant : cs.onSurface,
            fontStyle: muted ? FontStyle.italic : null,
          ),
        );
        // what the tooltip tells: the problem, the broader class, the range
        final tip = [
          m.message(s.udc, s.udcLang) ??
              (m.status == UdcStatus.broader && m.code.isNotEmpty
                  ? tr('Meaning of the broader class {c}', {'c': m.code})
                  : null),
          if (m.range != null) tr('Range: {r}', {'r': m.range!}),
          if (m.part.args['with'] != null)
            tr('Combined with {c} {l}', {'c': m.code, 'l': s.udc.byCode[m.code]?.label(s.udcLang) ?? ''}).trim(),
        ].whereType<String>().join('\n');
        final codeColor = marked ? mark : (sign ? cs.tertiary : cs.primary);
        // a range: the classes it goes through, in faint grey, before its end (592/599: 593 ... 598)
        if (m.part.rangeFrom != null && m.code.isNotEmpty) {
          final between = udcRangeBetween(s.udc, m.part.rangeFrom!, m.code);
          for (final n in between.take(_maxRangeRows)) {
            rows.add(_faintRow(context, n.displayCode, n.label(s.udcLang), codeWidth, compact,
                onTap: () => showUdcInfo(context, n.code)));
          }
          if (between.length > _maxRangeRows) {
            rows.add(_faintRow(context, '', tr('... and {n} more', {'n': between.length - _maxRangeRows}), codeWidth,
                compact));
          }
        }
        rows.add(InkWell(
          onTap: m.code.isEmpty ? null : () => showUdcInfo(context, m.code, note: m.range),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: compact ? 0.5 : 1.5),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: codeWidth,
                child: Text(m.shown,
                    maxLines: 1,
                    softWrap: false,
                    style: codeStyle.copyWith(
                        color: codeColor,
                        fontStyle: cancelled ? FontStyle.italic : null,
                        decoration: cancelled ? TextDecoration.lineThrough : null)),
              ),
              if (marked)
                Padding(
                  padding: const EdgeInsets.only(right: 4, top: 1),
                  child: Icon(m.isError ? Icons.error_outline : Icons.warning_amber, size: size + 1, color: mark),
                ),
              Expanded(child: tip.isEmpty ? label : Tooltip(message: tip, child: label)),
            ]),
          ),
        ));
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: rows);
  }

  static const _maxRangeRows = 20;

  /// A class a range goes through: code and name in faint grey.
  Widget _faintRow(BuildContext context, String code, String label, double codeWidth, bool compact,
      {VoidCallback? onTap}) {
    final faint = Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: kFaintAlpha);
    final style = TextStyle(fontSize: kFsSmall, color: faint);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: compact ? 0.5 : 1.5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: codeWidth,
            child: Text(code,
                maxLines: 1,
                softWrap: false,
                style: style.copyWith(fontFamily: 'monospace', fontWeight: FontWeight.w700)),
          ),
          Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
        ]),
      ),
    );
  }
}

/// The classes of the tree strictly between the start and the end of a range, in tree order: the siblings of
/// [to] after [from] (592/599 -> 593 ... 598). Empty when they are not siblings.
List<UdcNode> udcRangeBetween(UdcIndex index, String from, String to) {
  final a = index.byCode[from], b = index.byCode[to];
  if (a == null || b == null || a.parent != b.parent) return const [];
  final kids = index.children[index.byCode.containsKey(b.parent) ? b.parent : null] ?? const <UdcNode>[];
  final i = kids.indexOf(a), j = kids.indexOf(b);
  if (i < 0 || j <= i + 1) return const [];
  return kids.sublist(i + 1, j);
}

/// The numbers of a UDC field ('53 ; 62' -> ['53', '62']).
List<String> splitUdcNumbers(String udc) =>
    [for (final n in udc.split(RegExp(r'\s;\s|;'))) if (n.trim().isNotEmpty) n.trim()];

/// What is wrong with a UDC box, under it, one line each: errors first (red, (!)), then warnings (amber, /!\).
/// A syntax error is shown alone: the parts of a badly written number are not reliable. Nothing when all is
/// fine. [syntax]: false when the box shows its syntax error itself (the item form's errorText).
class UdcMessages extends StatelessWidget {
  final TextEditingController controller;
  final bool syntax;
  const UdcMessages(this.controller, {super.key, this.syntax = true});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, v, _) {
        final lines = udcMessages(s, v.text, syntax: syntax);
        if (lines.isEmpty) return const SizedBox.shrink();
        final cs = Theme.of(context).colorScheme;
        final warn = paletteOf(context).warning;
        return Padding(
          padding: const EdgeInsets.only(top: 3, left: 2),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            for (final (error, text) in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 1),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1, right: 4),
                    child: Icon(error ? Icons.error_outline : Icons.warning_amber,
                        size: kFsTiny + 2, color: error ? cs.error : warn),
                  ),
                  Expanded(
                    child: Text(text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: kFsTiny, color: error ? cs.error : warn)),
                  ),
                ]),
              ),
          ]),
        );
      },
    );
  }
}

/// The lines of [UdcMessages]: (is an error, text), errors first.
List<(bool, String)> udcMessages(AppState s, String text, {bool syntax = true}) {
  final bad = checkUdcList(text);
  if (bad != null) return syntax ? [(true, bad.text)] : const [];
  final errors = <String>[], warnings = <String>[];
  for (final n in splitUdcNumbers(text)) {
    for (final m in explainUdc(s.udc, n, s.udcLang, cancelled: s.udcCancelled)) {
      final msg = m.message(s.udc, s.udcLang);
      if (msg == null) continue;
      (m.isError ? errors : warnings).add(msg);
    }
  }
  return [for (final e in errors) (true, e), for (final w in warnings) (false, w)];
}
