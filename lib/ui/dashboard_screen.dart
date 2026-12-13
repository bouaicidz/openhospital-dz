import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/patient_file.dart';
import '../state/app_state.dart';
import 'charts.dart';
import 'patient_file_screen.dart';

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});
  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _Stats {
  int patients = 0, opdToday = 0, admitted = 0, apptToday = 0;
  double unpaid = 0;
  List<String> dayLabels = [];
  List<double> opd7 = [], rev7 = [];
  double male = 0, female = 0;
  List<double> ages = [];
  List<Map<String, Object?>> topDiag = [], todayAppts = [], wards = [], lowStock = [], recent = [], expiring = [];
}

class _DashboardScreenState extends State<DashboardScreen> {
  late Future<_Stats> _future = _load();

  Future<_Stats> _load() async {
    final d = Db.db;
    final s = _Stats();
    final now = DateTime.now();
    String iso(DateTime t) => DateFormat('yyyy-MM-dd').format(t);
    final today = iso(now);
    final days = [for (var i = 6; i >= 0; i--) now.subtract(Duration(days: i))];
    Future<int> count(String sql, [List<Object?> a = const []]) async =>
        ((await d.rawQuery(sql, a)).first.values.first as num).toInt();

    s.patients = await count('SELECT COUNT(*) FROM patient');
    s.opdToday = await count('SELECT COUNT(*) FROM opd WHERE date = ?', [today]);
    s.admitted = await count("SELECT COUNT(*) FROM admission WHERE status = 'admitted'");
    s.apptToday = await count(
        "SELECT COUNT(*) FROM appointment WHERE date = ? AND status = 'scheduled'", [today]);
    s.unpaid = ((await d.rawQuery('SELECT COALESCE(SUM(amount - paid_amount), 0) FROM bill WHERE paid = 0 AND cancelled = 0'))
            .first
            .values
            .first as num)
        .toDouble();

    final opdRows = await d.rawQuery(
        'SELECT date, COUNT(*) AS c FROM opd WHERE date >= ? GROUP BY date', [iso(days.first)]);
    final opdMap = {for (final r in opdRows) '${r['date']}': (r['c'] as num).toDouble()};
    final revRows = await d.rawQuery(
        'SELECT date, SUM(amount) AS s FROM payment WHERE date >= ? GROUP BY date',
        [iso(days.first)]);
    final revMap = {for (final r in revRows) '${r['date']}': (r['s'] as num).toDouble()};
    s.dayLabels = [for (final t in days) DateFormat('dd/MM').format(t)];
    s.opd7 = [for (final t in days) opdMap[iso(t)] ?? 0];
    s.rev7 = [for (final t in days) revMap[iso(t)] ?? 0];

    for (final r in await d.rawQuery('SELECT sex, COUNT(*) AS c FROM patient GROUP BY sex')) {
      final c = (r['c'] as num).toDouble();
      if (r['sex'] == 'M') s.male = c;
      if (r['sex'] == 'F') s.female = c;
    }
    final ages = List<double>.filled(6, 0); // 0-14, 15-29, 30-44, 45-59, 60+, unknown
    for (final r in await d.rawQuery('SELECT birth_date FROM patient')) {
      final a = PatientFileData.ageOf(r['birth_date']);
      if (a == null) {
        ages[5]++;
      } else if (a < 15) {
        ages[0]++;
      } else if (a < 30) {
        ages[1]++;
      } else if (a < 45) {
        ages[2]++;
      } else if (a < 60) {
        ages[3]++;
      } else {
        ages[4]++;
      }
    }
    s.ages = ages;

    s.topDiag = await d.rawQuery(
        "SELECT diagnosis AS label, COUNT(*) AS c FROM opd "
        "WHERE diagnosis IS NOT NULL AND diagnosis <> '' GROUP BY diagnosis ORDER BY c DESC LIMIT 5");
    s.todayAppts = await d.rawQuery(
        "SELECT a.time, a.status, a.reason, p.last_name || ' ' || p.first_name AS patient "
        "FROM appointment a JOIN patient p ON p.id = a.patient_id "
        "WHERE a.date = ? ORDER BY a.time",
        [today]);
    s.wards = await d.rawQuery(
        "SELECT w.name, w.beds, (SELECT COUNT(*) FROM admission a WHERE a.ward_id = w.id AND a.status = 'admitted') AS occ "
        "FROM ward w ORDER BY w.name");
    s.lowStock = await d.rawQuery(
        'SELECT name, stock, min_stock FROM medical WHERE min_stock > 0 AND stock <= min_stock ORDER BY name');
    s.expiring = await d.rawQuery(
        'SELECT b.lot_no, b.expiry, b.qty, m.name FROM batch b JOIN medical m ON m.id = b.medical_id '
        'WHERE b.qty > 0 AND b.expiry IS NOT NULL AND b.expiry <= ? ORDER BY b.expiry LIMIT 8',
        [iso(now.add(const Duration(days: 90)))]);
    s.recent = await d.rawQuery(
        'SELECT id, last_name, first_name FROM patient ORDER BY id DESC LIMIT 6');
    return s;
  }

  String _num(num v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

  Widget _kpi(double w, IconData icon, String label, Widget value, Color color) {
    return SizedBox(
      width: w,
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [color, Color.lerp(color, Colors.black, 0.3)!],
          ),
          borderRadius: BorderRadius.circular(18),
          boxShadow: [
            BoxShadow(color: color.withValues(alpha: 0.3), blurRadius: 12, offset: const Offset(0, 6)),
          ],
        ),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              DefaultTextStyle(
                style: const TextStyle(
                    color: Colors.white, fontSize: 28, fontWeight: FontWeight.bold),
                child: value,
              ),
              const SizedBox(height: 4),
              Text(label, style: const TextStyle(color: Colors.white70)),
            ]),
          ),
          Icon(icon, size: 40, color: Colors.white.withValues(alpha: 0.35)),
        ]),
      ),
    );
  }

  Widget _count(num v, {String Function(double)? fmt}) => TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: v.toDouble()),
        duration: const Duration(milliseconds: 900),
        curve: Curves.easeOutCubic,
        builder: (_, t, __) => Text(fmt != null ? fmt(t) : '${t.round()}'),
      );

  Widget _panel(String title, IconData icon, Widget child) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 20, color: cs.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(title,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600)),
            ),
          ]),
          const SizedBox(height: 14),
          child,
        ]),
      ),
    );
  }

  Widget _empty() => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Text(context.tr('no_data'), style: TextStyle(color: Theme.of(context).colorScheme.outline)),
      );

  Widget _badge(String status) {
    final c = status == 'done'
        ? Colors.green
        : status == 'scheduled'
            ? Colors.blue
            : status == 'cancelled'
                ? Colors.red
                : Colors.grey;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: c.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(12)),
      child: Text(context.opt(status),
          style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final cs = Theme.of(context).colorScheme;
    final name = '${app.user?['full_name'] ?? ''}';
    final greet = context.tr(DateTime.now().hour < 18 ? 'greeting_morning' : 'greeting_evening');
    final money = NumberFormat('#,##0');

    return FutureBuilder<_Stats>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) return const Center(child: CircularProgressIndicator());
        final s = snap.data!;
        return LayoutBuilder(builder: (context, cons) {
          final w = cons.maxWidth - 48;
          final kCols = w >= 1100 ? 5 : (w >= 700 ? 3 : 2);
          final kw = (w - 16 * (kCols - 1)) / kCols;
          final pCols = w >= 1100 ? 3 : (w >= 700 ? 2 : 1);
          final pw = (w - 16 * (pCols - 1)) / pCols;

          final ageLabels = [
            '0-14', '15-29', '30-44', '45-59', '60+', context.tr('unknown'),
          ];
          final panels = <Widget>[
            _panel(context.tr('consultations_7d'), Icons.medical_services_outlined,
                BarChart(labels: s.dayLabels, values: s.opd7, color: cs.primary)),
            _panel(
                '${context.tr('revenue_7d')} (${context.tr('currency')})',
                Icons.payments_outlined,
                BarChart(
                  labels: s.dayLabels,
                  values: s.rev7,
                  color: Colors.green,
                  format: (v) => NumberFormat.compact().format(v),
                )),
            _panel(
              context.tr('gender_split'),
              Icons.wc,
              (s.male + s.female) == 0
                  ? _empty()
                  : Row(children: [
                      DonutChart(
                        size: 130,
                        values: [s.male, s.female],
                        colors: const [Color(0xFF1E88E5), Color(0xFFD81B60)],
                        center: Text('${(s.male + s.female).toInt()}',
                            style: Theme.of(context).textTheme.titleLarge),
                      ),
                      const SizedBox(width: 20),
                      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Row(children: [
                          const Icon(Icons.circle, size: 12, color: Color(0xFF1E88E5)),
                          const SizedBox(width: 6),
                          Text('${context.opt('M')} : ${s.male.toInt()}'),
                        ]),
                        const SizedBox(height: 8),
                        Row(children: [
                          const Icon(Icons.circle, size: 12, color: Color(0xFFD81B60)),
                          const SizedBox(width: 6),
                          Text('${context.opt('F')} : ${s.female.toInt()}'),
                        ]),
                      ]),
                    ]),
            ),
            _panel(context.tr('age_groups'), Icons.groups_outlined,
                s.patients == 0 ? _empty() : HBars(labels: ageLabels, values: s.ages, color: Colors.deepPurple)),
            _panel(
              context.tr('top_diagnoses'),
              Icons.local_hospital_outlined,
              s.topDiag.isEmpty
                  ? _empty()
                  : HBars(
                      labels: [for (final r in s.topDiag) '${r['label']}'],
                      values: [for (final r in s.topDiag) (r['c'] as num).toDouble()],
                      color: Colors.orange,
                    ),
            ),
            _panel(
              context.tr('today_appointments'),
              Icons.event_available_outlined,
              s.todayAppts.isEmpty
                  ? _empty()
                  : Column(children: [
                      for (final r in s.todayAppts)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Text('${r['time'] ?? ''}',
                              style: const TextStyle(fontWeight: FontWeight.bold)),
                          title: Text('${r['patient']}'),
                          subtitle: Text('${r['reason'] ?? ''}'),
                          trailing: _badge('${r['status']}'),
                        ),
                    ]),
            ),
            _panel(
              context.tr('bed_occupancy'),
              Icons.bed_outlined,
              s.wards.isEmpty
                  ? _empty()
                  : Column(children: [
                      for (final r in s.wards)
                        Builder(builder: (_) {
                          final beds = (r['beds'] as num).toInt();
                          final occ = (r['occ'] as num).toInt();
                          final ratio = beds == 0 ? 0.0 : (occ / beds).clamp(0.0, 1.0).toDouble();
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            title: Text('${r['name']}'),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: LinearProgressIndicator(
                                  value: ratio,
                                  minHeight: 8,
                                  color: ratio >= 0.9 ? Colors.red : cs.primary,
                                ),
                              ),
                            ),
                            trailing: Text('$occ / $beds'),
                          );
                        }),
                    ]),
            ),
            _panel(
              context.tr('low_stock'),
              Icons.warning_amber_outlined,
              s.lowStock.isEmpty
                  ? Text(context.tr('all_ok'))
                  : Column(children: [
                      for (final m in s.lowStock)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.warning_amber, color: Colors.orange),
                          title: Text('${m['name']}'),
                          trailing: Text('${_num(m['stock'] as num)} / ${_num(m['min_stock'] as num)}'),
                        ),
                    ]),
            ),
            _panel(
              context.tr('expiring_soon'),
              Icons.event_busy_outlined,
              s.expiring.isEmpty
                  ? Text(context.tr('all_ok'))
                  : Column(children: [
                      for (final m in s.expiring)
                        Builder(builder: (_) {
                          final exp = '${m['expiry']}';
                          final dt = DateTime.tryParse(exp);
                          final expired = dt != null &&
                              dt.isBefore(DateTime.now().subtract(const Duration(days: 1)));
                          final soon = dt != null && dt.difference(DateTime.now()).inDays <= 30;
                          final c = expired
                              ? Colors.red
                              : (soon ? Colors.orange : Colors.amber.shade800);
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.event_busy, color: c),
                            title: Text('${m['name']}'),
                            subtitle: Text('${context.tr('lot_no')} ${m['lot_no']} · ${_num(m['qty'] as num)}'),
                            trailing: Text(expired ? '${context.tr('expired')} $exp' : exp,
                                style: TextStyle(color: c, fontWeight: FontWeight.w700)),
                          );
                        }),
                    ]),
            ),
            _panel(
              context.tr('recent_patients'),
              Icons.person_add_alt_outlined,
              s.recent.isEmpty
                  ? _empty()
                  : Column(children: [
                      for (final r in s.recent)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            radius: 16,
                            backgroundColor: cs.primaryContainer,
                            child: Text(
                              ('${r['last_name']}'.isEmpty ? '' : '${r['last_name']}'[0]).toUpperCase(),
                              style: TextStyle(color: cs.onPrimaryContainer, fontSize: 13),
                            ),
                          ),
                          title: Text('${r['last_name']} ${r['first_name']}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                            builder: (_) => PatientFileScreen(patientId: (r['id'] as num).toInt()),
                          )),
                        ),
                    ]),
            ),
          ];

          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
            children: [
              Row(children: [
                Expanded(
                  child: Text('$greet, $name',
                      style: Theme.of(context)
                          .textTheme
                          .titleLarge
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
                IconButton(
                  tooltip: context.tr('refresh'),
                  onPressed: () => setState(() => _future = _load()),
                  icon: const Icon(Icons.refresh),
                ),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 16, runSpacing: 16, children: [
                _kpi(kw, Icons.people_alt, context.tr('total_patients'), _count(s.patients), const Color(0xFF00897B)),
                _kpi(kw, Icons.medical_services, context.tr('opd_today'), _count(s.opdToday), const Color(0xFF1E88E5)),
                _kpi(kw, Icons.bed, context.tr('admitted_now'), _count(s.admitted), const Color(0xFF7E57C2)),
                _kpi(kw, Icons.event_available, context.tr('appointments_today'), _count(s.apptToday), const Color(0xFFD81B60)),
                _kpi(kw, Icons.receipt_long, '${context.tr('unpaid_total')} (${context.tr('currency')})',
                    _count(s.unpaid, fmt: (v) => money.format(v)), const Color(0xFFEF6C00)),
              ]),
              const SizedBox(height: 20),
              Wrap(spacing: 16, runSpacing: 16, children: [
                for (final p in panels) SizedBox(width: pw, child: p),
              ]),
            ],
          );
        });
      },
    );
  }
}
