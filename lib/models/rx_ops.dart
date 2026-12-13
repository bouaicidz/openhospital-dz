import 'package:intl/intl.dart';

import '../db/db.dart';
import '../state/guard.dart';
import 'stock.dart';

/// Dispensing of prescription lines: one "out" stock movement per line (lots, FEFO).
class RxOps {
  /// All-or-nothing: if one line cannot be served (stock or expiry) nothing is dispensed.
  /// Throws StateError('insufficient_stock' | 'expired_stock').
  static Future<void> dispense(List<int> itemIds, String user) async {
    Guard.require(const ['pharmacist']);
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    await Db.db.transaction((tx) async {
      for (final id in itemIds) {
        final r = await tx.query('rx_item', where: 'id = ? AND dispensed = 0', whereArgs: [id]);
        if (r.isEmpty) continue;
        final it = r.first;
        final values = <String, Object?>{
          'medical_id': it['medical_id'],
          'date': today,
          'type': 'out',
          'quantity': it['quantity'],
          'notes': 'Rx #${it['opd_id']}',
        };
        final mid = await tx.insert('movement', values);
        await StockOps.apply(tx, {...values, 'id': mid}, mid);
        await tx.update('rx_item', {'dispensed': 1, 'movement_id': mid},
            where: 'id = ?', whereArgs: [id]);
      }
      await Db.logAuditTx(tx, user, 'insert', 'movement', null,
          detail: 'rx dispense: ${itemIds.length} line(s)');
    });
  }
}
