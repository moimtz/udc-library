import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../core/udc_syntax.dart';
import 'udc_builder.dart';
import 'udc_help.dart';

/// Search panel, on top of the UDC tree:
///
///   SEARCH                                    (clear) (?) (fold)
///   UDC number [______________][tree]
///              [ ] Exact search
///              [ ] Include cancelled numbers
///        Text  [______________][Search]
///              [ ] Exact search
///       Field  [All fields   v]
///
/// The boxes are [kSearchBoxWidth] wide (they shrink when the pane is narrower) and [kControlHeight] high.
/// When the pane is wide enough ([naturalWidth]) the UDC group and the text group go side by side. Both boxes search
/// freely by default (see server/search.py and the help); "Search" with everything empty = the whole library.
/// [onSearched] runs after a search is started (the phone uses it to slide to the results).
/// (fold) is a toggle: it folds the panel down to its title and opens it again (AppState.searchCollapsed,
/// remembered). The body slides closed and open, and (clear) (?) slide away to the right (see _Fold).
///
/// Phone (screen narrower than kWideLayout): everything stacked and as wide as the screen, with the name of
/// each box on its border (Material calls it an "outlined text field" with a floating label), and "Search"
/// across the whole width at the end.
class SearchPanel extends StatelessWidget {
  final VoidCallback? onSearched;
  const SearchPanel({super.key, this.onSearched});

  /// Left and right margin of the panel (the same on both sides).
  static const margin = 10.0;

  /// Space between the UDC group (ending with the tree button) and the "Text" label.
  static const groupGap = 14.0;

  /// Widths measured from the texts in the current language, so the label columns are exactly as wide as
  /// their longest label: "UDC number" starts right at the margin and "Search" ends right at the other one.
  static PanelSizes measure(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    final scaler = MediaQuery.textScalerOf(context);
    double w(String t, TextStyle st) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: base.merge(st)), textDirection: TextDirection.ltr, textScaler: scaler)
        ..layout();
      return tp.width.ceilToDouble();
    }

    const label = TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600);
    const pad = 8.0; // between a label and its box
    final udc = w(tr('UDC number'), label) + pad;
    final text = [w(tr('Text'), label), w(tr('Field'), label)].reduce((a, b) => a > b ? a : b) + pad;
    // FilledButton.icon: 14 + icon 16 + 8 + text + 14 (theme.dart), +2 of rounding
    final button = 14 + 16 + 8 + w(tr('Search'), const TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600)) + 14 + 2;
    return PanelSizes(udc, text, udc > text ? udc : text, button);
  }

  /// Width of the panel with "Text" next to the tree button: from "UDC number" to "Search", plus the margins.
  /// The search + tree pane starts with this width (home.dart, _WideBody).
  static double naturalWidth(BuildContext context) => measure(context).natural;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final m = measure(context);

    void search() {
      s.submitSearch();
      onSearched?.call();
    }

    // the example written in each empty box (long: it can be read with the left / right arrow keys)
    final udcHints = [tr('e.g. 004.8:61 · 61 (and its subdivisions) · (460) Spain · 004.8* (exact)')];
    final textHints = [
      tr('words in any order · "an exact phrase" · water | energy · water AND energy · networks -social · '
          'electr* · ISBN with or without hyphens')
    ];
    Future<void> builder() async {
      final n = await buildUdcNumber(context, initial: s.udcController.text, doneLabel: tr('Use this number'));
      if (n != null) s.udcController.text = n;
    }

    final faint = cs.onSurfaceVariant.withValues(alpha: 0.6);
    final folded = s.searchCollapsed;
    // The header stays in both states. Clear and Help slide to the right and fade out while the panel folds
    // (they come back the same way); the fold button stays in its place and switches its icon.
    Widget header(Animation<double> open) => PaneHeader(icon: Icons.search, title: tr('Search panel'), actions: [
          if (!(folded && open.isDismissed))
            IgnorePointer(
              ignoring: folded,
              child: FadeTransition(
                opacity: open,
                child: SlideTransition(
                  position: Tween(begin: const Offset(0.5, 0), end: Offset.zero).animate(open),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    SmallIconButton(
                        icon: Icons.restart_alt, tooltip: tr('Clear the search boxes'), onPressed: s.resetSearch),
                    SmallIconButton(
                      icon: Icons.help_outline,
                      tooltip: tr('How to search'),
                      onPressed: () => showHelp(context, HelpTopic.library),
                    ),
                  ]),
                ),
              ),
            ),
          // the same icons as "Collapse all" of the UDC tree
          SmallIconButton(
            icon: folded ? Icons.unfold_more : Icons.unfold_less,
            tooltip: folded ? tr('Expand the search panel') : tr('Collapse the search panel'),
            color: faint,
            onPressed: () => s.setSearchCollapsed(!folded),
          ),
        ]);
    // header + body; the body slides closed / open under the header (nothing is built once it is closed)
    Widget panel(Widget body) => _Fold(
          open: !folded,
          builder: (context, open) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header(open),
              if (!(folded && open.isDismissed))
                ClipRect(child: SizeTransition(sizeFactor: open, alignment: Alignment.topCenter, child: body)),
            ],
          ),
        );
    final extras = <Widget>[
      if (s.searchError != null)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(s.searchError!, style: TextStyle(color: cs.error, fontSize: kFsSmall)),
        ),
      if (s.unclassified)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Align(
            alignment: Alignment.centerLeft,
            child: InputChip(
              visualDensity: VisualDensity.compact,
              label: Text(tr('Only unclassified items')),
              onDeleted: s.clearUnclassified,
            ),
          ),
        ),
    ];

    // ---------------------------------------------------------------- phone: stacked, full width
    if (MediaQuery.sizeOf(context).width < kWideLayout) {
      const h = kPhoneSearchBoxHeight; // only the boxes of this panel
      return panel(Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(
                child: SearchBox(
                  controller: s.udcController,
                  validator: (t) => checkUdcSearch(t, exact: s.udcExact),
                  label: tr('UDC number'),
                  hints: udcHints,
                  height: h,
                  onSubmitted: search,
                  style: const TextStyle(fontSize: kFsBody, fontFamily: 'monospace', fontWeight: FontWeight.w600),
                ),
              ),
              const SizedBox(width: kGap),
              SquareIconButton(
                  icon: Icons.account_tree_outlined, tooltip: tr('Number builder (UDC tree)'), size: h, onPressed: builder),
            ]),
            SyntaxLine(s.udcController, check: (t) => checkUdcSearch(t, exact: s.udcExact)),
            const SizedBox(height: 4),
            _Check(tr('Exact search'), s.udcExact, (v) => s.setSearchOption(udcExact: v)),
            _Check(tr('Include cancelled numbers'), s.includeCancelled, (v) => s.setSearchOption(includeCancelled: v)),
            const SizedBox(height: 16),
            SearchBox(controller: s.searchController, label: tr('Text'), hints: textHints, height: h, onSubmitted: search),
            const SizedBox(height: 4),
            _Check(tr('Exact search'), s.textExact, (v) => s.setSearchOption(textExact: v)),
            const SizedBox(height: 16),
            _FieldPicker(label: tr('Field'), height: h),
            const SizedBox(height: 14),
            SizedBox(
              height: h,
              child: FilledButton(
                onPressed: search,
                // icon and text close together, centred
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.search, size: 18),
                  const SizedBox(width: 6),
                  Text(tr('Search'), style: const TextStyle(fontSize: kFsBody, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
            ...extras,
          ]),
        ));
    }

    Widget label(String t, double w) => SizedBox(
          width: w,
          child: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(t,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600, color: cs.onSurfaceVariant)),
          ),
        );
    // a box of the panel: fixed width (shrinks if needed) and the common height
    Widget box(Widget w) => Flexible(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kSearchBoxWidth),
            child: SizedBox(height: kControlHeight, child: w),
          ),
        );
    Widget under(Widget w, double lw) => Row(children: [SizedBox(width: lw), Expanded(child: w)]);

    Widget udcGroup(double lw) => Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            label(tr('UDC number'), lw),
            box(SearchBox(
              controller: s.udcController,
              validator: (t) => checkUdcSearch(t, exact: s.udcExact),
              hints: udcHints,
              onSubmitted: search,
              style: const TextStyle(fontSize: kFsBody, fontFamily: 'monospace', fontWeight: FontWeight.w600),
            )),
            const SizedBox(width: kGap),
            SquareIconButton(
              icon: Icons.account_tree_outlined,
              tooltip: tr('Number builder (UDC tree)'),
              onPressed: builder,
            ),
          ]),
          under(SyntaxLine(s.udcController, check: (t) => checkUdcSearch(t, exact: s.udcExact)), lw),
          const SizedBox(height: 3),
          under(_Check(tr('Exact search'), s.udcExact, (v) => s.setSearchOption(udcExact: v)), lw),
          under(
              _Check(tr('Include cancelled numbers'), s.includeCancelled, (v) => s.setSearchOption(includeCancelled: v),
                  tip: tr('Also items classed with an old number that the searched one replaces')),
              lw),
        ]);

    Widget textGroup(double lw) => Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            label(tr('Text'), lw),
            box(SearchBox(
              controller: s.searchController,
              hints: textHints,
              onSubmitted: search,
            )),
            const SizedBox(width: kGap),
            SizedBox(
              height: kControlHeight,
              child:
                  SizedBox(
                    width: m.button,
                    child: FilledButton.icon(
                        onPressed: search, icon: const Icon(Icons.search, size: 16), label: Text(tr('Search'))),
                  ),
            ),
          ]),
          const SizedBox(height: 3),
          under(_Check(tr('Exact search'), s.textExact, (v) => s.setSearchOption(textExact: v)), lw),
          const SizedBox(height: 3),
          Row(children: [label(tr('Field'), lw), box(const _FieldPicker())]),
        ]);

    return panel(Padding(
        padding: const EdgeInsets.symmetric(horizontal: margin, vertical: 10),
        child: LayoutBuilder(builder: (context, c) {
          // "Text" next to the tree button when it fits (the margins are already outside c.maxWidth)
          final side = c.maxWidth + 0.5 >= m.natural - 2 * margin;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            if (side)
              // "Text" right after the tree button, both groups as narrow as they can be
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: m.udcGroup, child: udcGroup(m.udcLabel)),
                const SizedBox(width: groupGap),
                SizedBox(width: m.textGroup, child: textGroup(m.textLabel)),
              ])
            else ...[
              udcGroup(m.stackLabel),
              const SizedBox(height: 8),
              textGroup(m.stackLabel),
            ],
            for (final e in extras) Padding(padding: EdgeInsets.only(left: m.stackLabel), child: e),
          ]);
        }),
      ));
  }
}

/// Drives the fold of the search panel: [builder] gets an animation that goes to 1 when [open] and to 0 when
/// folded, with the timing of the side panel (home.dart, openResultsPage). With "reduce motion" it jumps.
class _Fold extends StatefulWidget {
  final bool open;
  final Widget Function(BuildContext context, Animation<double> open) builder;
  const _Fold({required this.open, required this.builder});

  @override
  State<_Fold> createState() => _FoldState();
}

class _FoldState extends State<_Fold> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    reverseDuration: const Duration(milliseconds: 220),
    value: widget.open ? 1 : 0,
  );
  late final _curve = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  // rebuilt only when the animation starts or ends (the closed body is left out); the frames in between are drawn
  // by the transitions alone
  @override
  void initState() {
    super.initState();
    _c.addStatusListener((_) => setState(() {}));
  }

  @override
  void didUpdateWidget(_Fold old) {
    super.didUpdateWidget(old);
    if (old.open == widget.open) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _c.value = widget.open ? 1 : 0;
    } else {
      widget.open ? _c.forward() : _c.reverse();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _curve);
}

/// A search box drawn by the app (same frame as "Field"): a borderless text field centred inside a rounded
/// frame. The frame turns to the primary colour while the box has the focus.
///
/// Suggestion: while the box is empty, an example is written inside it in grey, as real text, so a long one can
/// be read whole by moving through it with the left / right arrow keys. The first letter typed (or pasted)
/// replaces it, and only what was typed stays (in the normal colour). [controller] never contains the example:
/// the search sees an empty box.
/// [label] (phone): the name of the box, written on its border.
/// [controller] also follows the cursor (its selection), so whoever owns it knows where the person left it.
/// [onKey]: keys the owner handles before the text field (true = handled), e.g. Enter / Shift+Enter / arrows.
/// [trailing]: widgets inside the frame, before the clear button. With them, a text too long for its room ends with
/// "..." while the box does not have the focus.
class SearchBox extends StatefulWidget {
  final TextEditingController controller;
  final List<String> hints;
  final VoidCallback onSubmitted;
  final TextStyle style;
  final String? label;
  final double height;
  final UdcSyntaxError? Function(String text)? validator; // UDC boxes: red frame and a warning while wrong
  final bool Function(KeyEvent event)? onKey;
  final List<Widget> trailing;
  const SearchBox({
    super.key,
    required this.controller,
    required this.hints,
    required this.onSubmitted,
    this.style = const TextStyle(fontSize: kFsBody),
    this.label,
    this.height = kControlHeight,
    this.validator,
    this.onKey,
    this.trailing = const [],
  });

  @override
  State<SearchBox> createState() => SearchBoxState();
}

class SearchBoxState extends State<SearchBox> {
  final _focus = FocusNode();
  final _box = TextEditingController(); // what the text field shows: the person's text, or the example
  bool _example = false; // _box holds the example, not the person's text

  String get _hintText => widget.hints.isEmpty ? '' : widget.hints.first;

  @override
  void initState() {
    super.initState();
    _focus.addListener(() => setState(() {}));
    _focus.onKeyEvent = (node, e) =>
        widget.onKey != null && !_example && widget.onKey!(e) ? KeyEventResult.handled : KeyEventResult.ignored;
    widget.controller.addListener(_fromOutside);
    _box.addListener(_toOutside);
    _fromOutside();
  }

  void _showExample() {
    _example = true;
    _box.value = TextEditingValue(text: _hintText, selection: const TextSelection.collapsed(offset: 0));
    if (mounted) setState(() {});
  }

  /// The search state changed the text (clear button, Number builder, "clear the boxes"...).
  void _fromOutside() {
    final v = widget.controller.value;
    if (v.text.isEmpty) {
      if (!_example) _showExample();
      return;
    }
    if (_example || _box.text != v.text || (v.selection.isValid && _box.selection != v.selection)) {
      _example = false;
      _box.value = v;
      if (mounted) setState(() {});
    }
  }

  /// What the person typed goes to the search state (never the example).
  void _toOutside() {
    if (_example) return;
    if (widget.controller.value != _box.value) widget.controller.value = _box.value; // the text, or the cursor
    if (_box.text.isEmpty) {
      _showExample();
    } else if (mounted) {
      setState(() {}); // from the grey of the example to the colour of the text
    }
  }

  /// While the example is shown, any change of the text replaces it with just what was typed or pasted.
  /// Moving the cursor (arrow keys) does not change the text, so it only moves through the example.
  TextEditingValue _format(TextEditingValue old, TextEditingValue now) {
    if (!_example || now.text == old.text) return now;
    var p = 0;
    while (p < old.text.length && p < now.text.length && old.text[p] == now.text[p]) {
      p++;
    }
    var q = 0;
    while (q < old.text.length - p && q < now.text.length - p &&
        old.text[old.text.length - 1 - q] == now.text[now.text.length - 1 - q]) {
      q++;
    }
    final typed = now.text.substring(p, now.text.length - q); // empty for a deletion
    _example = false;
    return TextEditingValue(text: typed, selection: TextSelection.collapsed(offset: typed.length));
  }

  /// The text field. With [SearchBox.trailing], a text that does not fit ends with "..." while the box does not have
  /// the focus: the same text drawn on top (taps go through to the field, which takes the focus).
  Widget _field(TextStyle style, bool focused) {
    final field = TextField(
      controller: _box,
      focusNode: _focus,
      onSubmitted: (_) => widget.onSubmitted(),
      textInputAction: TextInputAction.search,
      inputFormatters: [TextInputFormatter.withFunction(_format)],
      style: style,
      decoration: const InputDecoration.collapsed(hintText: null),
    );
    // Always the same widgets around the field, whatever the state: if they changed when the focus comes or goes,
    // Flutter would build a new field, which loses the focus (a second click was needed) and the keys typed.
    return LayoutBuilder(builder: (context, c) {
      var cut = false;
      if (widget.trailing.isNotEmpty && !focused && !_example && _box.text.isNotEmpty) {
        final tp = TextPainter(
            text: TextSpan(text: _box.text, style: style),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1)
          ..layout();
        cut = tp.width > c.maxWidth;
      }
      return Stack(alignment: Alignment.centerLeft, children: [
        Opacity(opacity: cut ? 0 : 1, child: field),
        if (cut)
          IgnorePointer(child: Text(_box.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style)),
      ]);
    });
  }

  @override
  void dispose() {
    widget.controller.removeListener(_fromOutside);
    _box.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final focused = _focus.hasFocus;
    final error = _example ? null : widget.validator?.call(_box.text);
    final style = _example
        ? TextStyle(fontSize: kFsBody, height: 1.2, color: cs.onSurfaceVariant.withValues(alpha: kHintAlpha))
        : widget.style.copyWith(height: 1.2, color: cs.onSurface); // what the person types: full colour
    final frame = Container(
      height: widget.height,
      // the icons at the right (error, funnel, clear) evenly spaced, the last one as far from the edge
      padding: EdgeInsets.only(left: 10, right: (boxIconSlot(context) - kBoxIcon) / 2),
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        border: Border.all(
            color: error != null ? cs.error : (focused ? cs.primary : cs.outline), width: focused ? 1.6 : 1),
        borderRadius: BorderRadius.circular(kRadius),
      ),
      child: Row(children: [
        Expanded(child: _field(style, focused)),
        if (error != null)
          SizedBox(
            // a mark, not a button: on a phone it does not need a finger's room, so it sits closer to the x
            width: MediaQuery.sizeOf(context).width < kWideLayout ? kBoxIcon + 3 : boxIconSlot(context),
            child: Center(
                child: Tooltip(message: error.text, child: Icon(Icons.error_outline, size: kBoxIcon, color: cs.error))),
          ),
        ...widget.trailing,
        _ClearButton(widget.controller),
      ]),
    );
    final label = widget.label;
    return label == null
        ? frame
        : OnBorderLabel(label: label, focused: focused, fill: cs.surfaceContainerLowest, child: frame);
  }
}

/// The name of a box written on its top border, as in Material's outlined text fields: the border stops where the
/// name is. [fill]: the colour inside the box, which covers the line there (the box's own background; without
/// one, the screen's). Nothing else is painted behind the name, so it sits on whatever is around the box.
class OnBorderLabel extends StatelessWidget {
  final String label;
  final bool focused;
  final Color? fill;
  final Widget child;
  const OnBorderLabel({super.key, required this.label, required this.focused, this.fill, required this.child});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Stack(clipBehavior: Clip.none, children: [
      child,
      Positioned(
        left: 8,
        top: -8,
        child: Stack(children: [
          // the gap in the border: a strip as thick as the line (focused: 1.6), over it
          Positioned(
            left: 0,
            right: 0,
            top: 7,
            height: 2.5,
            child: ColoredBox(color: fill ?? Theme.of(context).scaffoldBackgroundColor),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(label,
                style: TextStyle(
                    fontSize: kFsTiny,
                    height: 16 / kFsTiny, // the line of the border crosses the middle of the name
                    fontWeight: FontWeight.w600,
                    color: focused ? cs.primary : cs.onSurfaceVariant)),
          ),
        ]),
      ),
    ]);
  }
}

/// Measured widths of the search panel (see [SearchPanel.measure]).
class PanelSizes {
  final double udcLabel; // "UDC number" column
  final double textLabel; // "Text" / "Field" column, when next to the UDC group
  final double stackLabel; // common column when the groups are one under the other
  final double button; // "Search" button
  const PanelSizes(this.udcLabel, this.textLabel, this.stackLabel, this.button);

  double get udcGroup => udcLabel + kSearchBoxWidth + kGap + kControlHeight;
  double get textGroup => textLabel + kSearchBoxWidth + kGap + button;
  double get natural => SearchPanel.margin + udcGroup + SearchPanel.groupGap + textGroup + SearchPanel.margin;
}

/// The syntax of the UDC box of the search: a number, where a final `*` is also accepted (it means the same:
/// subdivisions are found anyway) and, with exact search, `*` and `?` are wildcards (anything, one character).
UdcSyntaxError? checkUdcSearch(String text, {required bool exact}) {
  var t = text.trimRight();
  while (t.endsWith('*')) {
    t = t.substring(0, t.length - 1);
  }
  if (exact) {
    // a * before a letter or digit introduces a non-UDC notation (622*Fe2O3): that one stays
    t = t.replaceAll('?', '0').replaceAll(RegExp(r'\*(?![\p{L}\p{N}])', unicode: true), '');
  }
  return checkUdcSyntax(t);
}

/// The syntax error of a UDC box, in red under it; nothing while the number is fine.
class SyntaxLine extends StatelessWidget {
  final TextEditingController controller;
  final UdcSyntaxError? Function(String text) check;
  const SyntaxLine(this.controller, {super.key, this.check = checkUdcSyntax});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, v, _) {
          final e = check(v.text);
          if (e == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: 3, left: 2),
            child: Text(e.text,
                style: TextStyle(fontSize: kFsTiny, color: Theme.of(context).colorScheme.error),
                maxLines: 2,
                overflow: TextOverflow.ellipsis),
          );
        },
      );
}

class _ClearButton extends StatelessWidget {
  final TextEditingController ctl;
  const _ClearButton(this.ctl);

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<TextEditingValue>(
        valueListenable: ctl,
        builder: (_, v, __) => v.text.isEmpty
            ? const SizedBox.shrink()
            : BoxIconButton(icon: Icons.clear, tooltip: tr('Clear'), onPressed: ctl.clear),
      );
}

/// Size of the icons inside a search box (the error mark, the funnel, clear).
const kBoxIcon = 15.0;

/// The room of each of those icons: compact on a computer, a finger wide on a phone.
double boxIconSlot(BuildContext context) => MediaQuery.sizeOf(context).width < kWideLayout ? 26 : 20;

/// An icon button inside a search box ([SearchBox.trailing]): all of the same size, evenly spaced.
class BoxIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final Color? color;
  const BoxIconButton({super.key, required this.icon, required this.tooltip, this.onPressed, this.color});

  @override
  Widget build(BuildContext context) {
    final slot = boxIconSlot(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      iconSize: kBoxIcon,
      padding: EdgeInsets.zero,
      constraints: BoxConstraints.tightFor(width: slot, height: slot),
      style: IconButton.styleFrom(tapTargetSize: MaterialTapTargetSize.shrinkWrap),
      icon: Icon(icon, color: color ?? Theme.of(context).colorScheme.onSurfaceVariant),
    );
  }
}

/// Small check box with its text (both clickable).
class _Check extends StatelessWidget {
  final String text;
  final bool value;
  final ValueChanged<bool> onChanged;
  final String? tip;
  const _Check(this.text, this.value, this.onChanged, {this.tip});

  @override
  Widget build(BuildContext context) {
    final w = InkWell(
      borderRadius: BorderRadius.circular(kRadius),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          SmallCheckbox(value: value, onChanged: (v) => onChanged(v ?? false)),
          const SizedBox(width: 6),
          Flexible(child: Text(text, style: const TextStyle(fontSize: kFsSmall), overflow: TextOverflow.ellipsis)),
          const SizedBox(width: 6),
        ]),
      ),
    );
    return Align(alignment: Alignment.centerLeft, child: tip == null ? w : Tooltip(message: tip!, child: w));
  }
}

/// "Field" dropdown with check boxes: the fields searched by the text box (none ticked = all fields).
/// Drawn as a box of the same height and border as the search boxes.
class _FieldPicker extends StatelessWidget {
  final String? label; // phone: the name on the border
  final double height;
  const _FieldPicker({this.label, this.height = kControlHeight});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final options = <(String, String)>[
      ('title', tr('Title')),
      ('creators', tr('Creators')),
      ('year', tr('Year')),
      ('type', tr('Item type')),
      ('udc', tr('UDC')),
      ('tags', tr('Tags')),
      // Zotero fields; a base field also searches its variants (Publisher finds University, Institution...)
      for (final f in s.schema.searchFields)
        if (f.$1 != 'title') f,
    ];
    final names = [for (final o in options) if (s.fields.contains(o.$1)) o.$2];
    final summary = names.isEmpty
        ? tr('All fields')
        : names.length <= 2
            ? names.join(', ')
            : '${names.take(2).join(', ')} (+${names.length - 2})';

    return MenuAnchor(
      style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(320, 440))),
      menuChildren: [
        CheckboxMenuButton(
          value: s.fields.isEmpty,
          closeOnActivate: false,
          onChanged: (_) => s.setFields({}),
          child: Text(tr('All fields'), style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
        for (final o in options)
          CheckboxMenuButton(
            value: s.fields.contains(o.$1),
            closeOnActivate: false,
            onChanged: (v) => s.setFields(v == true ? {...s.fields, o.$1} : ({...s.fields}..remove(o.$1))),
            child: Text(o.$2),
          ),
      ],
      builder: (context, ctl, _) {
        final box = InkWell(
        borderRadius: BorderRadius.circular(kRadius),
        onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
        child: Container(
          height: height,
          padding: const EdgeInsets.only(left: 10, right: 4),
          decoration: BoxDecoration(
            border: Border.all(color: cs.outline),
            borderRadius: BorderRadius.circular(kRadius),
          ),
          child: Row(children: [
            Expanded(
                child: Text(summary, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: kFsBody))),
            Icon(Icons.arrow_drop_down, size: 20, color: cs.onSurfaceVariant),
          ]),
        ),
      );
        return label == null ? box : OnBorderLabel(label: label!, focused: ctl.isOpen, child: box);
      },
    );
  }
}
