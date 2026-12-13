import '../db/db.dart';
import 'rec.dart';

/// Activity figures for a period (dates are inclusive, ISO yyyy-MM-dd).
class ReportData {
  final String from, to;
  int newPatients = 0, opd = 0, admissions = 0, discharges = 0, labs = 0;
  int apptDone = 0, apptCancelled = 0, apptNoshow = 0, apptScheduled = 0;
  double billed = 0, collected = 0;
  List<Rec> topDiag = [], topMeds = [];

  ReportData(this.from, this.to);

  static Future<ReportData> load(String from, String to) async {
    final d = Db.db;
    final r = ReportData(from, to);
    final args = [from, to];
    Future<int> count(String sql) async =>
        ((await d.rawQuery(sql, args)).first.values.first as num).toInt();
    Future<double> sum(String sql) async =>
        ((await d.rawQuery(sql, args)).first.values.first as num).toDouble();

    r.newPatients = await count(
        'SELECT COUNT(*) FROM patient WHERE substr(created_at, 1, 10) BETWEEN ? AND ?');
    r.opd = await count('SELECT COUNT(*) FROM opd WHERE date BETWEEN ? AND ?');
    r.admissions =
        await count('SELECT COUNT(*) FROM admission WHERE admit_date BETWEEN ? AND ?');
    r.discharges = await count(
        'SELECT COUNT(*) FROM admission WHERE discharge_date BETWEEN ? AND ?');
    r.labs = await count('SELECT COUNT(*) FROM lab WHERE date BETWEEN ? AND ?');
    r.billed = await sum('SELECT COALESCE(SUM(amount), 0) FROM bill WHERE date BETWEEN ? AND ? AND cancelled = 0');
    r.collected =
        await sum('SELECT COALESCE(SUM(amount), 0) FROM payment WHERE date BETWEEN ? AND ?');

    for (final row in await d.rawQuery(
        'SELECT status, COUNT(*) AS c FROM appointment WHERE date BETWEEN ? AND ? GROUP BY status',
        args)) {
      final c = (row['c'] as num).toInt();
      switch (row['status']) {
        case 'done':
          r.apptDone = c;
        case 'cancelled':
          r.apptCancelled = c;
        case 'noshow':
          r.apptNoshow = c;
        case 'scheduled':
          r.apptScheduled = c;
      }
    }
    r.topDiag = await d.rawQuery(
        "SELECT diagnosis AS label, COUNT(*) AS c FROM opd "
        "WHERE date BETWEEN ? AND ? AND diagnosis IS NOT NULL AND diagnosis <> '' "
        "GROUP BY diagnosis ORDER BY c DESC LIMIT 10",
        args);
    r.topMeds = await d.rawQuery(
        "SELECT m.name AS label, SUM(mv.quantity) AS c FROM movement mv "
        "JOIN medical m ON m.id = mv.medical_id "
        "WHERE mv.type = 'out' AND mv.date BETWEEN ? AND ? "
        "GROUP BY m.id ORDER BY c DESC LIMIT 10",
        args);
    return r;
  }
}
