import 'package:flutter/material.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/rec.dart';
import '../state/guard.dart';
import '../util/db_errors.dart';

/// Issued invoices are never deleted: they are cancelled with a mandatory reason.
/// The database refuses the cancellation while money is still recorded on the invoice.
Future<bool?> showCancelInvoice(BuildContext context, Rec bill) async {
  final lang = context.lang;
  final messenger = ScaffoldMessenger.of(context);
  if (bill['cancelled'] == 1) return false;
  final id = (bill['id'] as num).toInt();
  final ctl = TextEditingController();
  String? error;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(trLang('cancel_invoice', lang)),
        content: SizedBox(
          width: 420,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(trLang('cancel_prompt', lang)),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              maxLines: 2,
              decoration: InputDecoration(
                  labelText: trLang('cancel_reason', lang),
                  errorText: error,
                  border: const OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: Text(trLang('cancel', lang))),
          FilledButton(
            onPressed: () async {
              final reason = ctl.text.trim();
              if (reason.length < 3) {
                setS(() => error = trLang('required', lang));
                return;
              }
              try {
                Guard.require(const ['receptionist']);
                await Db.db.transaction((tx) async {
                  await tx.update('bill', {'cancelled': 1, 'cancel_reason': reason},
                      where: 'id = ?', whereArgs: [id]);
                  await Db.logAuditTx(tx, Guard.username, 'cancel', 'bill', id, detail: reason);
                });
              } on StateError catch (e) {
                setS(() => error = trLang(e.message, lang));
                return;
              } catch (e) {
                setS(() => error = trLang(dbErrorKey(e), lang));
                return;
              }
              if (ctx.mounted) Navigator.pop(ctx, true);
            },
            child: Text(trLang('cancel_invoice', lang)),
          ),
        ],
      ),
    ),
  );
  if (ok == true) messenger.showSnackBar(SnackBar(content: Text(trLang('done', lang))));
  return ok;
}
