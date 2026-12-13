import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/strings.dart';
import '../models/report_data.dart';
import '../pdf/pdf_service.dart';
import 'charts.dart';

/// Activity report for any period, with PDF export.
class ReportScreen extends StatefulWidget {
  const ReportScreen({super.key});
  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

class _ReportScreenState extends State<ReportScreen> {
  static final _fmt = DateFormat('yyyy-MM-dd');
  late String _from;
  late String _to;
  late Future<ReportData> _future;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = _fmt.format(DateTime(now.year, now.month, 1));
    _to = _fmt.format(now);
    _future = ReportData.load(_from, _to);
  }

  void _set(DateTime from, DateTime to) {
    setState(() {
      _from = _fmt.format(from);
      _to = _fmt.format(to);
      _future = ReportData.load(_from, _to);
    });
  }

  Future<void> _pick(bool isFrom) async {
    final cur = DateTime.tryParse(isFrom ? _from : _to) ?? DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: cur,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    var from = DateTime.parse(_from);
    var to = DateTime.parse(_to);
    if (isFrom) {
      from = d;
      if (to.isBefore(from)) to = from;
    } else {
      to = d;
      if (to.isBefore(from)) from = to;
    }
    _set(from, to);
  }

  Widget _stat(String label, String value, IconData icon, Color color) {
    return SizedBox(
      width: 210,
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(children: [
            CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.15),
              child: Icon(icon, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(value,
                    style: Theme.of(context)
                        .textTheme
                        .titleLarge
                        ?.copyWith(fontWeight: FontWeight.bold)),
                Text(label,
                    style: Theme.of(context).textTheme.bodySmall,
                    overflow: TextOverflow.ellipsis),
              ]),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _panel(String title, Widget child) => SizedBox(
        width: 440,
        child: Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title,
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 12),
              child,
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,##0.00');
    final cur = context.tr('currency');
    final now = DateTime.now();
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      children: [
        Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
          OutlinedButton.icon(
            onPressed: () => _pick(true),
            icon: const Icon(Icons.calendar_today, size: 18),
            label: Text('${context.tr('period_from')} $_from'),
          ),
          OutlinedButton.icon(
            onPressed: () => _pick(false),
            icon: const Icon(Icons.calendar_today, size: 18),
            label: Text('${context.tr('period_to')} $_to'),
          ),
          ActionChip(
            label: Text(context.tr('today')),
            onPressed: () => _set(now, now),
          ),
          ActionChip(
            label: Text(context.tr('last_7')),
            onPressed: () => _set(now.subtract(const Duration(days: 6)), now),
          ),
          ActionChip(
            label: Text(context.tr('this_month')),
            onPressed: () => _set(DateTime(now.year, now.month, 1), now),
          ),
          ActionChip(
            label: Text(context.tr('this_year')),
            onPressed: () => _set(DateTime(now.year, 1, 1), now),
          ),
        ]),
        const SizedBox(height: 16),
        FutureBuilder<ReportData>(
          future: _future,
          builder: (context, snap) {
            if (!snap.hasData) {
              return const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final d = snap.data!;
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  onPressed: () => PdfService.report(context, d),
                  icon: const Icon(Icons.picture_as_pdf),
                  label: Text(context.tr('export_pdf')),
                ),
              ),
              const SizedBox(height: 16),
              Wrap(spacing: 14, runSpacing: 14, children: [
                _stat(context.tr('new_patients'), '${d.newPatients}', Icons.person_add, Colors.teal),
                _stat(context.tr('opd'), '${d.opd}', Icons.medical_services, Colors.blue),
                _stat(context.tr('admissions'), '${d.admissions}', Icons.bed, Colors.deepPurple),
                _stat(context.tr('discharges'), '${d.discharges}', Icons.exit_to_app, Colors.indigo),
                _stat(context.tr('lab_requests'), '${d.labs}', Icons.biotech, Colors.cyan),
                _stat(context.tr('appt_done'), '${d.apptDone}', Icons.event_available, Colors.green),
                _stat(context.tr('appt_cancelled'), '${d.apptCancelled}', Icons.event_busy, Colors.red),
                _stat(context.tr('appt_noshow'), '${d.apptNoshow}', Icons.person_off, Colors.grey),
                _stat('${context.tr('billed_total')} ($cur)', money.format(d.billed),
                    Icons.receipt_long, Colors.orange),
                _stat('${context.tr('collected_total')} ($cur)', money.format(d.collected),
                    Icons.payments, Colors.green),
              ]),
              const SizedBox(height: 20),
              Wrap(spacing: 16, runSpacing: 16, children: [
                _panel(
                  context.tr('top_diagnoses'),
                  d.topDiag.isEmpty
                      ? Text(context.tr('no_data'))
                      : HBars(
                          labels: [for (final r in d.topDiag) '${r['label']}'],
                          values: [for (final r in d.topDiag) (r['c'] as num).toDouble()],
                          color: Colors.orange,
                        ),
                ),
                _panel(
                  context.tr('top_meds'),
                  d.topMeds.isEmpty
                      ? Text(context.tr('no_data'))
                      : HBars(
                          labels: [for (final r in d.topMeds) '${r['label']}'],
                          values: [for (final r in d.topMeds) (r['c'] as num).toDouble()],
                          color: Colors.teal,
                        ),
                ),
              ]),
            ]);
          },
        ),
      ],
    );
  }
}
