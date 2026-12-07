import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/query.dart';
import '../core/theme.dart';
import '../core/tree_search.dart';
import '../core/udc_syntax.dart';
import 'highlight_text.dart';
import 'rich_note.dart' show InlineCode, udcTreeCode;
import 'search_panel.dart' show BoxIconButton, OnBorderLabel, SearchBox, checkUdcSearch;
import 'udc_breakdown.dart';
import 'udc_builder.dart' show MatchWalker, ScopeLabel, TermChip;
import 'udc_info_dialog.dart';
import 'udc_tree_view.dart';

/// The help windows, short guides to look things up:
///   [HelpTopic.library]     searching the library (the search panel)
///   [HelpTopic.treeSearch]  searching the tree (the Number builder)
///   [HelpTopic.udc]         what a UDC number is and how it is built (linked at the foot of the other two)
///
/// The content is in [_en] and [_es] below: a list of blocks
///   _H('Title', id: 'aux')     section title; [id] lets a text link to it
///   _P('Text')                 paragraph
///   _X([examples])             a frame "Example" with examples drawn with the app's own widgets
/// In the texts, `...` is code (what is typed, a key, a button; a UDC notation of the tree, or a sign in the UDC
/// window, opens its class when clicked), **...** is bold and [text](#id) goes to the section [id].
///
/// The examples are computed, not pictures: the matches of a text search ([_TextEx]), of the tree ([_TreeEx]) and
/// the breakdown of a number ([_NumEx]) are those of the app, with the tree it has, in the language chosen. Only
/// the UDC-box examples ([_UdcEx]) are written by hand: that search is done by the server.
enum HelpTopic { library, treeSearch, udc }

Future<void> showHelp(BuildContext context, HelpTopic topic) =>
    showDialog<void>(context: context, builder: (_) => _HelpDialog(topic));

String _title(HelpTopic t) => switch (t) {
      HelpTopic.library => tr('Searching the library'),
      HelpTopic.treeSearch => tr('Searching the tree'),
      HelpTopic.udc => tr('UDC numbers'),
    };

// ------------------------------------------------------------------------------------------------ blocks
sealed class _B {
  const _B();
}

class _H extends _B {
  final String t;
  final String? id;
  const _H(this.t, {this.id});
}

class _P extends _B {
  final String t;
  const _P(this.t);
}

/// One frame "Example" with [examples], one under the other.
class _X extends _B {
  final List<_Ex> examples;
  const _X(this.examples);
}

sealed class _Ex {
  const _Ex();
}

/// The Text box with [query], and how [samples] (titles) come out: found or not, the matches painted.
class _TextEx extends _Ex {
  final String query;
  final bool exact;
  final List<String> samples;
  const _TextEx(this.query, this.samples, {this.exact = false});
}

/// The UDC box with [query], and whether items classed with each number are found (written by hand).
class _UdcEx extends _Ex {
  final String query;
  final bool exact;
  final List<(String, bool)> samples;
  const _UdcEx(this.query, this.samples, {this.exact = false});
}

/// The search of the Number builder with [query]: its box, chips, "x of N" and a few rows of the tree around the
/// match [at] (when it is one; else the first). [scope]: the classes of the funnel.
class _TreeEx extends _Ex {
  final String query;
  final Set<String> scope;
  final String? at;
  const _TreeEx(this.query, {this.scope = const {}, this.at});
}

/// A number in the box of the Number builder, with its warnings and its breakdown.
class _NumEx extends _Ex {
  final String number;
  const _NumEx(this.number);
}

// ------------------------------------------------------------------------------------------------ window
class _HelpDialog extends StatefulWidget {
  final HelpTopic topic;
  const _HelpDialog(this.topic);

  @override
  State<_HelpDialog> createState() => _HelpDialogState();
}

class _HelpDialogState extends State<_HelpDialog> {
  late HelpTopic _topic = widget.topic;
  final _sections = <String, GlobalKey>{}; // the sections a text links to
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _goTo(String id) {
    final c = _sections[id]?.currentContext;
    if (c != null) {
      Scrollable.ensureVisible(c,
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic);
    }
  }

  void _show(HelpTopic t) => setState(() {
        _topic = t;
        _sections.clear();
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final es = uiLang == 'es';
    final blocks = switch (_topic) {
      HelpTopic.library => es ? _esLibrary : _enLibrary,
      HelpTopic.treeSearch => es ? _esTree : _enTree,
      HelpTopic.udc => es ? _esUdc : _enUdc,
    };
    final signs = _topic == HelpTopic.udc;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      clipBehavior: Clip.antiAlias,
      // the colour of the boxes: the examples, on the colour of the search panel, stand out darker
      backgroundColor: cs.surfaceContainerLowest,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 820),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            color: cs.primaryContainer,
            // a tight band: little space above and below the title
            padding: const EdgeInsets.fromLTRB(20, 6, 8, 6),
            child: Row(children: [
              Icon(Icons.menu_book_outlined, size: 20, color: cs.onPrimaryContainer),
              const SizedBox(width: 10),
              Expanded(
                child: Text(_title(_topic),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(color: cs.onPrimaryContainer)),
              ),
              SmallIconButton(
                  tooltip: tr('Close'),
                  icon: Icons.close,
                  color: cs.onPrimaryContainer,
                  onPressed: () => Navigator.pop(context)),
            ]),
          ),
          Flexible(
            child: SelectionArea(
              // a Column, not a ListView: every section is built, so a link can go to any of them
              child: SingleChildScrollView(
                key: ValueKey(_topic),
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(22, 8, 22, 16),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final b in blocks)
                    switch (b) {
                      _H(:final t, :final id) => KeyedSubtree(
                          key: id == null ? null : _sections.putIfAbsent(id, GlobalKey.new),
                          child: _heading(context, t),
                        ),
                      _P(:final t) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _rich(context, t, signs: signs, onSection: _goTo),
                        ),
                      _X(:final examples) => Padding(
                          padding: const EdgeInsets.only(top: 6, bottom: 14),
                          child: _Frame(examples),
                        ),
                    },
                  if (_topic != HelpTopic.udc) _seeAlso(context),
                  if (_topic == HelpTopic.udc)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text('${tr('Source')}: UDC Consortium, “Using UDC: Practical Guide” (udcc.org).',
                          style: TextStyle(fontSize: kFsTiny, color: cs.onSurfaceVariant)),
                    ),
                ]),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _heading(BuildContext context, String t) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Row(children: [
        Container(width: 4, height: 18, color: cs.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(t, style: TextStyle(fontSize: kFsSection + 1, fontWeight: FontWeight.w700, color: cs.primary)),
        ),
      ]),
    );
  }

  /// The link to the UDC window, at the foot of the other two.
  Widget _seeAlso(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 10, children: [
        Text('${tr('See also')}:', style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
        InkWell(
          borderRadius: BorderRadius.circular(kRadius),
          onTap: () => _show(HelpTopic.udc),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(Icons.menu_book_outlined, size: 15, color: cs.primary),
              const SizedBox(width: 5),
              Text(_title(HelpTopic.udc),
                  style: TextStyle(
                      fontSize: kFsSmall,
                      fontWeight: FontWeight.w600,
                      color: cs.primary,
                      decoration: TextDecoration.underline,
                      decorationColor: cs.primary.withValues(alpha: 0.5))),
            ]),
          ),
        ),
      ]),
    );
  }
}

/// [text] with its marks: `code`, **bold** and [text](#id). A `code` that is a notation of the tree opens its
/// class; with [signs], also signs and groups without digits (`+`, `[ ]`, `(0...)`): not in the search windows,
/// where `*` or `-` are not UDC signs.
Widget _rich(BuildContext context, String text, {bool signs = false, void Function(String id)? onSection}) {
  final cs = Theme.of(context).colorScheme;
  final s = context.read<AppState>();
  const base = TextStyle(fontSize: kInfoFontSize, height: 1.45);
  final link = TextStyle(
      color: cs.primary,
      fontWeight: FontWeight.w600,
      decoration: TextDecoration.underline,
      decorationColor: cs.primary.withValues(alpha: 0.5));

  // code and section links inside a piece of text (bold or not)
  List<InlineSpan> marks(String t, {TextStyle? style}) {
    final out = <InlineSpan>[];
    var pos = 0;
    for (final m in RegExp(r'`([^`]+)`|\[([^\]]+)\]\(#(\w+)\)').allMatches(t)) {
      if (m.start > pos) out.add(TextSpan(text: t.substring(pos, m.start), style: style));
      final code = m.group(1);
      if (code != null) {
        final tree = udcTreeCode(code);
        final node = signs || code.contains(RegExp('[0-9]')) ? s.udc.byCode[tree] : null;
        out.add(WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: InlineCode(code, onTap: node == null ? null : () => showUdcInfo(context, node.code)),
        ));
      } else {
        final id = m.group(3)!;
        out.add(WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: () => onSection?.call(id),
              child: Text(m.group(2)!, style: base.merge(link)),
            ),
          ),
        ));
      }
      pos = m.end;
    }
    if (pos < t.length) out.add(TextSpan(text: t.substring(pos), style: style));
    return out;
  }

  final spans = <InlineSpan>[];
  var pos = 0;
  for (final m in RegExp(r'\*\*(.+?)\*\*').allMatches(text)) {
    if (m.start > pos) spans.addAll(marks(text.substring(pos, m.start)));
    spans.addAll(marks(m.group(1)!, style: const TextStyle(fontWeight: FontWeight.w700)));
    pos = m.end;
  }
  if (pos < text.length) spans.addAll(marks(text.substring(pos)));
  return Text.rich(TextSpan(style: base.copyWith(color: cs.onSurface), children: spans));
}

// ------------------------------------------------------------------------------------------------ examples
/// The frame of examples: as wide as the window, darker (the background of the search panel), "Example" on its
/// border. The app's widgets in it show fixed content: nothing reacts to clicks or takes the cursor.
class _Frame extends StatelessWidget {
  final List<_Ex> examples;
  const _Frame(this.examples);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final bg = Theme.of(context).scaffoldBackgroundColor;
    return OnBorderLabel(
      label: examples.length == 1 ? tr('Example') : tr('Examples'),
      focused: false,
      fill: bg,
      child: Container(
        width: double.infinity,
        decoration: BoxDecoration(
          color: bg,
          border: Border.all(color: cs.outlineVariant),
          borderRadius: BorderRadius.circular(kRadius + 2),
        ),
        // the same air above (under the name on the border) and below
        // (a phone leaves room above the first box for the name on its border; a computer does not need it)
        padding: EdgeInsets.fromLTRB(14, _phone(context) ? 16 : 13, 14, 14),
        child: ExcludeFocus(
          child: IgnorePointer(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (var i = 0; i < examples.length; i++) ...[
                if (i > 0) const SizedBox(height: 16),
                switch (examples[i]) {
                  final _TextEx e => _TextShot(e),
                  final _UdcEx e => _UdcShot(e),
                  final _TreeEx e => _TreeShot(e),
                  final _NumEx e => _NumShot(e),
                },
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

bool _phone(BuildContext context) => MediaQuery.sizeOf(context).width < kWideLayout;

/// A search box showing [text], as in the app (its own controller: the example never changes). Its name
/// ([label]) goes on its border on a phone and on its left on a computer, as in the search panel.
class _Box extends StatefulWidget {
  final String text;
  final String? label;
  final bool udc;
  final bool exact;
  final UdcSyntaxError? Function(String text)? validator;
  final List<Widget> trailing;
  const _Box(this.text, {this.label, this.udc = false, this.exact = false, this.validator, this.trailing = const []});

  @override
  State<_Box> createState() => _BoxState();
}

class _BoxState extends State<_Box> {
  late final _c = TextEditingController(text: widget.text);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final phone = _phone(context);
    final label = widget.label;
    final box = SearchBox(
      controller: _c,
      hints: const [],
      label: phone ? label : null,
      height: phone ? kPhoneSearchBoxHeight : kControlHeight,
      onSubmitted: () {},
      validator: widget.validator ?? (widget.udc ? (t) => checkUdcSearch(t, exact: widget.exact) : null),
      trailing: widget.trailing,
      style: widget.udc
          ? const TextStyle(fontSize: kFsBody, fontFamily: 'monospace', fontWeight: FontWeight.w700)
          : const TextStyle(fontSize: kFsBody),
    );
    if (label == null) return box;
    if (phone) return Padding(padding: const EdgeInsets.only(top: 4), child: box); // room for the name
    // the name from the left edge, the box filling the rest
    return Row(children: [
      Padding(
        padding: const EdgeInsets.only(right: _labelGap),
        child: Text(label, style: _labelStyle.copyWith(color: cs.onSurfaceVariant)),
      ),
      Expanded(child: box),
    ]);
  }
}

const _labelStyle = TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600);
const _labelGap = 8.0;

/// Where a box with the name [label] starts: what is under it (check box, results) lines up with it. 0 on a phone,
/// where the name is on the border.
double _indent(BuildContext context, String label) {
  if (_phone(context)) return 0;
  final tp = TextPainter(
      text: TextSpan(text: label, style: DefaultTextStyle.of(context).style.merge(_labelStyle)),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context))
    ..layout();
  return tp.width + _labelGap;
}

/// "Exact search" ticked, under a box (on a computer, under the box, not under its name).
Widget _exact(BuildContext context, double indent) => Padding(
      padding: EdgeInsets.only(top: 5, left: indent),
      child: Row(children: [
        SmallCheckbox(value: true, onChanged: (_) {}),
        const SizedBox(width: 6),
        Text(tr('Exact search'), style: const TextStyle(fontSize: kFsSmall)),
      ]),
    );

/// A line of the found / not found list: a green tick or a red minus.
Widget _outcome(BuildContext context, double indent, bool found, Widget text) {
  final cs = Theme.of(context).colorScheme;
  return Padding(
    padding: EdgeInsets.only(top: 4, left: indent),
    child: Row(children: [
      Icon(found ? Icons.check_circle_outline : Icons.remove_circle_outline,
          size: 16, color: found ? paletteOf(context).action : cs.error),
      const SizedBox(width: 7),
      Expanded(child: text),
    ]),
  );
}

class _TextShot extends StatelessWidget {
  final _TextEx ex;
  const _TextShot(this.ex);

  @override
  Widget build(BuildContext context) {
    final q = parseQuery(ex.query, exact: ex.exact);
    final terms = q.terms();
    final indent = _indent(context, tr('Text'));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Box(ex.query, label: tr('Text')),
      if (ex.exact) _exact(context, indent),
      const SizedBox(height: 4),
      for (final t in ex.samples)
        () {
          final folded = foldText(t);
          final found = q.evaluate((x) => x.regExp.hasMatch(folded));
          final spans = [
            for (final x in terms)
              for (final m in x.regExp.allMatches(folded))
                if (m.end > m.start) [m.start, m.end]
          ];
          return _outcome(context, indent, found,
              HighlightText(t, spans: found ? spans : null, style: const TextStyle(fontSize: kFsSmall)));
        }(),
    ]);
  }
}

class _UdcShot extends StatelessWidget {
  final _UdcEx ex;
  const _UdcShot(this.ex);

  @override
  Widget build(BuildContext context) {
    const mono = TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.w700, fontSize: kFsSmall);
    final indent = _indent(context, tr('UDC number'));
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Box(ex.query, label: tr('UDC number'), udc: true, exact: ex.exact),
      if (ex.exact) _exact(context, indent),
      const SizedBox(height: 4),
      for (final (n, found) in ex.samples) _outcome(context, indent, found, Text(n, style: mono)),
    ]);
  }
}

/// The search of the Number builder: box (with the funnel), chips, "x of N" and five rows of the tree with the
/// match shown in the middle. Without the tree (not loaded yet) only the box.
class _TreeShot extends StatefulWidget {
  final _TreeEx ex;
  const _TreeShot(this.ex);

  @override
  State<_TreeShot> createState() => _TreeShotState();
}

class _TreeShotState extends State<_TreeShot> {
  ScrollController? _scroll;

  @override
  void dispose() {
    _scroll?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final ex = widget.ex;
    final r = s.udc.isEmpty ? TreeSearchResult.empty : searchTree(s.udc, ex.query, s.udcLang, scope: ex.scope);
    final walk = r.walk(null);
    final pos = math.max(0, walk.indexOf(ex.at ?? ''));
    final current = walk.isEmpty ? null : walk[pos];
    final box = LayoutBuilder(
      builder: (context, c) => _Box(ex.query, trailing: [
        if (ex.scope.isNotEmpty) ScopeLabel(scope: ex.scope.toList(), maxWidth: c.maxWidth / 3, onClear: () {}),
        BoxIconButton(
            icon: Icons.filter_alt_outlined,
            tooltip: '',
            color: ex.scope.isEmpty ? null : cs.primary,
            onPressed: () {}),
      ]),
    );
    if (s.udc.isEmpty) return box;
    final open = {...udcAncestors(s.udc, current ?? ''), for (final c in ex.scope) ...udcAncestors(s.udc, c)};
    const shown = 5;
    if (_scroll == null) {
      final rows = s.udc.rows(open, lang: s.udcLang);
      final i = math.max(0, rows.indexWhere((x) => x.node.code == current));
      final first = math.max(0, math.min(i - shown ~/ 2, rows.length - shown));
      _scroll = ScrollController(initialScrollOffset: first * kTreeRowHeight);
    }
    final walker = MatchWalker(pos: pos, total: walk.length, onStep: (_) {});
    final chips = Wrap(spacing: 6, runSpacing: 4, children: [
      TermChip(label: tr('All'), count: r.order.length, on: true, onTap: () {}),
      for (var k = 0; k < r.chips.length; k++)
        TermChip(label: r.chips[k], count: r.chipCounts[k], on: false, onTap: () {}),
    ]);
    // as in the Number builder: on a phone "x of N" and the arrows go to the line of the chips
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (_phone(context)) ...[
        box,
        Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: r.chips.isEmpty ? const SizedBox.shrink() : chips),
            walker,
          ]),
        ),
      ] else ...[
        Row(children: [Expanded(child: box), walker]),
        if (r.chips.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 5), child: chips),
      ],
      const SizedBox(height: 6),
      Container(
        height: shown * kTreeRowHeight,
        decoration: BoxDecoration(
          color: cs.surfaceContainerLowest,
          border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
          borderRadius: BorderRadius.circular(kRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: UdcTreeView(
          index: s.udc,
          expanded: open,
          selected: null,
          lang: s.udcLang,
          showUnclassified: false,
          controller: _scroll,
          hits: r.hits,
          current: current,
          scoped: ex.scope,
          query: r.query,
          onSelect: (_) {},
          onToggle: (_) {},
        ),
      ),
    ]);
  }
}

/// A number as in the Number builder: its box (red frame when badly written), the warnings under it and the
/// breakdown.
class _NumShot extends StatefulWidget {
  final _NumEx ex;
  const _NumShot(this.ex);

  @override
  State<_NumShot> createState() => _NumShotState();
}

class _NumShotState extends State<_NumShot> {
  late final _c = TextEditingController(text: widget.ex.number);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _Box(widget.ex.number, udc: true, validator: checkUdcSyntax),
      UdcMessages(_c),
      if (!s.udc.isEmpty && checkUdcSyntax(widget.ex.number) == null) ...[
        const SizedBox(height: 6),
        Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest,
            border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
            borderRadius: BorderRadius.circular(kRadius),
          ),
          padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
          child: UdcBreakdown(widget.ex.number, compact: true),
        ),
      ],
    ]);
  }
}

// ---------------------------------------------------------------------------------------------- English
const _enLibrary = <_B>[
  _P('The panel searches items with two boxes. The **Text** box speaks the language of the tree search of the Number '
      'builder, with two differences: here a word also matches part of a longer one (`chemist` finds “chemistry”), '
      'while in the tree it matches only whole words; and here there is `Exact search`, while the tree limits its '
      'search with the funnel. A number in the **UDC number** box finds items, not classes. Capitals and accents '
      'never matter.'),
  _H('Text box'),
  _P('All the words must appear, in any order; in quotes, a phrase must appear as it is. `OR` (or `|`) asks for '
      'either of two terms, and `-` leaves out what has one. `-` is applied first, then the words together (`AND`) '
      'and `OR` last, so `-` leaves out only from what it is next to; parentheses change that order. An ISBN or '
      'ISSN is found with or without hyphens or spaces.'),
  _X([
    _TextEx('"neural networks" (medicine OR biology) -quantum', [
      'Neural networks in medicine',
      'The biology of neural networks',
      'Quantum neural networks in biology',
      'Networks of neurons in medicine',
    ]),
    _TextEx('physics OR chemistry -nuclear', ['Nuclear physics', 'Nuclear chemistry', 'Organic chemistry']),
    _TextEx('(physics OR chemistry) -nuclear', ['Nuclear physics', 'Nuclear chemistry', 'Organic chemistry']),
  ]),
  _P('With `OR`, chips above the results give each alternative with how many results it has; press one to see only '
      'its results, and again (or `All`) to see them all.'),
  _P('With `Exact search` the whole text is one phrase of whole words: `OR`, `-` and parentheses do not apply, but '
      '`*` stands for any ending and `?` for one character.'),
  _X([
    _TextEx('neural network*', ['Artificial neural networks', 'Networks and neural theory', 'Neural networking'],
        exact: true),
  ]),
  _H('UDC number box'),
  _P('A number finds the items that have it, or one of its subdivisions, alone or combined. With several parts, '
      'the item must have all of them, even joined by another sign; an auxiliary alone, such as `(460)`, finds '
      'everything about Spain under any main number.'),
  _X([
    _UdcEx('61(460)', [('616.1(460)', true), ('004.8:61(460.1)', true), ('61(44)', false), ('94(460)', false)]),
  ]),
  _P('With `Exact search` the item\'s number must be exactly the one typed; `*` stands for anything and `?` for one '
      'character. `Include cancelled numbers` also finds items classed with an old number that the searched one '
      'replaces.'),
  _X([
    _UdcEx('616*(460)', [('616(460)', true), ('616.1(460)', true), ('616.1(44)', false), ('004.8:616.1(460)', false)],
        exact: true),
  ]),
  _P('A class clicked in the UDC tree goes into the **UDC number** box, as in the Number builder: it replaces the '
      'class at the cursor; to add another one, type a sign first (`:`, `+`, `/`). Nothing is searched until '
      '`Search`. With the search panel folded, a click searches the class at once.'),
  _P('`Field` limits the Text box to some fields (Title, Author...). With every box empty, `Search` shows the '
      'whole library. The examples inside an empty box change every few seconds; `↑` and `↓` go through them.'),
];

const _enTree = <_B>[
  _P('It searches the names of the classes with the language of the **Text** box of the search panel, with two '
      'differences: here a word matches only whole words (`chemical` does not find “chemicals”; `chemi*` does), '
      'and instead of `Exact search` there is the funnel. A number finds its class and its subdivisions, not items. '
      'It hides nothing: it opens the way to each match and paints it.'),
  _P('All the words must be there, in any order; in quotes, together and in this order. `*` takes any ending.'),
  _X([
    _TreeEx('chemi* analysis', at: '54.067'),
    _TreeEx('"drinking water"'),
  ]),
  _P('With `OR` each alternative gets a chip with its count; press one to go through only that one. `-` leaves out '
      'only from what it is next to: to leave something out of every alternative, group them in parentheses. '
      '`Enter` or `↓` goes to the next match, `Shift+Enter` or `↑` to the previous one.'),
  _X([
    _TreeEx('(bridges OR tunnels) -roads', at: '351.811.112'),
  ]),
  _P('While the funnel is on, click the classes to search in (again to remove one); the `×` of their label removes '
      'them all.'),
  _X([
    _TreeEx('water', scope: {'628'}),
  ]),
];

const _enUdc = <_B>[
  _P('The UDC is an **analytico-synthetic** classification: a main number states the subject, and it is combined '
      'with auxiliaries (see [Auxiliaries](#aux)) and with other numbers by these signs: `+` addition, `/` '
      'consecutive extension, `:` relation, `::` order-fixing relation, `[ ]` subgrouping, `*` non-UDC notation '
      'and `A/Z` alphabetical specification.'),
  _H('Main numbers'),
  _P('The ten main classes (`0` to `9`) are divided decimally: the longer the number, the more specific the '
      'subject, as in `5` Mathematics, `53` Physics, `539` Physical nature of matter and `539.1` Nuclear physics. '
      'The digits go in groups of three separated by a point; with the points misplaced the number is not valid, '
      'even if the Number builder shows the nearest class.'),
  _X([_NumEx('821.134.2'), _NumEx('821.1342')]),
  _H('Signs'),
  _P('`+` and `/` widen: `622+669` is mining and metallurgy; `517.2/.4` goes from `517.2` to `517.4`, and the second '
      'part can be shortened from a point. `:` narrows by relating two subjects, the one treated first: `37:004` is '
      'computing in education. Square brackets group a combination so that something applies to the whole of it: '
      '`[622+669](485)` is mining and metallurgy in Sweden.'),
  _X([_NumEx('517.2/.4'), _NumEx('[622+669](485)')]),
  _H('Auxiliaries', id: 'aux'),
  _P('Common auxiliaries can follow any number: place `( )`, time `" "`, form of the document `(0...)`, ethnic '
      'grouping `(=...)`, language `=` and general characteristics `-0...`. So `94(460)"19"(075)=134.2` is a '
      'textbook in Spanish on the history of Spain in the 20th century.'),
  _X([_NumEx('94(460)"19"(075)=134.2')]),
  _P('The same number with usual slips: a month 13 in the date and a language without its point, which are not '
      'valid notation (red); and a form that is not in the tables, which is well written but means nothing '
      '(amber).'),
  _X([_NumEx('94(460)"1999.13"(075)=1342'), _NumEx('94(460)"19"(079.9)=134.2')]),
  _H('Citation order'),
  _P('The main number first, then its special auxiliaries, then the common ones; form and language last. The order '
      'may change to group a collection differently: `(460)94"19"` puts everything about Spain together. A form '
      'joined with `+` is most likely a slip: `94(460)+(075)` should be `94(460)(075)`.'),
  _X([_NumEx('94(460)"19"+(075)=134.2')]),
  _H('Special auxiliaries'),
  _P('They begin with `.0`, `-` or `\'` and mean something only under the class where they are listed. `-1` is '
      'poetry under `82` Literature, so `821.134.2-1` is Spanish poetry: the Number builder shows in grey italics '
      'the meaning it takes from `82-1`. Under another class the same `-1` is not in the tables: `94-1` means '
      'nothing.'),
  _X([_NumEx('821.134.2-1'), _NumEx('94-1')]),
  _P('The apostrophe has two uses. Some classes have tables of their own that begin with it, such as `81\'342` '
      'Phonetics under Linguistics: so `811.134.2\'342` is the phonetics of Spanish, but `82\'342` does not exist. '
      'In others it joins two subdivisions of the same class: `546.33\'131` is sodium (`546.33`) with chloride '
      '(`546.131`), while `546.33\'131.1` is none. In the tree the apostrophe is written as a grave accent; both '
      'are the same.'),
  _X([_NumEx("811.134.2'342"), _NumEx("82'342"), _NumEx("546.33'131")]),
  _H('Outside the UDC'),
  _P('The asterisk introduces a notation from elsewhere, such as a formula: `622.341*Fe2O3`. Capital letters name '
      'something directly, with no asterisk: `821.111SHA` for the works of Shakespeare.'),
  _X([_NumEx('622.341*Fe2O3')]),
];

// ---------------------------------------------------------------------------------------------- Español
const _esLibrary = <_B>[
  _P('El panel busca ítems con dos recuadros. El recuadro **Texto** usa el lenguaje de la búsqueda del árbol del '
      'constructor de números, con dos diferencias: aquí una palabra también coincide con parte de otra más larga '
      '(`químic` encuentra “química”), mientras que en el árbol solo coincide con palabras completas; y aquí hay '
      '`Búsqueda exacta`, mientras que el árbol limita su búsqueda con el embudo. Un número en el recuadro **Número '
      'CDU** encuentra ítems, no clases. Mayúsculas y acentos nunca importan.'),
  _H('Recuadro Texto'),
  _P('Todas las palabras deben aparecer, en cualquier orden; entre comillas, una frase debe aparecer tal cual. '
      '`OR` (o `|`) pide cualquiera de dos términos y `-` deja fuera lo que tenga uno. Primero se aplica `-`, luego '
      'las palabras juntas (`AND`) y al final `OR`; así, `-` deja fuera solo de lo que tiene al lado, y los '
      'paréntesis cambian ese orden. Un ISBN o ISSN se encuentra con o sin guiones ni espacios.'),
  _X([
    _TextEx('"redes neuronales" (medicina OR biología) -cuánticas', [
      'Redes neuronales en medicina',
      'Biología de las redes neuronales',
      'Redes neuronales cuánticas en biología',
      'Redes de neuronas en medicina',
    ]),
    _TextEx('física OR química -nuclear', ['Física nuclear', 'Química nuclear', 'Química orgánica']),
    _TextEx('(física OR química) -nuclear', ['Física nuclear', 'Química nuclear', 'Química orgánica']),
  ]),
  _P('Con `OR`, unos chips sobre los resultados dan cada alternativa con cuántos resultados tiene; pulsa uno para ver '
      'solo sus resultados, y otra vez (o `Todo`) para verlos todos.'),
  _P('Con `Búsqueda exacta`, todo el texto es una sola frase de palabras completas: `OR`, `-` y los paréntesis no '
      'se aplican, pero `*` vale por cualquier terminación y `?` por un carácter.'),
  _X([
    _TextEx('redes neuronal*', ['Redes neuronales artificiales', 'Teoría de redes y neuronas', 'Superredes neuronales'],
        exact: true),
  ]),
  _H('Recuadro Número CDU'),
  _P('Un número encuentra los ítems que lo tienen, o tienen una de sus subdivisiones, solo o combinado. Con varias '
      'partes, el ítem debe tenerlas todas, aunque estén unidas por otro signo; un auxiliar solo, como `(460)`, '
      'encuentra todo lo referente a España con cualquier número principal.'),
  _X([
    _UdcEx('61(460)', [('616.1(460)', true), ('004.8:61(460.1)', true), ('61(44)', false), ('94(460)', false)]),
  ]),
  _P('Con `Búsqueda exacta`, el número del ítem debe ser exactamente el escrito; `*` vale por cualquier cosa y `?` '
      'por un carácter. `Incluir números cancelados` también encuentra ítems clasificados con un número antiguo que '
      'el buscado sustituye.'),
  _X([
    _UdcEx('616*(460)', [('616(460)', true), ('616.1(460)', true), ('616.1(44)', false), ('004.8:616.1(460)', false)],
        exact: true),
  ]),
  _P('Una clase pulsada en el árbol CDU va al recuadro **Número CDU**, como en el constructor de números: reemplaza '
      'la clase donde está el cursor; para añadir otra, escribe antes un signo (`:`, `+`, `/`). No se busca nada '
      'hasta `Buscar`. Con el panel de búsqueda plegado, un clic busca la clase enseguida.'),
  _P('`Campo` limita el recuadro Texto a algunos campos (Título, Autor...). Con todo vacío, `Buscar` muestra la '
      'biblioteca completa. Los ejemplos dentro de un recuadro vacío cambian cada pocos segundos; `↑` y `↓` los '
      'recorren.'),
];

const _esTree = <_B>[
  _P('Busca en los nombres de las clases con el lenguaje del recuadro **Texto** del panel de búsqueda, con dos '
      'diferencias: aquí una palabra solo coincide con palabras completas (`químico` no encuentra “química”; '
      '`quími*` sí), y en lugar de `Búsqueda exacta` está el embudo. Un número encuentra su clase y sus '
      'subdivisiones, no ítems. No oculta nada: abre el camino a cada coincidencia y la resalta.'),
  _P('Todas las palabras deben estar, en cualquier orden; entre comillas, juntas y en ese orden. `*` acepta '
      'cualquier terminación.'),
  _X([
    _TreeEx('quími* análisis', at: '54.067'),
    _TreeEx('"agua potable"'),
  ]),
  _P('Con `OR` cada alternativa tiene una ficha con su cuenta; pulsa una para recorrer solo esa. `-` deja fuera solo '
      'de lo que tiene al lado: para dejar algo fuera de todas las alternativas, agrúpalas entre paréntesis. '
      '`Intro` o `↓` va a la siguiente coincidencia, `Mayús+Intro` o `↑` a la anterior.'),
  _X([
    _TreeEx('(puentes OR túneles) -carreteras', at: '351.811.112'),
  ]),
  _P('Con el embudo activo, pulsa las clases donde buscar (otra vez para quitar una); la `×` de su etiqueta las '
      'quita todas.'),
  _X([
    _TreeEx('agua', scope: {'628'}),
  ]),
];

const _esUdc = <_B>[
  _P('La CDU es una clasificación **analítico-sintética**: un número principal expresa el tema y se combina con '
      'auxiliares (véase [Auxiliares](#aux)) y con otros números mediante los siguientes signos: `+` adición, `/` '
      'extensión consecutiva, `:` relación, `::` relación de orden fijo, `[ ]` sub-agrupamiento, `*` notación ajena '
      'a la CDU y `A/Z` especificación alfabética.'),
  _H('Números principales'),
  _P('Las diez clases principales (`0` a `9`) se dividen de forma decimal: cuanto más largo el número, más '
      'específico el tema, como en `5` Matemáticas, `53` Física, `539` Naturaleza física de la materia y `539.1` '
      'Física nuclear. Las cifras van en grupos de tres separados por un punto; con los puntos mal puestos el número '
      'no es válido, aunque el constructor de números muestre la clase más cercana.'),
  _X([_NumEx('821.134.2'), _NumEx('821.1342')]),
  _H('Signos'),
  _P('`+` y `/` amplían: `622+669` es minería y metalurgia; `517.2/.4` va de `517.2` a `517.4`, y la segunda parte '
      'puede abreviarse desde un punto. `:` restringe al relacionar dos temas, el tratado primero: `37:004` es la '
      'informática en la educación. Los corchetes agrupan una combinación para que algo se aplique a toda ella: '
      '`[622+669](485)` es minería y metalurgia en Suecia.'),
  _X([_NumEx('517.2/.4'), _NumEx('[622+669](485)')]),
  _H('Auxiliares', id: 'aux'),
  _P('Los auxiliares comunes pueden seguir a cualquier número: lugar `( )`, tiempo `" "`, forma del documento '
      '`(0...)`, grupo étnico `(=...)`, lengua `=` y características generales `-0...`. Así, '
      '`94(460)"19"(075)=134.2` es un libro de texto en español sobre la historia de España en el siglo XX.'),
  _X([_NumEx('94(460)"19"(075)=134.2')]),
  _P('El mismo número con descuidos frecuentes: un mes 13 en la fecha y una lengua sin su punto, que no son notación '
      'válida (rojo); y una forma que no está en las tablas, que está bien escrita pero no significa nada (ámbar).'),
  _X([_NumEx('94(460)"1999.13"(075)=1342'), _NumEx('94(460)"19"(079.9)=134.2')]),
  _H('Orden de cita'),
  _P('Primero el número principal, luego sus auxiliares especiales y después los comunes; la forma y la lengua al '
      'final. El orden puede cambiarse para agrupar una colección de otra manera: `(460)94"19"` reúne todo lo '
      'referente a España. Una forma unida con `+` casi siempre es un descuido: `94(460)+(075)` debería ser '
      '`94(460)(075)`.'),
  _X([_NumEx('94(460)"19"+(075)=134.2')]),
  _H('Auxiliares especiales'),
  _P('Empiezan con `.0`, `-` o `\'` y solo significan algo bajo la clase donde están listados. `-1` es poesía bajo '
      '`82` Literatura, así que `821.134.2-1` es poesía española: el constructor muestra en gris cursiva el '
      'significado que toma de `82-1`. Bajo otra clase el mismo `-1` no está en las tablas: `94-1` no significa '
      'nada.'),
  _X([_NumEx('821.134.2-1'), _NumEx('94-1')]),
  _P('El apóstrofo tiene dos usos. Algunas clases tienen tablas propias que empiezan con él, como `81\'342` Fonética '
      'bajo Lingüística: por eso `811.134.2\'342` es la fonética del español, pero `82\'342` no existe. En otras une '
      'dos subdivisiones de la misma clase: `546.33\'131` es sodio (`546.33`) con cloruro (`546.131`), mientras que '
      '`546.33\'131.1` no es ninguna. En el árbol el apóstrofo aparece como acento grave; los dos son lo mismo.'),
  _X([_NumEx("811.134.2'342"), _NumEx("82'342"), _NumEx("546.33'131")]),
  _H('Fuera de la CDU'),
  _P('El asterisco introduce una notación ajena, como una fórmula: `622.341*Fe2O3`. Las mayúsculas nombran algo '
      'directamente, sin asterisco: `821.111SHA` para las obras de Shakespeare.'),
  _X([_NumEx('622.341*Fe2O3')]),
];
