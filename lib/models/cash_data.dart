import '../db/db.dart';
import 'rec.dart';

/// Payments received on one day (optionally only those of one cashier).
class CashData {
  final String date;
  final bool mineOnly;
  List<Rec> payments = [];
  Map<String, double> byMethod = {};
  double total = 0;
  double invoiced = 0;
  int invoiceCount = 0;

  CashData(this.date, this.mineOnly);

  static Future<CashData> load(String date, {String? username}) async {
    final d = Db.db;
    final r = CashData(date, username != null);
    r.payments = await d.rawQuery(
        "SELECT pay.id, pay.bill_id, pay.amount, pay.method, pay.username, pay.created_at, "
        "b.description, b.inv_no, p.last_name || ' ' || p.first_name AS patient "
        "FROM payment pay JOIN bill b ON b.id = pay.bill_id JOIN patient p ON p.id = b.patient_id "
        "WHERE pay.date = ?${username != null ? ' AND pay.username = ?' : ''} ORDER BY pay.id",
        [date, if (username != null) username]);
    for (final p in r.payments) {
      final a = (p['amount'] as num).toDouble();
      r.total += a;
      r.byMethod['${p['method']}'] = (r.byMethod['${p['method']}'] ?? 0) + a;
    }
    final b = await d.rawQuery(
        'SELECT COALESCE(SUM(amount), 0) AS s, COUNT(*) AS c FROM bill WHERE date = ? AND cancelled = 0', [date]);
    r.invoiced = (b.first['s'] as num).toDouble();
    r.invoiceCount = (b.first['c'] as num).toInt();
    return r;
  }
}
