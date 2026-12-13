import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/entity.dart';
import '../state/app_state.dart';
import '../state/guard.dart';
import 'entity_form.dart';
import 'patient_file_screen.dart';

const _statuses = ['scheduled', 'done', 'cancelled', 'noshow'];

Color _statusColor(String s) {
  switch (s) {
    case 'done':
      return Colors.green;
    case 'cancelled':
      return Colors.red;
    case 'noshow':
      return Colors.grey;
    default:
      return Colors.blue;
  }
}

/// Weekly appointment calendar (week starts on Sunday).
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});
  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  static final _iso = DateFormat('yyyy-MM-dd');
  late DateTime _start;
  List<Rec> _rows = [];
  bool _loading = true;

  static DateTime _sunday(DateTime d) =>
      DateTime(d.year, d.month, d.day - (d.weekday % 7));
  DateTime _day(int i) => DateTime(_start.year, _start.month, _start.day + i);
  bool get _canWrite => context.read<AppState>().can(Entities.appointment.writeRoles);
  String get _user => '${context.read<AppState>().user?['username'] ?? ''}';

  @override
  void initState() {
    super.initState();
    _start = _sunday(DateTime.now());
    _load();
  }

  Future<void> _load() async {
    final rows = await Db.db.rawQuery(
        "SELECT a.*, p.last_name || ' ' || p.first_name AS name "
        "FROM appointment a JOIN patient p ON p.id = a.patient_id "
        "WHERE a.date BETWEEN ? AND ? ORDER BY a.date, a.time",
        [_iso.format(_day(0)), _iso.format(_day(6))]);
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  void _shift(int weeks) {
    setState(() {
      _start = DateTime(_start.year, _start.month, _start.day + 7 * weeks);
      _loading = true;
    });
    _load();
  }

  Future<Map<String, Map<int, String>>> _fk() async {
    final r = await Db.db.rawQuery(
        "SELECT id, last_name || ' ' || first_name AS label FROM patient ORDER BY last_name COLLATE NOCASE");
    return {
      'patient_id': {for (final x in r) (x['id'] as num).toInt(): '${x['label']}'},
    };
  }

  bool _allowed() {
    try {
      Guard.require(Entities.appointment.writeRoles);
      return true;
    } on StateError {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(context.tr('forbidden'))));
      return false;
    }
  }

  Future<void> _add(DateTime day) async {
    if (!_allowed()) return;
    final fk = await _fk();
    if (!mounted) return;
    final v = await showDialog<Rec>(
      context: context,
      builder: (_) => EntityForm(
        entity: Entities.appointment,
        fk: fk,
        presets: {'date': _iso.format(day)},
      ),
    );
    if (v == null) return;
    final id = await Db.db.insert('appointment', v);
    await Db.logAudit(_user, 'insert', 'appointment', id);
    await _load();
  }

  Future<void> _edit(Rec row) async {
    if (!_allowed()) return;
    final fk = await _fk();
    if (!mounted) return;
    final v = await showDialog<Rec>(
      context: context,
      builder: (_) => EntityForm(entity: Entities.appointment, fk: fk, initial: Rec.from(row)),
    );
    if (v == null) return;
    await Db.db.update('appointment', v, where: 'id = ?', whereArgs: [row['id']]);
    await Db.logAudit(_user, 'update', 'appointment', (row['id'] as num).toInt());
    await _load();
  }

  Future<void> _setStatus(Rec row, String status) async {
    if (!_allowed()) return;
    await Db.db.update('appointment', {'status': status},
        where: 'id = ?', whereArgs: [row['id']]);
    await Db.logAudit(_user, 'update', 'appointment', (row['id'] as num).toInt(), status);
    await _load();
  }

  Future<void> _delete(Rec row) async {
    if (!_allowed()) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(ctx.tr('confirm_delete')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('delete'))),
        ],
      ),
    );
    if (ok != true) return;
    await Db.db.delete('appointment', where: 'id = ?', whereArgs: [row['id']]);
    await Db.logAudit(_user, 'delete', 'appointment', (row['id'] as num).toInt());
    await _load();
  }

  Future<void> _details(Rec r) async {
    final canWrite = _canWrite;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${r['name']}'),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${r['date']}  ${r['time'] ?? ''}'),
            if ('${r['doctor'] ?? ''}'.isNotEmpty) Text('${ctx.tr('doctor')} : ${r['doctor']}'),
            if ('${r['reason'] ?? ''}'.isNotEmpty) Text('${ctx.tr('reason')} : ${r['reason']}'),
            const SizedBox(height: 14),
            if (canWrite)
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final s in _statuses)
                  ChoiceChip(
                    label: Text(ctx.opt(s)),
                    selected: r['status'] == s,
                    onSelected: (_) async {
                      await _setStatus(r, s);
                      if (ctx.mounted) Navigator.pop(ctx);
                    },
                  ),
              ]),
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => PatientFileScreen(patientId: (r['patient_id'] as num).toInt()),
              ));
            },
            child: Text(ctx.tr('patient_file')),
          ),
          if (canWrite)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _edit(r);
              },
              child: Text(ctx.tr('edit')),
            ),
          if (canWrite)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _delete(r);
              },
              child: Text(ctx.tr('delete')),
            ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('close'))),
        ],
      ),
    );
  }

  Widget _appt(Rec r) {
    final c = _statusColor('${r['status']}');
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: () => _details(r),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(8),
            border: BorderDirectional(start: BorderSide(color: c, width: 4)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${r['time'] ?? ''}', style: TextStyle(color: c, fontWeight: FontWeight.bold)),
            Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
            if ('${r['reason'] ?? ''}'.isNotEmpty)
              Text('${r['reason']}', style: TextStyle(color: cs.outline, fontSize: 12)),
          ]),
        ),
      ),
    );
  }

  Widget _column(int i, double w) {
    final cs = Theme.of(context).colorScheme;
    final day = _day(i);
    final iso = _iso.format(day);
    final today = iso == _iso.format(DateTime.now());
    final items = _rows.where((r) => r['date'] == iso).toList();
    return SizedBox(
      width: w,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(children: [
          Container(
            padding: const EdgeInsets.fromLTRB(10, 6, 4, 6),
            decoration: BoxDecoration(
              color: today ? cs.primaryContainer : cs.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.tr('day_$i'), style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(DateFormat('dd/MM').format(day), style: TextStyle(color: cs.outline, fontSize: 12)),
                ]),
              ),
              if (items.isNotEmpty)
                CircleAvatar(radius: 11, child: Text('${items.length}', style: const TextStyle(fontSize: 11))),
              if (_canWrite)
                IconButton(
                  tooltip: context.tr('add'),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: () => _add(day),
                ),
            ]),
          ),
          const SizedBox(height: 8),
          Expanded(child: ListView(children: [for (final r in items) _appt(r)])),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
      child: Column(children: [
        Row(children: [
          IconButton(
            onPressed: () => _shift(-1),
            icon: Icon(rtl ? Icons.chevron_right : Icons.chevron_left),
          ),
          Text('${_iso.format(_day(0))}  →  ${_iso.format(_day(6))}',
              style: Theme.of(context).textTheme.titleMedium),
          IconButton(
            onPressed: () => _shift(1),
            icon: Icon(rtl ? Icons.chevron_left : Icons.chevron_right),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              setState(() {
                _start = _sunday(DateTime.now());
                _loading = true;
              });
              _load();
            },
            child: Text(context.tr('today')),
          ),
        ]),
        const SizedBox(height: 8),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : LayoutBuilder(builder: (context, cons) {
                  final w = (cons.maxWidth / 7) < 170 ? 170.0 : cons.maxWidth / 7;
                  return SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [for (var i = 0; i < 7; i++) _column(i, w)],
                    ),
                  );
                }),
        ),
      ]),
    );
  }
}

