import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/rec.dart';
import '../models/rx_ops.dart';
import '../state/app_state.dart';

String _n(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

/// Pharmacist view: prescriptions waiting to be dispensed (stock is deducted lot by lot).
class DispenseScreen extends StatefulWidget {
  const DispenseScreen({super.key});
  @override
  State<DispenseScreen> createState() => _DispenseScreenState();
}

class _DispenseScreenState extends State<DispenseScreen> {
  bool _showDone = false;
  bool _loading = true;
  List<Rec> _rows = [];
  Map<int, double> _avail = {};

  String get _user => '${context.read<AppState>().user?['username'] ?? ''}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final now = DateTime.now();
    final iso = DateFormat('yyyy-MM-dd');
    final since = iso.format(now.subtract(const Duration(days: 7)));
    final rows = await Db.db.rawQuery(
        "SELECT r.id, r.opd_id, r.medical_id, r.quantity, r.dosage, r.dispensed, "
        "m.name AS med, m.unit, o.date, o.doctor, o.patient_id, "
        "p.last_name || ' ' || p.first_name AS patient, p.birth_date AS birth "
        "FROM rx_item r JOIN medical m ON m.id = r.medical_id "
        "JOIN opd o ON o.id = r.opd_id JOIN patient p ON p.id = o.patient_id "
        "WHERE r.dispensed = 0${_showDone ? ' OR o.date >= ?' : ''} "
        "ORDER BY o.date DESC, r.opd_id DESC, r.id",
        [if (_showDone) since]);
    final av = await Db.db.rawQuery(
        'SELECT medical_id, SUM(qty) AS q FROM batch WHERE qty > 0 AND (expiry IS NULL OR expiry >= ?) GROUP BY medical_id',
        [iso.format(now)]);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _avail = {for (final r in av) (r['medical_id'] as num).toInt(): (r['q'] as num).toDouble()};
      _loading = false;
    });
  }

  void _snack(String key) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.tr(key))));
  }

  Future<void> _dispense(List<int> ids, Rec ref) async {
    // Identity check before any stock leaves the pharmacy.
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('confirm_identity')),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${ref['patient']}',
              style: Theme.of(ctx).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          if ('${ref['birth'] ?? ''}'.isNotEmpty) Text('${ctx.tr('birth_date')} : ${ref['birth']}'),
          Text('${ctx.tr('opd')} : ${ref['date']}'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('save'))),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await RxOps.dispense(ids, _user);
      _snack('done');
    } on StateError catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('db_error');
    }
    await _load();
  }

  Widget _group(List<Rec> lines) {
    final cs = Theme.of(context).colorScheme;
    final first = lines.first;
    final pending = lines.where((l) => l['dispensed'] == 0).toList();
    // Remaining availability while walking down the lines of this prescription.
    final left = Map<int, double>.from(_avail);
    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.person_outline),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${first['patient']}',
                  style: Theme.of(context)
                      .textTheme
                      .titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700)),
            ),
            Text('${first['date']}${'${first['doctor'] ?? ''}'.isEmpty ? '' : ' · ${first['doctor']}'}',
                style: TextStyle(color: cs.outline)),
          ]),
          const Divider(height: 20),
          for (final l in lines)
            Builder(builder: (_) {
              final mid = (l['medical_id'] as num).toInt();
              final q = (l['quantity'] as num).toDouble();
              final done = l['dispensed'] == 1;
              final have = left[mid] ?? 0;
              final ok = done || have + 1e-9 >= q;
              if (!done) left[mid] = have - q;
              return ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(done ? Icons.check_circle : Icons.pending_outlined,
                    color: done ? Colors.green : (ok ? Colors.orange : Colors.red)),
                title: Text('${l['med']} × ${_n(q)}'),
                subtitle: Text([
                  if ('${l['dosage'] ?? ''}'.isNotEmpty) '${l['dosage']}',
                  if (!done) '${context.tr('stock_available')} : ${_n(_avail[mid] ?? 0)}',
                ].join(' · '),
                    style: TextStyle(color: (!done && !ok) ? Colors.red : null)),
                trailing: done
                    ? Text(context.tr('dispensed'), style: const TextStyle(color: Colors.green))
                    : TextButton(
                        onPressed: ok ? () => _dispense([(l['id'] as num).toInt()], l) : null,
                        child: Text(context.tr('dispense_one')),
                      ),
              );
            }),
          if (pending.isNotEmpty) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.icon(
                onPressed: () => _dispense([for (final l in pending) (l['id'] as num).toInt()], first),
                icon: const Icon(Icons.local_pharmacy),
                label: Text(context.tr('dispense_all')),
              ),
            ),
          ],
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groups = <int, List<Rec>>{};
    for (final r in _rows) {
      groups.putIfAbsent((r['opd_id'] as num).toInt(), () => []).add(r);
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          FilterChip(
            label: Text(context.tr('show_dispensed')),
            selected: _showDone,
            onSelected: (v) {
              setState(() {
                _showDone = v;
                _loading = true;
              });
              _load();
            },
          ),
          IconButton(
            tooltip: context.tr('refresh'),
            onPressed: _load,
            icon: const Icon(Icons.refresh),
          ),
        ]),
        const SizedBox(height: 10),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : groups.isEmpty
                  ? Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Icon(Icons.local_pharmacy_outlined,
                            size: 56, color: Theme.of(context).colorScheme.outline),
                        const SizedBox(height: 8),
                        Text(context.tr('no_rx')),
                      ]),
                    )
                  : ListView(children: [for (final g in groups.values) _group(g)]),
        ),
      ]),
    );
  }
}
