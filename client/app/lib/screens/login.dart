import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../widgets/search_panel.dart' show OnBorderLabel;

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

/// The three boxes and the "Sign in" button: the same medium height (about 1.5 times the line of text, plus
/// the frame), close together.
const _text = TextStyle(fontSize: kFsSection + 1); // 15 px: one line is about 20 px high
const _height = 44.0;
const _gap = 14.0; // between the boxes (the names on the borders need a little air)

/// A text field without its own frame (the frame is drawn by [_Box]).
InputDecoration _plain(BuildContext context, String hint) => InputDecoration.collapsed(
      hintText: hint,
      hintStyle: TextStyle(
          fontSize: kFsSection + 1, color: Theme.of(context).colorScheme.onSurfaceVariant.withValues(alpha: kHintAlpha)),
    );

/// The frame of a box of this screen: exactly [_height] high, the text centred in it, the name on the border.
/// (Flutter's own outlined border drew itself only around the text, not around the whole height.)
///
/// The text field is only one line high: a touch anywhere else in the frame gives the cursor to [field] too.
/// Without it, on a phone, that touch counted as outside the field (TapOutsideClosesKeyboard), took the
/// cursor away and closed the keyboard.
class _Box extends StatelessWidget {
  final String label;
  final FocusNode field;
  final Widget child;
  const _Box({required this.label, required this.field, required this.child});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      child: Builder(builder: (context) {
        final focused = Focus.of(context).hasFocus;
        return OnBorderLabel(
          label: label,
          focused: focused,
          child: TextFieldTapRegion(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: field.requestFocus,
              child: Container(
                height: _height,
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.only(left: 12, right: 6),
                decoration: BoxDecoration(
                  border: Border.all(color: focused ? cs.primary : cs.outline, width: focused ? 1.6 : 1),
                  borderRadius: BorderRadius.circular(kRadius),
                ),
                child: child,
              ),
            ),
          ),
        );
      }),
    );
  }
}

class _LoginScreenState extends State<LoginScreen> {
  late final TextEditingController _url;
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _urlFocus = FocusNode();
  final _userFocus = FocusNode();
  final _passFocus = FocusNode();
  bool _busy = false;
  bool _show = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _url = TextEditingController(text: context.read<AppState>().serverUrl);
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _urlFocus.dispose();
    _userFocus.dispose();
    _passFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_url.text.trim().isEmpty || _user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = tr('Enter the server address, username and password.'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AppState>().login(_url.text, _user.text, _pass.text);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = tr(e.message));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Icon(Icons.local_library_outlined, size: 56, color: cs.primary),
              const SizedBox(height: 12),
              Text(tr('UDC Library'), textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 28),
              _Box(
                label: tr('Server address'),
                field: _urlFocus,
                child: TextField(
                  controller: _url,
                  focusNode: _urlFocus,
                  style: _text,
                  keyboardType: TextInputType.url,
                  decoration: _plain(context, 'http://100.x.y.z:8765'),
                ),
              ),
              const SizedBox(height: _gap),
              _Box(
                label: tr('Username'),
                field: _userFocus,
                child: TextField(
                  controller: _user,
                  focusNode: _userFocus,
                  style: _text,
                  autofillHints: const [AutofillHints.username],
                  decoration: _plain(context, ''),
                ),
              ),
              const SizedBox(height: _gap),
              _Box(
                label: tr('Password'),
                field: _passFocus,
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      controller: _pass,
                      focusNode: _passFocus,
                      style: _text,
                      obscureText: !_show,
                      onSubmitted: (_) => _submit(),
                      decoration: _plain(context, ''),
                    ),
                  ),
                  SmallIconButton(
                    icon: _show ? Icons.visibility_off : Icons.visibility,
                    tooltip: _show ? tr('Hide password') : tr('Show password'),
                    onPressed: () => setState(() => _show = !_show),
                  ),
                ]),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(_error!, style: TextStyle(color: cs.error)),
                ),
              const SizedBox(height: 16),
              SizedBox(
                height: _height,
                child: FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(tr('Sign in'), style: _text.copyWith(fontWeight: FontWeight.w600)),
              )),
            ]),
          ),
        ),
      ),
    );
  }
}
