import 'package:flutter/material.dart';

import '../core/i18n.dart';
import '../core/theme.dart';

/// One option of a [CompactDropdown]: value, text and an optional tooltip.
class Opt<T> {
  final T value;
  final String text;
  final String? tip;
  final Widget? leading; // e.g. colour dots of a palette
  const Opt(this.value, this.text, {this.tip, this.leading});
}

/// Dropdown with the options close together (Flutter's DropdownButton forces 48 px per option).
/// Used for Sort, Language, Cache size, Item type, Role...
///
/// With [label] it looks like a form box (label on the border); without it, it is plain text + arrow
/// (for use inside a [Framed] or a list tile).
class CompactDropdown<T> extends StatelessWidget {
  final T? value;
  final List<Opt<T>> options;
  final ValueChanged<T>? onChanged; // null = disabled
  final String? label;
  final Widget? suffix; // e.g. a help icon inside the box
  final bool onlyLeading; // the closed box shows only the option's leading widget (e.g. colours), not its text

  const CompactDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.label,
    this.suffix,
    this.onlyLeading = false,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final current = options.where((o) => o.value == value).firstOrNull;
    final enabled = onChanged != null;
    return MenuAnchor(
      style: const MenuStyle(maximumSize: WidgetStatePropertyAll(Size(380, 440))),
      menuChildren: [
        for (final o in options)
          _wrapTip(
            o.tip,
            MenuItemButton(
              leadingIcon: o.leading,
              onPressed: () => onChanged?.call(o.value),
              child: Text(o.text,
                  style: o.value == value ? TextStyle(fontWeight: FontWeight.w700, color: cs.primary) : null),
            ),
          ),
      ],
      builder: (context, ctl, _) {
        final text = Text(current?.text ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: kFsBody, color: enabled ? cs.onSurface : cs.onSurface.withValues(alpha: 0.4)));
        final arrow = Icon(Icons.arrow_drop_down, size: 20, color: cs.onSurfaceVariant);
        void toggle() => ctl.isOpen ? ctl.close() : ctl.open();
        if (label == null) {
          return InkWell(
            borderRadius: BorderRadius.circular(kRadius),
            onTap: enabled ? toggle : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (current?.leading != null) ...[current!.leading!, const SizedBox(width: 6)],
                if (!(onlyLeading && current?.leading != null)) Flexible(child: text),
                arrow,
              ]),
            ),
          );
        }
        return InkWell(
          borderRadius: BorderRadius.circular(kRadius),
          onTap: enabled ? toggle : null,
          child: InputDecorator(
            isEmpty: current == null,
            // the arrow goes with the other icons at the right end, so this box is as high as a text box
            decoration: InputDecoration(
              labelText: label,
              enabled: enabled,
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [if (suffix != null) suffix!, arrow]),
            ),
            child: Row(children: [
              if (current?.leading != null) ...[current!.leading!, const SizedBox(width: 6)],
              Expanded(child: text),
            ]),
          ),
        );
      },
    );
  }

  static Widget _wrapTip(String? tip, Widget w) => tip == null || tip.isEmpty ? w : Tooltip(message: tip, child: w);
}

/// One action of a [MoreMenu].
class MenuAction {
  final String text;
  final VoidCallback onTap;
  final bool danger; // red text (delete, move to trash...)
  const MenuAction(this.text, this.onTap, {this.danger = false});
}

/// The "⋯" menus (a card's supplementary file, a user): Flutter's popup menu, as in the Users screen.
class MoreMenu extends StatelessWidget {
  final List<MenuAction> actions;
  const MoreMenu(this.actions, {super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return PopupMenuButton<int>(
      tooltip: tr('More'),
      iconSize: kIconSize,
      onSelected: (i) => actions[i].onTap(),
      itemBuilder: (_) => [
        for (var i = 0; i < actions.length; i++)
          PopupMenuItem(
            height: kMenuItemHeight,
            value: i,
            child: Text(actions[i].text, style: actions[i].danger ? TextStyle(color: cs.error) : null),
          ),
      ],
    );
  }
}
