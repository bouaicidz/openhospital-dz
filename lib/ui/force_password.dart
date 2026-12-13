import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../state/app_state.dart';

/// Shown instead of the application until the user replaces a temporary / default password.
class ForcePasswordScreen extends StatefulWidget {
  const ForcePasswordScreen({super.key});
  @override
  State<ForcePasswordScreen> createState() => _ForcePasswordScreenState();
}

class _ForcePasswordScreenState extends State<ForcePasswordScreen> {
  final _old = TextEditingController();
  final _new = TextEditingController();
  final _confirm = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _old.dispose();
    _new.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_new.text != _confirm.text) {
      setState(() => _error = 'password_mismatch');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final err = await context.read<AppState>().changePassword(_old.text, _new.text);
    if (!mounted) return;
    // On success AppState clears must_change and the shell replaces this screen.
    setState(() {
      _busy = false;
      _error = err;
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: SizedBox(
          width: 440,
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Icon(Icons.lock_reset, size: 48, color: cs.primary),
                const SizedBox(height: 10),
                Text(context.tr('must_change_title'),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 18),
                TextField(
                  controller: _old,
                  obscureText: true,
                  autofocus: true,
                  decoration: InputDecoration(
                      labelText: context.tr('old_password'), border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _new,
                  obscureText: true,
                  decoration: InputDecoration(
                      labelText: context.tr('new_password'), border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _confirm,
                  obscureText: true,
                  onSubmitted: (_) => _save(),
                  decoration: InputDecoration(
                      labelText: context.tr('confirm_password'), border: const OutlineInputBorder()),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(context.tr(_error!), style: TextStyle(color: cs.error)),
                  ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: _busy ? null : _save,
                  child: Text(context.tr('save')),
                ),
                TextButton(
                  onPressed: () => context.read<AppState>().logout(),
                  child: Text(context.tr('logout')),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
