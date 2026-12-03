import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../core/udc_notation.dart';
import 'udc_breakdown.dart';
import '../core/udc_syntax.dart';
import 'search_panel.dart' show SearchBox;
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
  final Set<String> _expanded = {};
  String? _selected;
  bool _afterSign = false; // a sign was just pressed: the next class is added after it

  @override
  void initState() {
    super.initState();
    _number = TextEditingController(text: widget.initial.trim());
    // the breakdown, the sign hint and the tree filter follow what is typed
    _number.addListener(() => setState(() => _afterSign = _endsWithSign(_number.text)));
    _filter.addListener(() => setState(() {}));
    _afterSign = _endsWithSign(_number.text);
    final s = context.read<AppState>();
    s.ensureCancelledIndex(); // the analyzer tells cancelled notations apart
    // open the tree at the last class of the initial number
    final parts = analyzeUdc(_number.text, s.udc.byCode.containsKey).where((p) => !p.isSign && p.code.isNotEmpty);
    if (parts.isNotEmpty) {
      final code = parts.last.code;
      _selected = code;
      String? p = s.udc.byCode[code]?.parent;
      while (p != null) {
        _expanded.add(p);
        p = s.udc.byCode[p]?.parent;
      }
    }
  }

  @override
  void dispose() {
    _number.dispose();
    _filter.dispose();
    super.dispose();
  }

  static bool _endsWithSign(String t) {
    final parts = lexUdc(t);
    return parts.isNotEmpty && parts.last.kind == 'sign';
  }

  void _set(String text) {
    _number.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  /// Start of the last "segment" (main number with its auxiliaries) of the text: after the last sign.
  int _segmentStart(String t) {
    final parts = lexUdc(t);
    for (var i = parts.length - 1; i >= 0; i--) {
      if (parts[i].kind == 'sign') return parts[i].end;
    }
    return 0;
  }

  /// The rules of a click are explained in the help (udc_help.dart, "How the Number builder works").
  void _onClass(String node) {
    setState(() => _selected = node);
    if (node.contains('...')) return _onPattern(node);
    final code = node;
    final clicked = lexUdc(code);
    if (clicked.isEmpty) return;
    if (clicked.length == 1 && clicked.first.kind == 'sign') return _onSign(code); // a sign node of the tree (':', '+')
    final t = _number.text.trimRight();
    if (t.isEmpty || _afterSign) {
      _set('$t$code');
      _afterSign = false;
      return;
    }
    final parts = lexUdc(t);
    final last = parts.last;
    final first = clicked.first;
    if (first.kind == 'main') {
      // special auxiliary listed under its class ('62-1', '53.08'): when the number already has that class (or a
      // subdivision), only the auxiliary is added
      final lastMain = parts.lastWhere((p) => p.kind == 'main', orElse: () => last);
      if (clicked.length > 1 && lastMain.kind == 'main' && lastMain.value.startsWith(first.text)) {
        _set(t + code.substring(first.end));
      } else {
        _set(t.substring(0, _segmentStart(t)) + code); // replaces the last part
      }
    } else if (last.kind == first.kind && last.kind != 'sign') {
      _set(t.substring(0, last.start) + code + t.substring(last.end)); // same table: (46) -> (460)
    } else {
      _set(t + code); // an auxiliary is added: 616 + (460) = 616(460)
    }
    _afterSign = false;
  }

  /// A class written with "..." stands for a whole table: "=...-23" (Living languages) is "-23" added to a
  /// language. If the number already has a part of that table (a language "=134.2"), the rest is added right
  /// after it: 811=134.2 -> 811=134.2-23. If not, the whole pattern is added with "..." selected, so typing
  /// the language replaces it.
  void _onPattern(String node) {
    final i = node.indexOf('...');
    final prefix = node.substring(0, i); // "="
    final rest = node.substring(i + 3); // "-23"
    final t = _number.text.trimRight();
    UdcPiece? host;
    if (prefix.isNotEmpty) {
      for (final p in lexUdc(t)) {
        if (p.kind != 'sign' && p.text.startsWith(prefix)) host = p;
      }
    }
    if (host != null && !_afterSign) {
      final text = t.substring(0, host.end) + rest + t.substring(host.end);
      _number.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: host.end + rest.length));
    } else {
      final start = t.length + i;
      _number.value =
          TextEditingValue(text: t + node, selection: TextSelection(baseOffset: start, extentOffset: start + 3));
    }
    _afterSign = false;
  }

  void _onSign(String sign) {
    var t = _number.text.trimRight();
    if (t.isEmpty && sign != '[') return;
    final parts = lexUdc(t);
    if (parts.isNotEmpty && parts.last.kind == 'sign' && parts.last.text != ']' && sign != '[') {
      t = t.substring(0, parts.last.start); // a sign right after another one replaces it
    }
    setState(() {
      _set(t + sign);
      _afterSign = sign != ']';
    });
  }

  void _backspace() {
    final t = _number.text.trimRight();
    final parts = lexUdc(t);
    setState(() {
      if (parts.isEmpty) {
        _set('');
      } else {
        _set(t.substring(0, parts.last.start));
      }
      _afterSign = _endsWithSign(_number.text);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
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
        tooltip: tr('Remove the last part'),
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

    return Column(children: [
      PaneHeader(icon: Icons.construction_outlined, title: tr('Number builder'), actions: [
        SmallIconButton(icon: Icons.help_outline, tooltip: tr('Help'), onPressed: () => showUdcHelp(context)),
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
          onPressed: () => setState(_expanded.clear),
        ),
      ]),
      Padding(
        // the same space above (to the title) and below (to the tree)
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: SearchBox(
          controller: _filter,
          height: h,
          hints: [tr('Find in the tree (number or name)')],
          onSubmitted: () {},
        ),
      ),
      Expanded(
        child: Container(
          color: cs.surfaceContainerLowest,
          child: UdcTreeView(
            index: s.udc,
            expanded: _expanded,
            selected: _selected,
            lang: s.udcLang,
            filter: _filter.text,
            showUnclassified: false,
            onSelect: _onClass,
            onToggle: (c) => setState(() {
              if (!_expanded.remove(c)) _expanded.add(c);
            }),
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
