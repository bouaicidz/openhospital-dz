import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/payment.dart';
import '../models/rec.dart';
import '../state/app_state.dart';
import '../state/guard.dart';
import '../util/db_errors.dart';
import '../util/ts.dart';

/// Quick "collect a payment" dialog for one invoice. Returns true when saved.
Future<bool?> showAddPayment(BuildContext context, Rec bill) async {
  final amount = (bill['amount'] as num).toDouble();
  final paid = (bill['paid_amount'] as num?)?.toDouble() ?? 0;
  final balance = amount - paid;
  if (bill['cancelled'] == 1) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(trLang('bill_cancelled', context.lang))));
    return false;
  }
  final messenger = ScaffoldMessenger.of(context);
  final lang = context.lang;
  if (balance <= 0.005) {
    messenger.showSnackBar(SnackBar(content: Text(trLang('nothing_to_pay', lang))));
    return false;
  }
  final user = '${context.read<AppState>().user?['username'] ?? ''}';
  final ctl = TextEditingController(text: balance.toStringAsFixed(2));
  var method = 'cash';
  String? error;
  final billId = (bill['id'] as num).toInt();

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setS) => AlertDialog(
        title: Text(trLang('add_payment', lang)),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text('${trLang('balance', lang)} : ${balance.toStringAsFixed(2)} ${trLang('currency', lang)}'),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: trLang('amount', lang),
                errorText: error,
                border: const OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              value: method,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: trLang('method', lang),
                border: const OutlineInputBorder(),
              ),
              items: [
                for (final m in payMethods)
                  DropdownMenuItem(value: m, child: Text(trLang('opt_$m', lang))),
              ],
              onChanged: (v) => setS(() => method = v ?? 'cash'),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(trLang('cancel', lang))),
          FilledButton(
            onPressed: () async {
              final v = double.tryParse(ctl.text.trim().replaceAll(',', '.'));
              if (v == null || v <= 0) {
                setS(() => error = trLang('invalid_number', lang));
                return;
              }
              try {
                Guard.require(const ['receptionist']);
                await Db.db.transaction((tx) async {
                  // paid_amount / paid are derived by the database from the payment rows
                  await tx.insert('payment', {
                    'bill_id': billId,
                    'date': DateFormat('yyyy-MM-dd').format(DateTime.now()),
                    'amount': double.parse(v.toStringAsFixed(2)),
                    'method': method,
                    'username': user,
                    'created_at': nowUtc(),
                  });
                  await Db.logAuditTx(tx, user, 'update', 'bill', billId,
                      detail: 'payment ${v.toStringAsFixed(2)} $method');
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
            child: Text(trLang('save', lang)),
          ),
        ],
      ),
    ),
  );
  if (ok == true) messenger.showSnackBar(SnackBar(content: Text(trLang('done', lang))));
  return ok;
}
