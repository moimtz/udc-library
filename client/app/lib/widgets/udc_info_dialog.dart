import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/models.dart';
import '../core/query.dart';
import '../core/theme.dart';
import 'highlight_text.dart';
import 'rich_note.dart';

/// Information window of a UDC class: scope note, application note, information note, including,
/// examples of combination and "see also". Also used for informative nodes
/// (e.g. "INFORMATION ON SPECIAL AUXILIARY TABLES").
/// [note]: a line under the title about how the class is used, e.g. the range it ends ("517.2 to 517.3").
/// [highlight]: the search it was opened from (the tree of the Number builder): its terms are painted in the window.
Future<void> showUdcInfo(BuildContext context, String code, {String? note, ParsedQuery? highlight}) {
  final patterns = [for (final t in highlight?.terms() ?? const <QueryTerm>[]) t.wordRegExp];
  return showDialog<void>(
      context: context,
      builder: (_) => SearchMarks(patterns: patterns, child: _UdcInfoDialog(code: code, note: note)));
}

/// Window of a cancelled notation: when it was cancelled, its old label and the classes that replace it.
Future<void> showCancelledInfo(BuildContext context, String code) {
  return showDialog<void>(context: context, builder: (_) => _CancelledDialog(code: code));
}

class _UdcInfoDialog extends StatefulWidget {
  final String code;
  final String? note;
  const _UdcInfoDialog({required this.code, this.note});

  @override
  State<_UdcInfoDialog> createState() => _UdcInfoDialogState();
}

class _UdcInfoDialogState extends State<_UdcInfoDialog> {
  final List<String> _history = []; // classes visited through "See also"
  late String _code;
  late Future<UdcNodeInfo> _future;

  @override
  void initState() {
    super.initState();
    _code = widget.code;
    _load();
  }

  void _load() => _future = context.read<AppState>().api.udcNode(_code);

  void _open(String code) => setState(() {
        _history.add(_code);
        _code = code;
        _load();
      });

  void _back() => setState(() {
        _code = _history.removeLast();
        _load();
      });

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final lang = s.udcLang;
    final cs = Theme.of(context).colorScheme;
    final node = s.udc.byCode[_code];
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 720),
        child: FutureBuilder<UdcNodeInfo>(
          future: _future,
          builder: (context, snap) {
            final info = snap.data;
            final code = info == null ? (node?.displayCode ?? _code) : (info.type == 'heading' ? '' : info.code);
            final title = info?.label(lang) ?? node?.label(lang) ?? '';
            return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                // icon, title and close button centred on the same line
                child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                  if (_history.isNotEmpty)
                    IconButton(tooltip: tr('Back'), icon: const Icon(Icons.arrow_back), onPressed: _back)
                  else
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Icon(Icons.info_outline),
                    ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
                      child: Text.rich(
                        TextSpan(children: [
                          if (code.isNotEmpty) ...[
                            WidgetSpan(
                                alignment: PlaceholderAlignment.middle, child: InlineCode(code, fontSize: kInfoFontSize)),
                            const TextSpan(text: '  '),
                          ],
                          ...markedSpans(context, title),
                        ]),
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                  IconButton(
                      tooltip: tr('Close'), icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ]),
              ),
              if (info != null && info.path.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8), // right under the title
                  // each step opens its class
                  child: Text.rich(
                    TextSpan(children: [
                      for (var i = 0; i < info.path.length; i++) ...[
                        if (i > 0) const TextSpan(text: ' › '),
                        WidgetSpan(
                          alignment: PlaceholderAlignment.baseline,
                          baseline: TextBaseline.alphabetic,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              onTap: () => _open(info.path[i].code),
                              child: Text.rich(
                                TextSpan(children: markedSpans(context, info.path[i].label(lang))),
                                style: TextStyle(
                                    fontSize: kFsSmall,
                                    color: cs.onSurfaceVariant,
                                    decoration: TextDecoration.underline,
                                    decorationColor: cs.onSurfaceVariant.withValues(alpha: 0.4)),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ]),
                    style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              if (widget.note != null && _history.isEmpty) // only for the class it was opened for
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(tr('Range: {r}', {'r': widget.note!}),
                      style: TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600, color: cs.primary)),
                ),
              const Divider(height: 1),
              Flexible(child: _body(context, snap, lang)),
            ]);
          },
        ),
      ),
    );
  }

  Widget _body(BuildContext context, AsyncSnapshot<UdcNodeInfo> snap, String lang) {
    if (snap.connectionState != ConnectionState.done) {
      return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
    }
    if (snap.hasError) {
      final e = snap.error;
      final msg = e is ApiException && e.isNetwork
          ? tr('The server cannot be reached. Class notes are only available online.')
          : tr('$e');
      return Padding(padding: const EdgeInsets.all(24), child: Text(msg));
    }
    final info = snap.data!;
    if (info.isEmpty) {
      return Padding(
          padding: const EdgeInsets.all(24), child: Text(tr('There is no additional information for this class.')));
    }
    final scope = UdcNodeInfo.inLang(info.scope, lang);
    final app = UdcNodeInfo.inLang(info.app, lang);
    final infoNote = UdcNodeInfo.inLang(info.info, lang);
    final including = UdcNodeInfo.inLang(info.including, lang);
    final examples = UdcNodeInfo.inLang(info.examples, lang);
    return SelectionArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
        children: [
          if (scope.isNotEmpty) _Section(tr('Scope note'), Icons.crop_free, [for (final t in scope) _Para(t, _open)]),
          if (app.isNotEmpty)
            _Section(tr('Application note'), Icons.build_outlined, [for (final t in app) _Para(t, _open)]),
          if (infoNote.isNotEmpty)
            _Section(tr('Information note'), Icons.lightbulb_outline, [for (final t in infoNote) _Para(t, _open)]),
          if (including.isNotEmpty)
            _Section(tr('Including'), Icons.crop_square, [for (final t in including) _Para(t, _open)]),
          if (examples.isNotEmpty)
            _Section(tr('Examples of combination'), Icons.join_inner, [for (final x in examples) _ExampleRow(x, _open)]),
          if (info.replaces.isNotEmpty || info.earlier.isNotEmpty) _moreInfo(context, info, lang),
          if (info.related.isNotEmpty)
            // tags straight on the window (no grey box), side by side
            _Section(tr('See also'), Icons.arrow_forward, plain: true, [
              Wrap(spacing: 6, runSpacing: 6, children: [
                for (final r in info.related)
                  _LinkChip('${r.code}  ${r.label(lang)}',
                      tooltip: tr('Show the information of {c}', {'c': r.code}), onTap: () => _open(r.code)),
              ]),
            ]),
        ],
      ),
    );
  }

  /// "More info": cancelled classes now classed here and earlier meanings of this notation. Collapsed unless
  /// it is the only information of the class.
  Widget _moreInfo(BuildContext context, UdcNodeInfo info, String lang) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: !info.hasNotes,
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(top: 8), // same width as the other sections, a bit more air
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          title: Text(tr('More info'), style: TextStyle(fontWeight: FontWeight.w700, color: cs.primary)),
          subtitle: Text(
            [
              if (info.replaces.isNotEmpty) tr('{n} cancelled class(es) now classed here', {'n': info.replaces.length}),
              if (info.earlier.isNotEmpty) tr('notation used before with another meaning'),
            ].join(' · '),
            style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant),
          ),
          children: [
            if (info.earlier.isNotEmpty)
              _Section(tr('Earlier meaning of this notation'), Icons.history, [
                for (final c in info.earlier)
                  _CancellationView(c, lang: lang, onOpen: (code) => _open(code), showCode: false),
              ]),
            if (info.replaces.isNotEmpty)
              _Section(tr('Replaces cancelled classes'), Icons.history_toggle_off, [
                for (final r in info.replaces)
                  InkWell(
                    onTap: () => showCancelledInfo(context, r.code),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        ConstrainedBox(
                          constraints: const BoxConstraints(minWidth: 72),
                          child: Padding(
                            padding: const EdgeInsets.only(right: 12),
                            child: Text(r.code,
                                style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: cs.onSurfaceVariant,
                                    fontStyle: FontStyle.italic,
                                    decoration: TextDecoration.lineThrough)),
                          ),
                        ),
                        // cancelled: grey, like the cancelled notations of the tree
                        Expanded(
                            child: Text('${r.label}  ${cancelledWhen(r.year, r.ec)}',
                                style: TextStyle(color: cs.onSurfaceVariant, fontStyle: FontStyle.italic))),
                      ]),
                    ),
                  ),
              ]),
          ],
        ),
      ),
    );
  }
}

/// One cancellation: "cancelled [2011, E&C33]", old label, including, note and the replacing classes.
class _CancellationView extends StatelessWidget {
  final UdcCancellation c;
  final String lang;
  final void Function(String code) onOpen; // opens a replacing class
  final bool showCode;
  const _CancellationView(this.c, {required this.lang, required this.onOpen, this.showCode = true});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${showCode ? '${c.code}  ' : ''}${tr('cancelled')} ${c.when}',
            style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
        const SizedBox(height: 2),
        Text(c.label, style: TextStyle(height: 1.35, color: cs.onSurfaceVariant, fontStyle: FontStyle.italic)), // cancelled: grey, slanted
        if (c.including.isNotEmpty)
          Text('${tr('Including')}: ${c.including}', style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
        const SizedBox(height: 6),
        if (c.replacedBy.isEmpty)
          Text(c.note.isEmpty ? tr('No replacement') : tr(c.note), style: TextStyle(color: cs.onSurfaceVariant))
        else
          Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(tr('Replaced by'), style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
            for (final r in c.replacedBy)
              r.exists
                  ? _LinkChip('${r.code}  ${r.label(lang)}',
                      tooltip: tr('Show the information of {c}', {'c': r.code}), onTap: () => onOpen(r.code))
                  : _LinkChip(r.code), // a combination, or a class not in this tree
          ]),
        if (c.replacedBy.isNotEmpty && c.note.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(c.note, style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
          ),
      ]),
    );
  }
}

class _CancelledDialog extends StatefulWidget {
  final String code;
  const _CancelledDialog({required this.code});

  @override
  State<_CancelledDialog> createState() => _CancelledDialogState();
}

class _CancelledDialogState extends State<_CancelledDialog> {
  late Future<List<UdcCancellation>> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<AppState>().api.udcCancelled(widget.code);
  }

  @override
  Widget build(BuildContext context) {
    final lang = context.watch<AppState>().udcLang;
    final cs = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 8, 6),
            child: Row(children: [
              Icon(Icons.history, color: cs.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: '${widget.code}  ',
                        style: TextStyle(
                            fontWeight: FontWeight.w700,
                            color: cs.onSurfaceVariant,
                            decoration: TextDecoration.lineThrough)),
                    TextSpan(text: tr('Cancelled notation')),
                  ]),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
            ]),
          ),
          const Divider(height: 1),
          Flexible(
            child: FutureBuilder<List<UdcCancellation>>(
              future: _future,
              builder: (context, snap) {
                if (snap.connectionState != ConnectionState.done) {
                  return const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()));
                }
                if (snap.hasError) {
                  final e = snap.error;
                  return Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(e is ApiException && e.isNetwork
                        ? tr('The server cannot be reached. This information is only available online.')
                        : tr('$e')),
                  );
                }
                return SelectionArea(
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                    children: [
                      for (final c in snap.data!)
                        _CancellationView(c,
                            lang: lang, showCode: false, onOpen: (code) => showUdcInfo(context, code)),
                      Text(tr('Do not use a cancelled notation for new items; use one of the replacing classes.'),
                          style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
                    ],
                  ),
                );
              },
            ),
          ),
        ]),
      ),
    );
  }
}

/// A section of the information window: coloured title with an icon, the text in a soft card.
class _Section extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;
  final bool plain; // without the soft card (See also: tags straight on the window)
  const _Section(this.title, this.icon, this.children, {this.plain = false});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, size: 16, color: cs.primary),
          const SizedBox(width: 6),
          Text(title.toUpperCase(),
              style: TextStyle(
                  fontSize: kFsSmall, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: cs.primary)),
        ]),
        const SizedBox(height: 6),
        if (plain)
          ...children
        else
          Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
          decoration: BoxDecoration(
            color: cs.surfaceContainerLow,
            borderRadius: BorderRadius.circular(kRadius),
            border: Border(left: BorderSide(color: cs.primary.withValues(alpha: 0.5), width: 3)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
      ]),
    );
  }
}

/// A small tag with a class: rounded frame, text centred both ways. [onTap] null = not a link (grey).
class _LinkChip extends StatelessWidget {
  final String text;
  final String? tooltip;
  final VoidCallback? onTap;
  const _LinkChip(this.text, {this.tooltip, this.onTap});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final chip = Material(
      color: cs.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(kRadius), side: BorderSide(color: cs.outlineVariant)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          child: Text(text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: kFsSmall, height: 1.2, color: onTap == null ? cs.onSurfaceVariant : cs.onSurface)),
        ),
      ),
    );
    return tooltip == null ? chip : Tooltip(message: tooltip!, child: chip);
  }
}

/// A note: split where it enumerates ("A.", "(a)"), notations painted and tappable (see rich_note.dart).
class _Para extends StatelessWidget {
  final String text;
  final void Function(String code) onOpen;
  const _Para(this.text, this.onOpen);

  @override
  Widget build(BuildContext context) {
    final index = context.read<AppState>().udc;
    return RichNote(text, exists: (c) => index.byCode.containsKey(c), onCode: onOpen);
  }
}

/// "◇ 330.322.014.3   Net investment" (the code opens its class when it is one of the tree)
class _ExampleRow extends StatelessWidget {
  final UdcExample x;
  final void Function(String code) onOpen;
  const _ExampleRow(this.x, this.onOpen);

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tree = udcTreeCode(x.code);
    final exists = context.read<AppState>().udc.byCode.containsKey(tree);
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('◇ ', style: TextStyle(color: cs.onSurfaceVariant)),
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 96),
          child: Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1,
              child: InlineCode(x.code, onTap: exists ? () => onOpen(tree) : null),
            ),
          ),
        ),
        Expanded(child: Text.rich(TextSpan(children: markedSpans(context, x.label)))),
      ]),
    );
  }
}
