import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Touching anything outside the box that has the cursor takes the cursor away, and with it the keyboard:
/// scrolling or tapping the tree, the results, a check box... On a computer Flutter already does this; on a
/// phone it keeps the keyboard up (its default, _EditableTextTapOutsideAction). The toolbar of the box
/// (Paste, Select all) belongs to the box, so using it does not close the keyboard. Wraps the whole app
/// (MaterialApp.builder in main.dart).
class TapOutsideClosesKeyboard extends StatelessWidget {
  final Widget child;
  const TapOutsideClosesKeyboard({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Actions(
        actions: <Type, Action<Intent>>{
          EditableTextTapOutsideIntent: CallbackAction<EditableTextTapOutsideIntent>(onInvoke: (i) {
            i.focusNode.unfocus();
            return null;
          }),
        },
        child: child,
      );
}

/// Phone and tablet: the keyboard opens only when a box is tapped.
///
/// When a page or a window opens, Flutter remembers which box had the cursor and gives it back on return,
/// and with it the keyboard (coming back from the results, the number builder, settings...). Taking the
/// cursor away when anything opens clears that memory (unfocus also forgets the box). A window that
/// wants its own box ready to type (autofocus) still gets it: it asks after this runs.
class KeyboardStaysDown extends NavigatorObserver {
  bool get _touch => defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (_touch) FocusManager.instance.primaryFocus?.unfocus();
  }
}

/// The one used by the app's navigator (main.dart). An observer can watch only one navigator.
final keyboardStaysDown = KeyboardStaysDown();
