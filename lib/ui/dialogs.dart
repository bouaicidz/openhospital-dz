import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/strings.dart';
import '../state/app_state.dart';

/// Asks for a whole number. Returns null when cancelled.
Future<int?> askNumber(BuildContext context, String labelKey) {
  final c = TextEditingController(text: '0');
  return showDialog<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.tr(labelKey)),
      content: SizedBox(
        width: 320,
        child: TextField(
          controller: c,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(border: OutlineInputBorder()),
          onSubmitted: (_) => Navigator.pop(ctx, int.tryParse(c.text.trim()) ?? 0),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('cancel'))),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, int.tryParse(c.text.trim()) ?? 0),
          child: Text(ctx.tr('save')),
        ),
      ],
    ),
  );
}

Future<void> showChangePassword(BuildContext context) async {
  final app = context.read<AppState>();
  final messenger = ScaffoldMessenger.of(context);
  final lang = app.lang;
  final oldC = TextEditingController();
  final newC = TextEditingController();
  String? oldErr;
  String? newErr;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(trLang('change_password', lang)),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: oldC,
              obscureText: true,
              autofocus: true,
              decoration: InputDecoration(
                labelText: trLang('old_password', lang),
                errorText: oldErr,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: newC,
              obscureText: true,
              decoration: InputDecoration(
                labelText: trLang('new_password', lang),
                errorText: newErr,
                border: const OutlineInputBorder(),
              ),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(trLang('cancel', lang))),
          FilledButton(
            onPressed: () async {
              final err = await app.changePassword(oldC.text, newC.text);
              if (err != null) {
                setS(() {
                  oldErr = err == 'wrong_password' ? trLang(err, lang) : null;
                  newErr = err == 'wrong_password' ? null : trLang(err, lang);
                });
                return;
              }
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: Text(trLang('save', lang)),
          ),
        ],
      ),
    ),
  );
  if (ok == true) messenger.showSnackBar(SnackBar(content: Text(trLang('done', lang))));
}
