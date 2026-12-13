import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'rec.dart';

/// Lot-based stock: every "in" movement creates (or tops up) a lot with an expiry date,
/// every "out" movement consumes lots first-expired-first-out and never from expired lots.
/// medical.stock is always recomputed as the sum of the lots.
class StockOps {
  static const double _eps = 1e-9;

  /// Undoes an existing movement (used before editing or deleting it).
  static Future<void> revert(DatabaseExecutor tx, Rec old) async {
    final mid = old['medical_id'];
    final q = (old['quantity'] as num).toDouble();
    final id = old['id'];
    if (old['type'] == 'in') {
      final bid = old['batch_id'];
      if (bid != null) {
        final r = await tx.query('batch', where: 'id = ?', whereArgs: [bid]);
        final have = r.isEmpty ? 0.0 : (r.first['qty'] as num).toDouble();
        if (r.isEmpty || have < q - _eps) throw StateError('batch_in_use');
        await tx.rawUpdate('UPDATE batch SET qty = qty - ? WHERE id = ?', [q, bid]);
        final used = await tx.rawQuery(
            'SELECT COUNT(*) AS c FROM movement_alloc WHERE batch_id = ?', [bid]);
        if ((used.first['c'] as num).toInt() == 0 && have - q <= _eps) {
          await tx.delete('batch', where: 'id = ?', whereArgs: [bid]);
        }
      } else {
        // Movement recorded before lots existed: take the quantity back from any lot.
        await _take(tx, mid, q, null, ignoreExpiry: true);
      }
    } else {
      final allocs =
          await tx.query('movement_alloc', where: 'movement_id = ?', whereArgs: [id]);
      if (allocs.isEmpty) {
        await _addLegacy(tx, mid, q);
      } else {
        for (final a in allocs) {
          await tx.rawUpdate(
              'UPDATE batch SET qty = qty + ? WHERE id = ?', [a['qty'], a['batch_id']]);
        }
        await tx.delete('movement_alloc', where: 'movement_id = ?', whereArgs: [id]);
      }
    }
    await _recompute(tx, mid);
  }

  /// Applies a movement that was just saved (id = its row id).
  static Future<void> apply(DatabaseExecutor tx, Rec neu, int id) async {
    final mid = neu['medical_id'];
    final q = (neu['quantity'] as num).toDouble();
    if (neu['type'] == 'in') {
      var lot = '${neu['lot_no'] ?? ''}'.trim();
      if (lot.isEmpty) lot = 'L${'${neu['date']}'.replaceAll('-', '')}';
      final expiry = neu['expiry'];
      final ex = await tx.query('batch',
          where: "medical_id = ? AND lot_no = ? AND COALESCE(expiry, '') = COALESCE(?, '')",
          whereArgs: [mid, lot, expiry]);
      int bid;
      if (ex.isEmpty) {
        bid = await tx.insert(
            'batch', {'medical_id': mid, 'lot_no': lot, 'expiry': expiry, 'qty': q});
      } else {
        bid = (ex.first['id'] as num).toInt();
        await tx.rawUpdate('UPDATE batch SET qty = qty + ? WHERE id = ?', [q, bid]);
      }
      await tx.update('movement', {'batch_id': bid, 'lot_no': lot},
          where: 'id = ?', whereArgs: [id]);
    } else {
      final taken = await _take(tx, mid, q, '${neu['date']}');
      for (final t in taken) {
        await tx.insert('movement_alloc',
            {'movement_id': id, 'batch_id': t.$1, 'qty': t.$2});
      }
      await tx.update(
          'movement',
          {'lot_no': taken.map((t) => t.$3).join(', '), 'batch_id': null, 'expiry': null},
          where: 'id = ?',
          whereArgs: [id]);
    }
    await _recompute(tx, mid);
  }

  /// FEFO allocation. Throws 'insufficient_stock' or 'expired_stock'.
  static Future<List<(int, double, String)>> _take(
    DatabaseExecutor tx,
    Object? medicalId,
    double qty,
    String? onDate, {
    bool ignoreExpiry = false,
  }) async {
    final rows = await tx.rawQuery(
        'SELECT id, lot_no, expiry, qty FROM batch WHERE medical_id = ? AND qty > 0 '
        'ORDER BY CASE WHEN expiry IS NULL THEN 1 ELSE 0 END, expiry, id',
        [medicalId]);
    bool usableRow(Rec r) =>
        ignoreExpiry ||
        onDate == null ||
        r['expiry'] == null ||
        '${r['expiry']}'.compareTo(onDate) >= 0;
    final usable = rows.where(usableRow).toList();
    double sum(Iterable<Rec> l) => l.fold<double>(0, (a, r) => a + (r['qty'] as num).toDouble());
    if (sum(usable) + _eps < qty) {
      throw StateError(sum(rows) + _eps >= qty ? 'expired_stock' : 'insufficient_stock');
    }
    var left = qty;
    final out = <(int, double, String)>[];
    for (final r in usable) {
      if (left <= _eps) break;
      final have = (r['qty'] as num).toDouble();
      final use = have < left ? have : left;
      await tx.rawUpdate('UPDATE batch SET qty = qty - ? WHERE id = ?', [use, r['id']]);
      out.add(((r['id'] as num).toInt(), use, '${r['lot_no']}'));
      left -= use;
    }
    return out;
  }

  static Future<void> _addLegacy(DatabaseExecutor tx, Object? mid, double q) async {
    final r = await tx.query('batch',
        where: "medical_id = ? AND lot_no = 'INITIAL'", whereArgs: [mid]);
    if (r.isEmpty) {
      await tx.insert('batch', {'medical_id': mid, 'lot_no': 'INITIAL', 'expiry': null, 'qty': q});
    } else {
      await tx.rawUpdate('UPDATE batch SET qty = qty + ? WHERE id = ?', [q, r.first['id']]);
    }
  }

  static Future<void> _recompute(DatabaseExecutor tx, Object? mid) async {
    await tx.rawUpdate(
        'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = ?) WHERE id = ?',
        [mid, mid]);
  }
}
