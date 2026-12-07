import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/actions.dart';
import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../widgets/compact_dropdown.dart';
import '../widgets/item_tile.dart';
import '../widgets/search_panel.dart';
import '../widgets/udc_builder.dart' show TermChip, applyAfterFocus;
import '../widgets/udc_help.dart';
import '../widgets/udc_tree_view.dart';
import 'admin.dart';
import 'item_form.dart';
import 'settings.dart';
import 'trash.dart';

/// Main screen.
///  - Wide (laptop, tablet in landscape): search panel + UDC tree on the left, results on the right. The left
///    pane starts as wide as the search panel (from "UDC number" to "Search", same margin on both sides);
///    drag the divider to change it, double-click it to go back.
///  - Narrow (phone): search panel + tree; "Search" slides the results in from the right (back = return).
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final wide = MediaQuery.sizeOf(context).width >= kWideLayout;
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('UDC Library')),
        toolbarHeight: 46,
        actions: [
          // until the server answers (also right after starting: the screen does not wait for it)
          if (s.offline)
            TextButton.icon(
              onPressed: s.connecting ? null : s.reconnect,
              icon: s.connecting
                  ? const SizedBox.square(dimension: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.cloud_off, size: 18),
              label: Text(s.connecting ? tr('Connecting...') : tr('Offline - reconnect')),
            ),
          IconButton(
            tooltip: tr('Refresh'),
            icon: const Icon(Icons.refresh),
            onPressed: s.connecting ? null : (s.offline ? s.reconnect : s.refreshAfterChange),
          ),
        ],
      ),
      drawer: SideMenu(parentContext: context, wide: wide),
      body: wide ? const _WideBody() : _TreePane(onSearched: () => openResultsPage(context)),
    );
  }
}

/// Phone: the results as a page that slides in from the right.
void openResultsPage(BuildContext context) {
  if (MediaQuery.sizeOf(context).width >= kWideLayout) return;
  Navigator.of(context).push(PageRouteBuilder(
    transitionDuration: const Duration(milliseconds: 260),
    reverseTransitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (_, __, ___) => const _ResultsPage(),
    transitionsBuilder: (_, anim, __, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero)
          .animate(CurvedAnimation(parent: anim, curve: Curves.easeOutCubic)),
      child: child,
    ),
  ));
}

class _ResultsPage extends StatelessWidget {
  const _ResultsPage();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(tr('Results')), toolbarHeight: 46),
        body: const _ResultsPane(),
      );
}

/// Android (a phone turned sideways, a tablet): the screen is split in two halves every time it turns; the divider
/// can still be dragged, but the width is not kept (a new size of the screen goes back to halves). Elsewhere the
/// tree starts as wide as the search panel and the width dragged is saved.
class _WideBody extends StatefulWidget {
  const _WideBody();

  @override
  State<_WideBody> createState() => _WideBodyState();
}

class _WideBodyState extends State<_WideBody> {
  double? _width; // Android: the width dragged ...
  double? _for; // ... for this width of the screen

  static bool get _halves => defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return LayoutBuilder(builder: (context, c) {
      double fit(double w) => w.clamp(c.maxWidth * kTreeMin, c.maxWidth * kTreeMax).toDouble();
      if (_halves) {
        final treeW = fit(_for == c.maxWidth ? _width ?? c.maxWidth / 2 : c.maxWidth / 2);
        return _split(
          treeW,
          onDrag: (dx) => setState(() {
            _width = fit(treeW + dx);
            _for = c.maxWidth;
          }),
          onEnd: () {},
          onReset: () => setState(() => _width = null),
        );
      }
      final treeW = fit(s.treeWidth ?? SearchPanel.naturalWidth(context));
      return _split(
        treeW,
        onDrag: (dx) => s.previewTreeWidth(fit(treeW + dx)),
        onEnd: () => s.setTreeWidth(s.treeWidth),
        onReset: () => s.setTreeWidth(null),
      );
    });
  }

  Widget _split(double treeW,
          {required ValueChanged<double> onDrag, required VoidCallback onEnd, required VoidCallback onReset}) =>
      Row(children: [
        SizedBox(width: treeW, child: const _TreePane(withSearch: true)),
        _DragDivider(onDrag: onDrag, onEnd: onEnd, onReset: onReset),
        const Expanded(child: _ResultsPane()),
      ]);
}

/// The vertical line between tree and results; drag it to change their widths.
class _DragDivider extends StatelessWidget {
  final ValueChanged<double> onDrag;
  final VoidCallback onEnd;
  final VoidCallback onReset; // double click: back to the width of the search panel
  const _DragDivider({required this.onDrag, required this.onEnd, required this.onReset});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
        onHorizontalDragEnd: (_) => onEnd(),
        onDoubleTap: onReset,
        child: SizedBox(
          width: 7,
          child: Center(child: Container(width: 1, color: cs.outlineVariant)),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------- side menu
class SideMenu extends StatelessWidget {
  final BuildContext parentContext;
  final bool wide;
  const SideMenu({super.key, required this.parentContext, required this.wide});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;

    void go(VoidCallback fn) {
      Navigator.pop(context);
      fn();
    }

    return Drawer(
      child: SafeArea(
        child: ListView(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('UDC Library'), style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 2),
              Text('${s.user?.username ?? ''}  (${tr(s.user?.role ?? '')})', style: TextStyle(color: cs.onSurfaceVariant)),
            ]),
          ),
          if (s.user?.canEdit ?? false)
            ListTile(
              leading: const Icon(Icons.add_circle_outline),
              title: Text(tr('Add files')),
              enabled: !s.offline,
              onTap: () => go(() => addFilesFlow(parentContext)),
            ),
          ListTile(
            leading: const Icon(Icons.library_books_outlined),
            title: Text(tr('Library')),
            onTap: () => go(() {
              s.offline ? s.reconnect() : s.showLibrary();
              openResultsPage(parentContext);
            }),
          ),
          ListTile(
            leading: const Icon(Icons.download_done),
            title: Text(tr('Saved on this device')),
            // the items listed by that screen (the supplementary files saved are not items of their own)
            subtitle: Text(tr('{n} files', {'n': s.cache.items.length})),
            onTap: () => go(() {
              s.showDownloaded();
              openResultsPage(parentContext);
            }),
          ),
          if (s.user?.canEdit ?? false)
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(tr('Trash')),
              enabled: !s.offline,
              onTap: () => go(() => Navigator.push(parentContext, MaterialPageRoute(builder: (_) => const TrashScreen()))),
            ),
          if (s.user?.isAdmin ?? false)
            ListTile(
              leading: const Icon(Icons.admin_panel_settings_outlined),
              title: Text(tr('Users')),
              enabled: !s.offline,
              onTap: () => go(() => Navigator.push(parentContext, MaterialPageRoute(builder: (_) => const AdminScreen()))),
            ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.settings_outlined),
            title: Text(tr('Settings')),
            onTap: () => go(() => Navigator.push(parentContext, MaterialPageRoute(builder: (_) => const SettingsScreen()))),
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(tr('About')),
            onTap: () => go(() => showAppAbout(parentContext)),
          ),
          ListTile(
            leading: const Icon(Icons.logout),
            title: Text(tr('Sign out')),
            onTap: () => go(s.logout),
          ),
        ]),
      ),
    );
  }
}

/// "About": the same look as the other windows (header with icon, title and close; text; buttons below).
Future<void> showAppAbout(BuildContext context) => showDialog<void>(
      context: context,
      builder: (ctx) {
        final cs = Theme.of(ctx).colorScheme;
        return Dialog(
          insetPadding: const EdgeInsets.all(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Row(children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Icon(Icons.local_library_outlined, color: cs.primary),
                  ),
                  Expanded(
                    child: Text.rich(
                      TextSpan(children: [
                        TextSpan(text: tr('UDC Library')),
                        TextSpan(
                            text: '   ${tr('version {v}', {'v': kAppVersion})}',
                            style: TextStyle(fontSize: kFsSmall, color: cs.onSurfaceVariant)),
                      ]),
                      style: Theme.of(ctx).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(tooltip: tr('Close'), icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx)),
                ]),
              ),
              const Divider(height: 16),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(tr('A library of PDF files organised with the Universal Decimal Classification.'),
                      style: const TextStyle(fontSize: kInfoFontSize, height: 1.4)),
                  const SizedBox(height: 12),
                  Text(tr('UDC data').toUpperCase(),
                      style: TextStyle(
                          fontSize: kFsSmall, fontWeight: FontWeight.w800, letterSpacing: 0.8, color: cs.primary)),
                  const SizedBox(height: 6),
                  Text(
                      tr('Multilingual Universal Decimal Classification Summary (UDCC Publication No. 088). '
                          'Copyright: UDC Consortium, 2013. Released for use and distribution under the '
                          'Creative Commons Attribution Share Alike 3.0 license.'),
                      style: TextStyle(fontSize: kFsBody, height: 1.4, color: cs.onSurfaceVariant)),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                  OutlinedButton(
                    onPressed: () => showLicensePage(
                        context: ctx, applicationName: tr('UDC Library'), applicationVersion: kAppVersion),
                    child: Text(tr('Licenses of the components')),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(tr('Close'))),
                ]),
              ),
            ]),
          ),
        );
      },
    );

// ---------------------------------------------------------------------- tree pane
/// Search panel on top and the UDC tree below. [onSearched] (phone) = slide to the results.
class _TreePane extends StatelessWidget {
  final VoidCallback? onSearched;
  final bool withSearch;
  const _TreePane({this.onSearched, this.withSearch = true});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final faint = cs.onSurfaceVariant.withValues(alpha: 0.6);
    return Column(children: [
      if (withSearch) SearchPanel(onSearched: onSearched),
      PaneHeader(icon: Icons.account_tree_outlined, title: tr('UDC tree'), actions: [
        // the same colour as the (?) of the search panel; "Collapse all" faint, as the fold button of the panel
        SmallIconButton(
            icon: Icons.help_outline, tooltip: tr('UDC numbers'), onPressed: () => showHelp(context, HelpTopic.udc)),
        SmallIconButton(icon: Icons.unfold_less, tooltip: tr('Collapse all'), color: faint, onPressed: s.collapseAll),
      ]),
      Expanded(
        child: Container(
          color: cs.surfaceContainerLowest,
          child: UdcTreeView(
            index: s.udc,
            expanded: s.expanded,
            selected: s.treeSelection,
            lang: s.udcLang,
            // search panel open: the class goes into the "UDC number" box (built as in the Number builder) and
            // nothing is searched yet; folded: it is searched at once ("Unclassified" always is)
            onSelect: (code) {
              if (code == 'none' || s.searchCollapsed || !withSearch) {
                s.selectNode(code);
                onSearched?.call();
              } else {
                applyAfterFocus(() => s.putNodeInBox(code), unfocus: true);
              }
            },
            onToggle: s.toggleExpanded,
          ),
        ),
      ),
    ]);
  }
}

// ---------------------------------------------------------------------- results pane
class _ResultsPane extends StatelessWidget {
  const _ResultsPane();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final heading = s.downloadedMode
        ? tr('Saved on this device: {n}', {'n': s.total})
        : (s.loading ? tr('Searching...') : tr(s.total == 1 ? '{n} result' : '{n} results', {'n': s.total}));
    final n = s.selectedIds.length;
    final shown = s.shownResults;
    final all = shown.isNotEmpty && n == shown.length;
    final chips = s.hasTextChips && !s.loading;

    return Column(children: [
      if (s.offline)
        Container(
          width: double.infinity,
          color: cs.tertiaryContainer,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          child: Text(
              s.connecting
                  ? tr('Connecting to the server... Meanwhile, the files saved on this device.')
                  : tr('The server is unreachable. Showing files saved on this device.'),
              style: TextStyle(color: cs.onTertiaryContainer)),
        ),
      Padding(
        // 16 = card margin + card padding: the check box lines up with the check boxes of the cards
        padding: _headerPadding,
        child: LayoutBuilder(builder: (context, c) {
          final selected = tr('{n} selected', {'n': n});
          // the buttons go on the line of "n selected" when they fit (with room for the bar); if not, below
          // the buttons stay on the line of "n selected" while the empty space between the bar and the first
          // button is at least kSelectionBarGap (the same distance as from the text to the bar); below that they
          // go to the next line. Line: check box + 10 + text + gap + bar (1) + gap + buttons.
          final inline = n > 0 &&
              c.maxWidth >=
                  (18 * kCheckScale + 4) +
                      10 +
                      _textWidth(context, selected, Theme.of(context).textTheme.titleSmall) +
                      kSelectionBarGap +
                      1 +
                      kSelectionBarGap +
                      _SelectionBar.widthOf(context);
          return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Tooltip(
                message: all ? tr('Select none') : tr('Select all'),
                child: SmallCheckbox(
                  value: n == 0 ? false : (all ? true : null),
                  tristate: true,
                  onChanged: shown.isEmpty ? null : (_) => s.selectAll(!all),
                ),
              ),
              const SizedBox(width: 10),
              if (n == 0) ...[
                Expanded(
                  child: Text(heading,
                      maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.titleSmall),
                ),
                // at the right edge; shrinks (with ...) when the pane is narrow
                if (!s.downloadedMode)
                  ConstrainedBox(constraints: BoxConstraints(maxWidth: c.maxWidth * 0.6), child: const _SortSelector()),
              ] else ...[
                Text(selected, style: Theme.of(context).textTheme.titleSmall),
                if (inline) ...[
                  // the thin bar a fixed distance after "n selected" (kSelectionBarGap); then empty up to the buttons
                  const SizedBox(width: kSelectionBarGap),
                  Container(width: 1, height: 22, color: Theme.of(context).colorScheme.outlineVariant),
                  const Spacer(),
                  const _SelectionBar(),
                ] else
                  const Spacer(),
              ],
            ]),
            // the chips of the OR; when the buttons of the selection go below (phone, narrow window), the chips
            // come first and a thin line (kResultsLineWidth of the pane, padding included) separates them from the buttons
            if (chips) const Padding(padding: EdgeInsets.only(top: 6), child: _TextChips()),
            if (n > 0 && !inline) ...[
              if (chips)
                _PaneLine(inner: c.maxWidth)
              else
                const SizedBox(height: 6),
              const Align(alignment: Alignment.centerRight, child: _SelectionBar(wrap: true)),
            ],
          ]);
        }),
      ),
      if (s.loading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
      Expanded(child: _results(context, s)),
    ]);
  }

  Widget _results(BuildContext context, AppState s) {
    final cs = Theme.of(context).colorScheme;
    if (s.error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(s.error!, textAlign: TextAlign.center, style: TextStyle(color: cs.error)),
            const SizedBox(height: 12),
            OutlinedButton(onPressed: s.runQuery, child: Text(tr('Try again'))),
          ]),
        ),
      );
    }
    if (s.results.isEmpty && !s.loading) {
      final empty = s.searchController.text.trim().isEmpty && s.udcController.text.trim().isEmpty && !s.unclassified;
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            s.downloadedMode
                ? tr('Nothing is saved on this device yet. Open a file or choose "Keep offline".')
                : empty
                    ? (s.user?.canEdit ?? false
                        ? tr('The library is empty. Open the menu and choose "Add files".')
                        : tr('The library is empty.'))
                    : tr('No results. Change the search or tick fewer options.'),
            textAlign: TextAlign.center,
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16, top: 2),
      itemCount: s.shownResults.length,
      itemBuilder: (_, i) {
        final item = s.shownResults[i];
        return ItemTile(key: ValueKey(item.id), item: item);
      },
    );
  }
}

/// Above the results, when the text searched has OR: "All" and one chip per alternative, as typed, with how many
/// results match it (the same chips as the tree search of the Number builder). A chip lists only its results and
/// paints only its terms; again (or "All"), every result.
class _TextChips extends StatelessWidget {
  const _TextChips();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final alts = s.searchedAlternatives;
    // from the left edge of the check boxes, as the line above
    return Align(
      alignment: Alignment.centerLeft,
      child: Wrap(spacing: 6, runSpacing: 4, children: [
        TermChip(label: tr('All'), count: s.results.length, on: s.textChip == null, onTap: () => s.chooseTextChip(null)),
        for (var k = 0; k < alts.length; k++)
          TermChip(label: alts[k].label(), count: s.chipCount(k), on: s.textChip == k, onTap: () => s.chooseTextChip(k)),
      ]),
    );
  }
}

/// Order of the results, in a frame: [Title v] [up/down].
class _SortSelector extends StatelessWidget {
  const _SortSelector();

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    return Framed(
      padding: const EdgeInsets.only(left: 10, right: 2),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Flexible(
          child: Text('${tr('Sort')}:',
              maxLines: 1,
              overflow: TextOverflow.clip,
              softWrap: false,
              style: TextStyle(fontSize: kFsSmall, color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ),
        const SizedBox(width: 4),
        Flexible(
            child: CompactDropdown<String>(
          value: s.sort,
          options: [
            Opt('title', tr('Title')),
            Opt('author', tr('Author')),
            Opt('year', tr('Year')),
            Opt('added', tr('Date added')),
          ],
          onChanged: (v) => s.setSort(v, s.ascending),
        )),
        SmallIconButton(
          tooltip: s.ascending ? tr('Ascending') : tr('Descending'),
          icon: s.ascending ? Icons.arrow_upward : Icons.arrow_downward,
          onPressed: () => s.setSort(s.sort, !s.ascending),
        ),
      ]),
    );
  }
}

/// Actions on the ticked items.
double _textWidth(BuildContext context, String text, TextStyle? style) => (TextPainter(
        text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
        textDirection: TextDirection.ltr,
        textScaler: MediaQuery.textScalerOf(context))
      ..layout())
    .width;

/// The buttons for the ticked items, right-aligned: on the line of "n selected" or, when the pane is narrow,
/// on the next one ([wrap]: they may take several lines).
class _SelectionBar extends StatelessWidget {
  final bool wrap;
  const _SelectionBar({this.wrap = false});

  static const _gap = 8.0;

  /// (text, has an icon) of each button, in order.
  static List<(String, bool)> _labels(BuildContext context) {
    final s = context.read<AppState>();
    return [
      (tr('Keep offline'), true),
      (tr('Remove from this device'), true),
      if ((s.user?.canEdit ?? false) && !s.offline) (tr('Move to trash'), true),
      (tr('Clear selection'), false),
    ];
  }

  /// Width the buttons need on one line: padding 12 + icon 16 + 8 + text + 12 (theme.dart), and the gaps.
  static double widthOf(BuildContext context) {
    // the buttons' own text style (the header's one has letter spacing, which made them look wider)
    const style = TextStyle(fontSize: kFsSmall, fontWeight: FontWeight.w600, letterSpacing: 0);
    final labels = _labels(context);
    var w = _gap * (labels.length - 1);
    for (final (text, icon) in labels) {
      w += 24 + (icon ? 24 : 0) + _textWidth(context, text, style).ceilToDouble();
    }
    return w;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final canEdit = (s.user?.canEdit ?? false) && !s.offline;
    final buttons = <Widget>[
      OutlinedButton.icon(
        onPressed: () => bulkPin(context, s.selectedItems, true),
        icon: const Icon(Icons.offline_pin_outlined, size: 16),
        label: Text(tr('Keep offline')),
      ),
      OutlinedButton.icon(
        style: cancelButton(context),
        onPressed: () => bulkPin(context, s.selectedItems, false),
        icon: const Icon(Icons.phonelink_erase_outlined, size: 16),
        label: Text(tr('Remove from this device')),
      ),
      if (canEdit)
        OutlinedButton.icon(
          onPressed: () => bulkTrashFlow(context, s.selectedItems),
          style: OutlinedButton.styleFrom(foregroundColor: cs.error, iconColor: cs.error),
          icon: const Icon(Icons.delete_outline, size: 16),
          label: Text(tr('Move to trash')),
        ),
      TextButton(style: cancelButton(context), onPressed: () => s.selectAll(false), child: Text(tr('Clear selection'))),
    ];
    if (wrap) {
      return Wrap(
          alignment: WrapAlignment.end, spacing: _gap, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center,
          children: buttons);
    }
    return Row(mainAxisSize: MainAxisSize.min, children: [
      for (var i = 0; i < buttons.length; i++) ...[if (i > 0) const SizedBox(width: _gap), buttons[i]],
    ]);
  }
}

/// The padding of the header of the results (check box, "n selected", chips, buttons).
const _headerPadding = EdgeInsets.fromLTRB(16, 6, 10, 4);

/// The part of the width of the results pane taken by the line between the chips and the selection buttons.
const kResultsLineWidth = 0.96;

/// A thin horizontal line across [widthFactor] of the whole results pane, centered on it: it reaches into the
/// header padding ([inner] is the width inside that padding).
class _PaneLine extends StatelessWidget {
  static const widthFactor = kResultsLineWidth;
  static const height = 13.0; // the space it takes; the line is in the middle
  static const thickness = 1.0;
  final double inner;
  const _PaneLine({required this.inner});

  @override
  Widget build(BuildContext context) {
    final full = inner + _headerPadding.horizontal;
    final width = full * widthFactor;
    return SizedBox(
      height: height,
      child: OverflowBox(
        alignment: Alignment.centerLeft,
        minWidth: width,
        maxWidth: width,
        child: Transform.translate(
          offset: Offset((full - width) / 2 - _headerPadding.left, 0),
          child: const Divider(height: height, thickness: thickness),
        ),
      ),
    );
  }
}
