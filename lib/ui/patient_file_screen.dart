import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../state/guard.dart';
import '../models/patient_file.dart';
import '../pdf/pdf_service.dart';
import '../util/lab_flag.dart';
import 'charts.dart';

/// Full history of one patient: identity, visits, admissions, labs, vitals, appointments, bills.
class PatientFileScreen extends StatefulWidget {
  final int patientId;
  const PatientFileScreen({super.key, required this.patientId});

  @override
  State<PatientFileScreen> createState() => _PatientFileScreenState();
}

class _PatientFileScreenState extends State<PatientFileScreen> {
  late final Future<PatientFileData> _future = PatientFileData.load(widget.patientId);

  @override
  void initState() {
    super.initState();
    // Who opened which medical file (once per session and patient).
    Db.logAuditOnce(Guard.username, 'view', 'patient', widget.patientId);
  }

  String _s(Object? v) => v == null ? '' : '$v';
  String _n(Object? v) {
    if (v == null) return '';
    final d = (v as num).toDouble();
    return d == d.roundToDouble() ? '${d.toInt()}' : '$d';
  }

  Widget _table(List<String> heads, List<List<String>> rows) {
    if (rows.isEmpty) return Center(child: Text(context.tr('no_records')));
    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [for (final h in heads) DataColumn(label: Text(h))],
          rows: [
            for (final r in rows) DataRow(cells: [for (final c in r) DataCell(Text(c))]),
          ],
        ),
      ),
    );
  }

  Widget _header(PatientFileData d) {
    final cs = Theme.of(context).colorScheme;
    final initials = ('${d.patient['last_name']}'.isNotEmpty ? '${d.patient['last_name']}'[0] : '') +
        ('${d.patient['first_name']}'.isNotEmpty ? '${d.patient['first_name']}'[0] : '');
    Widget chip(IconData i, String t) => Chip(
          avatar: Icon(i, size: 16),
          label: Text(t),
          visualDensity: VisualDensity.compact,
        );
    final age = d.age;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(children: [
          CircleAvatar(
            radius: 30,
            backgroundColor: cs.primaryContainer,
            child: Text(initials.toUpperCase(),
                style: TextStyle(
                    fontSize: 22, fontWeight: FontWeight.bold, color: cs.onPrimaryContainer)),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(d.fullName, style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 6),
              Wrap(spacing: 8, runSpacing: 4, children: [
                if (age != null) chip(Icons.cake, '$age ${context.tr('years')}'),
                if (_s(d.patient['sex']).isNotEmpty)
                  chip(Icons.person, context.opt(_s(d.patient['sex']))),
                if (_s(d.patient['blood_group']).isNotEmpty)
                  chip(Icons.bloodtype, _s(d.patient['blood_group'])),
                if (_s(d.patient['wilaya']).isNotEmpty)
                  chip(Icons.place, _s(d.patient['wilaya'])),
                if (_s(d.patient['phone']).isNotEmpty) chip(Icons.phone, _s(d.patient['phone'])),
              ]),
              if (d.allergies.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.red.withValues(alpha: 0.5)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.red),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text('${context.tr('allergy_alert')} : ${d.allergies}',
                          style: const TextStyle(
                              color: Colors.red, fontWeight: FontWeight.w700)),
                    ),
                  ]),
                ),
              ],
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _trend(String title, List<double> values, String unit, Color color) {
    return SizedBox(
      width: 260,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 4),
            Text(
              values.isEmpty
                  ? '—'
                  : '${values.last == values.last.roundToDouble() ? values.last.toInt() : values.last} $unit',
              style: Theme.of(context)
                  .textTheme
                  .headlineSmall
                  ?.copyWith(color: color, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            if (values.isEmpty) const SizedBox(height: 56) else Sparkline(values: values, color: color),
          ]),
        ),
      ),
    );
  }

  Widget _vitalsTab(PatientFileData d) {
    final asc = d.vitals.reversed.toList(); // oldest first for the trend lines
    List<double> series(String k) => [
          for (final v in asc)
            if (v[k] != null) (v[k] as num).toDouble()
        ];
    final cs = Theme.of(context).colorScheme;
    return ListView(
      padding: const EdgeInsets.all(8),
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(spacing: 12, runSpacing: 12, children: [
            _trend(context.tr('systolic'), series('systolic'), 'mmHg', Colors.red),
            _trend(context.tr('pulse'), series('pulse'), '/min', Colors.pink),
            _trend(context.tr('temperature'), series('temperature'), '°C', Colors.orange),
            _trend(context.tr('weight'), series('weight'), 'kg', cs.primary),
          ]),
        ),
        SizedBox(
          height: 360,
          child: _table(
            [
              context.tr('date'), context.tr('temperature'), context.tr('systolic'),
              context.tr('diastolic'), context.tr('pulse'), context.tr('spo2'),
              context.tr('weight'), context.tr('height'), context.tr('bmi'),
            ],
            [
              for (final r in d.vitals)
                [
                  _s(r['date']), _n(r['temperature']), _n(r['systolic']), _n(r['diastolic']),
                  _n(r['pulse']), _n(r['spo2']), _n(r['weight']), _n(r['height']), _n(r['bmi']),
                ]
            ],
          ),
        ),
      ],
    );
  }

  Widget _labsTab(PatientFileData d) {
    if (d.labs.isEmpty) return Center(child: Text(context.tr('no_records')));
    return SingleChildScrollView(
      padding: const EdgeInsets.all(8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          columns: [
            DataColumn(label: Text(context.tr('date'))),
            DataColumn(label: Text(context.tr('exam'))),
            DataColumn(label: Text(context.tr('result'))),
            DataColumn(label: Text(context.tr('reference_range'))),
            DataColumn(label: Text(context.tr('status'))),
          ],
          rows: [
            for (final r in d.labs)
              DataRow(cells: [
                DataCell(Text(_s(r['date']))),
                DataCell(Text(_s(r['exam']))),
                DataCell(Builder(builder: (_) {
                  final flag = labFlag(_s(r['result']), _s(r['ref_range']), sex: d.sex);
                  if (flag == null) return Text(_s(r['result']));
                  final c = flag == 'H' ? Colors.red : Colors.blue;
                  return Row(mainAxisSize: MainAxisSize.min, children: [
                    Text(_s(r['result']),
                        style: TextStyle(color: c, fontWeight: FontWeight.bold)),
                    const SizedBox(width: 4),
                    Icon(flag == 'H' ? Icons.arrow_upward : Icons.arrow_downward,
                        size: 16, color: c),
                    Text(context.tr(flag == 'H' ? 'flag_high' : 'flag_low'),
                        style: TextStyle(color: c, fontSize: 12)),
                  ]);
                })),
                DataCell(Text(_s(r['ref_range']))),
                DataCell(Text(context.opt(_s(r['status'])))),
              ]),
          ],
        ),
      ),
    );
  }

  Widget _timelineTab(PatientFileData d) {
    final cs = Theme.of(context).colorScheme;
    final ev = <_Ev>[];
    for (final r in d.opd) {
      final head = _s(r['diagnosis']).isNotEmpty ? _s(r['diagnosis']) : _s(r['complaint']);
      ev.add(_Ev(_s(r['date']), Icons.medical_services, Colors.blue,
          '${context.tr('opd')}${head.isEmpty ? '' : ' · $head'}', _s(r['treatment'])));
    }
    for (final r in d.admissions) {
      ev.add(_Ev(_s(r['admit_date']), Icons.bed, Colors.deepPurple,
          '${context.tr('admissions')} · ${_s(r['ward'])}', _s(r['diagnosis'])));
      if (_s(r['discharge_date']).isNotEmpty) {
        ev.add(_Ev(_s(r['discharge_date']), Icons.exit_to_app, Colors.indigo,
            '${context.tr('discharge_date')} · ${_s(r['ward'])}', ''));
      }
    }
    for (final r in d.labs) {
      final flag = labFlag(_s(r['result']), _s(r['ref_range']), sex: d.sex);
      ev.add(_Ev(
          _s(r['date']),
          Icons.biotech,
          flag == null ? Colors.cyan : (flag == 'H' ? Colors.red : Colors.blue),
          _s(r['exam']),
          [
            _s(r['result']),
            if (flag != null) context.tr(flag == 'H' ? 'flag_high' : 'flag_low'),
          ].where((x) => x.isNotEmpty).join(' · ')));
    }
    for (final r in d.vitals) {
      final parts = <String>[
        if (r['temperature'] != null) '${_n(r['temperature'])} °C',
        if (r['systolic'] != null || r['diastolic'] != null)
          '${_n(r['systolic'])}/${_n(r['diastolic'])} mmHg',
        if (r['pulse'] != null) '${_n(r['pulse'])} /min',
        if (r['spo2'] != null) 'SpO₂ ${_n(r['spo2'])} %',
        if (r['weight'] != null) '${_n(r['weight'])} kg',
      ];
      ev.add(_Ev(_s(r['date']), Icons.monitor_heart, Colors.pink, context.tr('vitals'),
          parts.join(' · ')));
    }
    for (final r in d.appointments) {
      ev.add(_Ev(
          _s(r['date']),
          Icons.event_available,
          Colors.teal,
          '${context.tr('appointments')} ${_s(r['time'])}',
          [_s(r['reason']), context.opt(_s(r['status']))].where((x) => x.isNotEmpty).join(' · ')));
    }
    for (final r in d.bills) {
      ev.add(_Ev(_s(r['date']), Icons.receipt_long, Colors.orange, _s(r['description']),
          '${_n(r['amount'])} ${context.tr('currency')}'));
    }
    if (ev.isEmpty) return Center(child: Text(context.tr('no_records')));
    ev.sort((a, b) => b.date.compareTo(a.date));

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: ev.length,
      itemBuilder: (_, i) {
        final e = ev[i];
        return IntrinsicHeight(
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              width: 92,
              child: Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(e.date, style: TextStyle(color: cs.outline, fontSize: 12)),
              ),
            ),
            Column(children: [
              CircleAvatar(
                radius: 15,
                backgroundColor: e.color.withValues(alpha: 0.15),
                child: Icon(e.icon, size: 16, color: e.color),
              ),
              if (i < ev.length - 1)
                Expanded(child: Container(width: 2, color: cs.outlineVariant)),
            ]),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Card(
                  margin: EdgeInsets.zero,
                  child: ListTile(
                    dense: true,
                    title: Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: e.sub.isEmpty ? null : Text(e.sub),
                  ),
                ),
              ),
            ),
          ]),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<PatientFileData>(
      future: _future,
      builder: (context, snap) {
        if (!snap.hasData) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        final d = snap.data!;
        final money = NumberFormat('#,##0.00');
        return DefaultTabController(
          length: 8,
          child: Scaffold(
            appBar: AppBar(
              title: Text('${context.tr('patient_file')} - ${d.fullName}'),
              actions: [
                TextButton.icon(
                  onPressed: () => PdfService.patientFile(context, widget.patientId),
                  icon: const Icon(Icons.picture_as_pdf),
                  label: Text(context.tr('export_pdf')),
                ),
                const SizedBox(width: 12),
              ],
            ),
            body: Column(children: [
              _header(d),
              TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
                Tab(text: context.tr('personal_info')),
                Tab(text: context.tr('timeline')),
                Tab(text: '${context.tr('opd')} (${d.opd.length})'),
                Tab(text: '${context.tr('admissions')} (${d.admissions.length})'),
                Tab(text: '${context.tr('lab_requests')} (${d.labs.length})'),
                Tab(text: '${context.tr('vitals')} (${d.vitals.length})'),
                Tab(text: '${context.tr('appointments')} (${d.appointments.length})'),
                Tab(text: '${context.tr('billing')} (${d.bills.length})'),
              ]),
              Expanded(
                child: TabBarView(children: [
                  ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      for (final e in d.infoPairs(context.tr, context.opt))
                        ListTile(dense: true, title: Text(e.key), subtitle: Text(e.value)),
                    ],
                  ),
                  _timelineTab(d),
                  _table(
                    [context.tr('date'), context.tr('complaint'), context.tr('diagnosis'),
                      context.tr('treatment'), context.tr('doctor')],
                    [for (final r in d.opd)
                      [_s(r['date']), _s(r['complaint']), _s(r['diagnosis']), _s(r['treatment']), _s(r['doctor'])]],
                  ),
                  _table(
                    [context.tr('admit_date'), context.tr('discharge_date'), context.tr('ward'),
                      context.tr('diagnosis'), context.tr('status')],
                    [for (final r in d.admissions)
                      [_s(r['admit_date']), _s(r['discharge_date']), _s(r['ward']), _s(r['diagnosis']),
                        context.opt(_s(r['status']))]],
                  ),
                  _labsTab(d),
                  _vitalsTab(d),
                  _table(
                    [context.tr('date'), context.tr('time'), context.tr('doctor'),
                      context.tr('reason'), context.tr('status')],
                    [for (final r in d.appointments)
                      [_s(r['date']), _s(r['time']), _s(r['doctor']), _s(r['reason']),
                        context.opt(_s(r['status']))]],
                  ),
                  _table(
                    [context.tr('date'), context.tr('description'),
                      '${context.tr('amount')} (${context.tr('currency')})', context.tr('paid')],
                    [for (final r in d.bills)
                      [_s(r['date']), _s(r['description']),
                        money.format((r['amount'] as num).toDouble()), r['paid'] == 1 ? '✓' : '—']],
                  ),
                ]),
              ),
            ]),
          ),
        );
      },
    );
  }
}

class _Ev {
  final String date;
  final IconData icon;
  final Color color;
  final String title;
  final String sub;
  _Ev(this.date, this.icon, this.color, this.title, this.sub);
}
