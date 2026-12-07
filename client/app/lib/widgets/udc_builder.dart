import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../core/tree_search.dart';
import '../core/udc_edit.dart';
import '../core/udc_notation.dart';
import '../core/udc_syntax.dart';
import 'search_panel.dart' show BoxIconButton, SearchBox;
import 'udc_breakdown.dart';
import 'udc_help.dart';
import 'udc_tree_view.dart';

/// "Number builder": a UDC number is put together by clicking classes of the tree and pressing the signs.
/// Returns the number built (or null on Cancel). Used by the search panel and by the item form.
///
/// Wide screens: a floating window. Phones: a full page that looks like the main screen (tree), with the
/// builder's box and signs on top instead of the search panel.
Future<String?> buildUdcNumber(BuildContext context, {String initial = '', String? doneLabel}) {
  final wide = MediaQuery.sizeOf(context).width >= kWideLayout;
  if (wide) {
    return showDialog<String>(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.all(12),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 800),
          child: UdcBuilder(initial: initial, doneLabel: doneLabel),
        ),
      ),
    );
  }
  return Navigator.push<String>(
    context,
    MaterialPageRoute(builder: (_) => Scaffold(body: SafeArea(child: UdcBuilder(initial: initial, doneLabel: doneLabel)))),
  );
}

/// Runs [edit] (a click of the tree that changes a number box) once the focus has left the box. While a box has the
/// focus, the phone's keyboard (Android) keeps its own copy of the text and of the word being written, and it may
/// write that copy back after the app changed the text: the class clicked then appeared next to the old one instead
/// of replacing it, only sometimes. Without the focus, the keyboard is no longer connected to the box. The focus
/// moves at the end of the current task, so the edit runs right after it (a microtask scheduled later).
/// [unfocus]: take the focus away from a text field here (false when the caller already gives it to another node).
void applyAfterFocus(VoidCallback edit, {bool unfocus = false}) {
  final f = FocusManager.instance.primaryFocus;
  if (unfocus && f?.context?.widget is EditableText) f!.unfocus();
  scheduleMicrotask(edit);
}

/// The signs offered as buttons. = ( ) " " -0 are not here: they come with the auxiliary classes of the tree.
const _signs = ['+', '/', ':', '::', '[', ']'];

class UdcBuilder extends StatefulWidget {
  final String initial;
  final String? doneLabel;
  const UdcBuilder({super.key, this.initial = '', this.doneLabel});

  @override
  State<UdcBuilder> createState() => _UdcBuilderState();
}

class _UdcBuilderState extends State<UdcBuilder> {
  late final TextEditingController _number;
  final _filter = TextEditingController();
  final Set<String> _expanded = {}; // opened by the person
  final Set<String> _searchOpen = {}; // opened by the search, on the way to the matches it went to
  final _scroll = ScrollController();
  String? _selected;
  bool _afterSign = false; // the cursor is in an empty place after a sign: the next class goes there

  // tree search (core/tree_search.dart): matches, where the walk is, the chip chosen (null = all)
  TreeSearchResult _result = TreeSearchResult.empty;
  String _resultKey = '';
  String _query = ''; // the text searched: the box, a moment after the last key on a big tree
  String _searched = ''; // the text of [_result]: a new text starts again at the first match
  Timer? _typing;

  // the keys of the search (Enter, Shift+Enter, arrows) also work after clicking a chip, an arrow or the tree
  final _keys = FocusNode(debugLabel: 'tree search');
  int _pos = 0;
  int? _chip;

  // funnel: the search is limited to the subdivisions of these classes; while [_picking], clicking a class of the
  // tree adds it (or removes it) instead of adding it to the number
  final Set<String> _scope = {};
  bool _picking = false;

  @override
  void initState() {
    super.initState();
    _number = TextEditingController(text: widget.initial.trim());
    // the breakdown and the sign hint follow what is typed and where the cursor is
    _number.addListener(() => setState(() => _afterSign = _emptyPlace()));
    _filter.addListener(_typed);
    _afterSign = _emptyPlace();
    final s = context.read<AppState>();
    s.ensureCancelledIndex(); // the analyzer tells cancelled notations apart
    // open the tree at the last class of the initial number
    final parts = analyzeUdc(_number.text, s.udc.byCode.containsKey).where((p) => !p.isSign && p.code.isNotEmpty);
    if (parts.isNotEmpty) {
      final code = parts.last.code;
      _selected = code;
      _expanded.addAll(udcAncestors(s.udc, code));
    }
  }

  /// The search runs a moment after the last key when the tree is big (the full UDC: 72,000 classes, ~0.1 s).
  void _typed() {
    if (_filter.text == _query) return;
    _typing?.cancel();
    final big = context.read<AppState>().udc.byCode.length > 5000;
    _typing = Timer(Duration(milliseconds: big ? 150 : 0), () {
      if (mounted) setState(() => _query = _filter.text);
    });
  }

  @override
  void dispose() {
    _typing?.cancel();
    _keys.dispose();
    _number.dispose();
    _filter.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// Where the person left the cursor in the box (the end when it was never placed).
  int get _cursor {
    final sel = _number.selection;
    final n = _number.text.length;
    return sel.isValid && sel.extentOffset <= n ? sel.extentOffset : n;
  }

  bool _emptyPlace() => _number.text.trim().isNotEmpty && udcEmptySlot(_number.text, _cursor);

  void _apply(UdcEdit e) {
    _number.value = TextEditingValue(
      text: e.text,
      selection: e.selectEnd == null
          ? TextSelection.collapsed(offset: e.cursor)
          : TextSelection(baseOffset: e.cursor, extentOffset: e.selectEnd!),
    );
  }

  /// The rules of a click: core/udc_edit.dart. The box lets go of the keyboard first (the focus goes to the tree's
  /// keys; see [applyAfterFocus]).
  void _onClass(String node) {
    if (_picking) return _toggleScope(node);
    _keys.requestFocus();
    setState(() => _selected = node);
    applyAfterFocus(() {
      if (mounted) setState(() => _apply(udcClickNode(_number.text, _cursor, node)));
    });
  }

  void _onSign(String sign) => setState(() => _apply(udcInsertSign(_number.text, _cursor, sign)));

  void _backspace() => setState(() => _apply(udcBackspace(_number.text, _cursor)));

  // ---------------------------------------------------------------------------------------------- tree search
  Set<String> get _open => {..._expanded, ..._searchOpen};

  List<String> get _walk => _result.walk(_chip);

  /// Runs the search again when its text, its scope, the language or the tree changed. A new text starts at the
  /// first match; a new scope (funnel) stays on the match it was on, or goes to the next one, without moving the tree.
  void _refresh(AppState s) {
    final key = '$_query\u0000${_scope.join(',')}\u0000${s.udcLang}\u0000${identityHashCode(s.udc)}';
    if (key == _resultKey) return;
    _resultKey = key;
    final was = _walk.isEmpty ? null : _walk[_pos];
    final sameText = _searched == _query;
    _searched = _query;
    _result = searchTree(s.udc, _query, s.udcLang, scope: _scope);
    if (sameText && was != null) {
      if (_chip != null && _chip! >= _result.chips.length) _chip = null;
      _pos = _nearIndex(s, was);
      return;
    }
    _chip = null;
    _searchOpen.clear();
    _goTo(s, 0);
  }

  /// Where [code] is in the walk, or the first match after it in tree order (0 when none).
  int _nearIndex(AppState s, String code) {
    final walk = _walk;
    final i = walk.indexOf(code);
    if (i >= 0) return i;
    final ord = s.udc.byCode[code]?.ord ?? 0;
    final next = walk.indexWhere((c) => (s.udc.byCode[c]?.ord ?? 0) > ord);
    return next < 0 ? 0 : next;
  }

  /// Goes to match [i] of the walk: opens the way to it (the ways already opened stay open) and scrolls to it.
  void _goTo(AppState s, int i) {
    final walk = _walk;
    if (walk.isEmpty) {
      _pos = 0;
      return;
    }
    _pos = i % walk.length;
    if (_pos < 0) _pos += walk.length;
    final code = walk[_pos];
    _searchOpen.addAll(udcAncestors(s.udc, code));
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollTo(s, code));
  }

  void _step(int d) {
    final s = context.read<AppState>();
    setState(() => _goTo(s, _pos + d));
    if (FocusManager.instance.primaryFocus?.context?.widget is! EditableText) _keys.requestFocus();
  }

  void _scrollTo(AppState s, String code) {
    if (!mounted || !_scroll.hasClients) return;
    final i = s.udc.rows(_open, lang: s.udcLang).indexWhere((r) => r.node.code == code);
    if (i < 0) return;
    final pos = _scroll.position;
    final target = (i * kTreeRowHeight - pos.viewportDimension * 0.35).clamp(0.0, pos.maxScrollExtent).toDouble();
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(target, duration: const Duration(milliseconds: 220), curve: Curves.easeOutCubic);
    }
  }

  /// Keys in the search box: Enter / down arrow = next match, Shift+Enter / up arrow = previous one.
  bool _onSearchKey(KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return false;
    if (_result.isEmpty) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _step(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      _step(1);
      return true;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      _step(-1);
      return true;
    }
    return false;
  }

  void _toggle(String code) => setState(() {
        _keys.requestFocus();
        if (_open.contains(code)) {
          _expanded.remove(code);
          _searchOpen.remove(code);
        } else {
          _expanded.add(code);
        }
      });

  void _toggleScope(String code) => setState(() {
        _keys.requestFocus();
        if (!_scope.remove(code)) _scope.add(code);
      });

  /// A chip: walk only its matches (from the match the walk is on, if it is one of them); again = all.
  void _chooseChip(int? k) {
    final s = context.read<AppState>();
    _keys.requestFocus();
    setState(() {
      final was = _walk.isEmpty ? null : _walk[_pos];
      _chip = _chip == k ? null : k;
      _goTo(s, was == null ? 0 : _nearIndex(s, was));
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    _refresh(s);
    final cs = Theme.of(context).colorScheme;
    final done = widget.doneLabel ?? tr('Done');
    final phone = MediaQuery.sizeOf(context).width < kWideLayout;
    final h = phone ? kPhoneSearchBoxHeight : kControlHeight; // as the boxes of the search panel

    // the number being built, with "remove the last part" next to it (where the tree button is in the search)
    final numberRow = Row(children: [
      Expanded(
        child: SearchBox(
          controller: _number,
          validator: checkUdcSyntax,
          height: h,
          hints: [tr('Click classes of the tree, or type')],
          onSubmitted: () => Navigator.pop(context, _number.text.trim()),
          style: const TextStyle(fontSize: kFsBody, fontFamily: 'monospace', fontWeight: FontWeight.w700),
        ),
      ),
      const SizedBox(width: kGap),
      SquareIconButton(
        icon: Icons.backspace_outlined,
        tooltip: tr('Remove the part at the cursor'),
        size: h,
        onPressed: _number.text.isEmpty ? null : _backspace,
      ),
    ]);

    // the signs, each with what it means: in a row on a computer, in two columns of three on a phone
    Widget sign(String x) => _SignButton(sign: x, onPressed: () => _onSign(x));
    final signs = phone
        ? Column(children: [
            for (var i = 0; i < 3; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(children: [Expanded(child: sign(_signs[i])), Expanded(child: sign(_signs[i + 3]))]),
              ),
          ])
        : Wrap(spacing: 14, runSpacing: 4, children: [for (final x in _signs) sign(x)]);

    // the meaning of every part, in a window of fixed height (scrolls both ways)
    final breakdown = Container(
      height: kBreakdownHeight,
      decoration: BoxDecoration(
        color: cs.surfaceContainerLowest,
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.6)),
        borderRadius: BorderRadius.circular(kRadius),
      ),
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 5),
      child: _number.text.trim().isEmpty
          ? Align(
              alignment: Alignment.topLeft,
              child: Text(tr('The meaning of every part of the number appears here.'),
                  style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant.withValues(alpha: kHintAlpha))),
            )
          // up and down when there are more parts; a meaning too long for the window ends with "..."
          : SingleChildScrollView(child: UdcBreakdown(_number.text, compact: true)),
    );

    final walk = _walk;
    final searching = !_result.isEmpty;
    final current = walk.isEmpty ? null : walk[_pos];
    final dim = _chip == null
        ? const <String>{}
        : {for (final c in _result.order) if (!_result.hits[c]!.chips.contains(_chip)) c};

    // the search box with the funnel (and the classes it is limited to), then "x of N" and the arrows
    // "x of N" and the arrows, on one line, centred on each other
    final walker = MatchWalker(pos: _pos, total: walk.length, onStep: _step);
    // one chip per alternative of the ORs, left to right in as many lines as needed
    final chips = Wrap(spacing: 6, runSpacing: 4, children: [
      TermChip(label: tr('All'), count: _result.order.length, on: _chip == null, onTap: () => _chooseChip(null)),
      for (var k = 0; k < _result.chips.length; k++)
        TermChip(label: _result.chips[k], count: _result.chipCounts[k], on: _chip == k, onTap: () => _chooseChip(k)),
    ]);
    final searchRow = LayoutBuilder(builder: (context, c) {
      final box = SearchBox(
        controller: _filter,
        height: h,
        hints: [
          tr('whole words · chemist* (and endings) · "a phrase" · a OR b · -exclude · (a OR b) c · 61 · '
              '821.134.2(720)')
        ],
        onSubmitted: () {},
        onKey: _onSearchKey,
        trailing: [
          if (_scope.isNotEmpty) ScopeLabel(scope: _scope.toList(), maxWidth: c.maxWidth / 3, onClear: _clearScope),
          BoxIconButton(
            icon: _picking ? Icons.filter_alt : Icons.filter_alt_outlined,
            color: _picking || _scope.isNotEmpty ? cs.primary : null,
            tooltip: _picking ? tr('Done choosing classes') : tr('Search only inside classes you choose'),
            onPressed: () => setState(() => _picking = !_picking),
          ),
        ],
      );
      // on a phone "x of N" and the arrows go to the line of the chips (right), so the box keeps its width
      return phone ? box : Row(children: [Expanded(child: box), if (searching) walker]);
    });

    return Column(children: [
      PaneHeader(icon: Icons.construction_outlined, title: tr('Number builder'), actions: [
        SmallIconButton(
            icon: Icons.help_outline, tooltip: tr('Help'), onPressed: () => showHelp(context, HelpTopic.treeSearch)),
        SmallIconButton(icon: Icons.close, tooltip: tr('Close'), onPressed: () => Navigator.pop(context)),
      ]),
      Padding(
        padding: const EdgeInsets.all(10), // the same space above (to the title) and below (to UDC TREE)
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          numberRow,
          UdcMessages(_number), // syntax error, or what is not a real class (red / amber)
          const SizedBox(height: 8),
          signs,
          if (_afterSign)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(tr('Now click the class to add'),
                  style: TextStyle(fontSize: kFsSmall, color: cs.primary, fontStyle: FontStyle.italic)),
            ),
          const SizedBox(height: 8),
          breakdown,
        ]),
      ),
      PaneHeader(icon: Icons.account_tree_outlined, title: tr('UDC tree'), actions: [
        SmallIconButton(
          icon: Icons.unfold_less,
          tooltip: tr('Collapse all'),
          onPressed: () => setState(() {
            _expanded.clear();
            _searchOpen.clear();
          }),
        ),
      ]),
      Padding(
        // the same space above (to the title) and below (to the tree)
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          searchRow,
          if (_picking)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(tr('Click the classes to search in (again to remove one). Press the funnel to finish.'),
                  style: TextStyle(fontSize: kFsSmall, color: cs.primary, fontStyle: FontStyle.italic)),
            ),
          if (phone && searching)
            // phone: the chips from the left, "x of N" and the arrows on the right of their first line
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(child: _result.chips.isEmpty ? const SizedBox.shrink() : chips),
                walker,
              ]),
            )
          else if (_result.chips.isNotEmpty)
            Padding(padding: const EdgeInsets.only(top: 5), child: chips),
        ]),
      ),
      Expanded(
        // after a click in the tree, on a chip or on an arrow, the keys of the search still work
        child: Focus(
          focusNode: _keys,
          onKeyEvent: (_, e) => _onSearchKey(e) ? KeyEventResult.handled : KeyEventResult.ignored,
          child: Container(
          color: cs.surfaceContainerLowest,
          child: UdcTreeView(
            index: s.udc,
            expanded: _open,
            selected: _picking ? null : _selected,
            lang: s.udcLang,
            showUnclassified: false,
            controller: _scroll,
            hits: _result.hits,
            current: current,
            dim: dim,
            scoped: _scope,
            picking: _picking,
            query: searching ? _result.query : null,
            onSelect: _onClass,
            onToggle: _toggle,
          ),
          ),
        ),
      ),
      const Divider(height: 1),
      Padding(
        padding: const EdgeInsets.all(10),
        child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(style: cancelButton(context), onPressed: () => Navigator.pop(context), child: Text(tr('Cancel'))),
          const SizedBox(width: 8),
          FilledButton.icon(
            icon: const Icon(Icons.check, size: 18),
            onPressed: () => Navigator.pop(context, _number.text.trim()),
            label: Text(done),
          ),
        ]),
      ),
    ]);
  }

  void _clearScope() => setState(_scope.clear);
}

/// The classes the search is limited to, inside the search box left of the funnel: "517 · 821.134 (+2)", at most
/// [maxWidth] wide (a third of the box), with a small x that removes them all.
class ScopeLabel extends StatelessWidget {
  final List<String> scope;
  final double maxWidth;
  final VoidCallback onClear;
  const ScopeLabel({super.key, required this.scope, required this.maxWidth, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    const style = TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600);
    final names = [for (final c in scope) s.udc.byCode[c]?.displayCode ?? c];
    double w(String t) => (TextPainter(
            text: TextSpan(text: t, style: DefaultTextStyle.of(context).style.merge(style)),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context))
          ..layout())
        .width;
    const extra = 8 + 16 + 4; // padding, the x and the space before it
    var text = names.first;
    for (var k = names.length; k >= 1; k--) {
      final t = names.take(k).join(' · ') + (k < names.length ? ' (+${names.length - k})' : '');
      text = t;
      if (w(t) + extra <= maxWidth) break;
    }
    final tip = [for (final c in scope) '${s.udc.byCode[c]?.displayCode ?? c}  ${s.udc.byCode[c]?.label(s.udcLang) ?? ''}']
        .join('\n');
    return Tooltip(
      message: tip,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Container(
          margin: const EdgeInsets.only(left: 4),
          padding: const EdgeInsets.only(left: 6, right: 2),
          decoration: BoxDecoration(color: cs.secondaryContainer, borderRadius: BorderRadius.circular(kRadius)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: Text(text,
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: style.copyWith(color: cs.onSecondaryContainer)),
            ),
            InkWell(
              onTap: onClear,
              child: Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(Icons.close, size: 14, semanticLabel: tr('Search the whole tree'), color: cs.onSurfaceVariant),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// "x of N" and the arrows (previous, next), on one line, centred on each other.
class MatchWalker extends StatelessWidget {
  final int pos;
  final int total;
  final ValueChanged<int>? onStep; // -1 or 1
  const MatchWalker({super.key, required this.pos, required this.total, this.onStep});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final step = total == 0 ? null : onStep;
    return Row(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.center, children: [
      const SizedBox(width: 6),
      Text(
        total == 0 ? tr('No matches') : tr('{x} of {n}', {'x': pos + 1, 'n': total}),
        style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant),
      ),
      SmallIconButton(
          icon: Icons.keyboard_arrow_up,
          tooltip: tr('Previous match (Shift+Enter)'),
          onPressed: step == null ? null : () => step(-1)),
      SmallIconButton(
          icon: Icons.keyboard_arrow_down,
          tooltip: tr('Next match (Enter)'),
          onPressed: step == null ? null : () => step(1)),
    ]);
  }
}

/// A chip of an OR term with how many classes it matched: "mar 19". A term with no match is greyed.
class TermChip extends StatelessWidget {
  final String label;
  final int count;
  final bool on;
  final VoidCallback onTap;
  const TermChip({super.key, required this.label, required this.count, required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final none = count == 0;
    final fg = none ? cs.onSurfaceVariant.withValues(alpha: kFaintAlpha) : (on ? cs.onPrimary : cs.onSurface);
    return Material(
      color: on ? cs.primary : cs.surfaceContainerHigh,
      shape: StadiumBorder(side: BorderSide(color: on ? cs.primary : cs.outlineVariant)),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: none ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 2),
          child: Text.rich(
            TextSpan(children: [
              TextSpan(text: label),
              TextSpan(text: '  $count', style: const TextStyle(fontWeight: FontWeight.w700)),
            ]),
            style: TextStyle(fontSize: kFsSmall, color: fg),
          ),
        ),
      ),
    );
  }
}

/// A sign button with what it means on its right: [ : ]  Simple relation
class _SignButton extends StatelessWidget {
  final String sign;
  final VoidCallback onPressed;
  const _SignButton({required this.sign, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: kSignButtonWidth,
        height: kSignButtonHeight,
        child: OutlinedButton(
          style: OutlinedButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(kSignButtonWidth, kSignButtonHeight),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap),
          onPressed: onPressed,
          // the whole sign, centred both ways (scaled down if it ever did not fit)
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(sign,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontFamily: 'monospace', fontWeight: FontWeight.w700, fontSize: kFsBody, height: 1.0)),
            ),
          ),
        ),
      ),
      const SizedBox(width: 5),
      Flexible(
        child: Text(udcSignName(sign),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
      ),
    ]);
  }
}
