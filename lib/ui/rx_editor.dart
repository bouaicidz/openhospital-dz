import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/rec.dart';
import '../state/app_state.dart';
import '../state/guard.dart';
import '../util/allergy_check.dart';

/// Structured prescription (medicine + quantity + dosage) of one OPD visit.
/// Lines already dispensed are shown read-only. Returns true when saved.
Future<bool?> showRxEditor(BuildContext context, Rec opd) => showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _RxEditor(opd: opd),
    );

String _n(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

class _RxLine {
  int? medicalId;
  String name = '';
  final TextEditingController qty;
  final TextEditingController dosage;
  _RxLine({this.medicalId, this.name = '', double q = 1, String dose = ''})
      : qty = TextEditingController(text: _n(q)),
        dosage = TextEditingController(text: dose);
  double get q => double.tryParse(qty.text.trim().replaceAll(',', '.')) ?? double.nan;
  void dispose() {
    qty.dispose();
    dosage.dispose();
  }
}

class _RxEditor extends StatefulWidget {
  final Rec opd;
  const _RxEditor({required this.opd});
  @override
  State<_RxEditor> createState() => _RxEditorState();
}

class _RxEditorState extends State<_RxEditor> {
  bool _loading = true;
  String _patient = '';
  String _allergies = '';
  List<Rec> _meds = [];
  List<Rec> _done = [];
  Map<int, double> _avail = {};
  final List<_RxLine> _lines = [];
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  Future<void> _init() async {
    final d = Db.db;
    final opdId = (widget.opd['id'] as num).toInt();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final pat = await d.query('patient', where: 'id = ?', whereArgs: [widget.opd['patient_id']]);
    final meds = await d.rawQuery('SELECT id, name, unit FROM medical ORDER BY name COLLATE NOCASE');
    final av = await d.rawQuery(
        'SELECT medical_id, SUM(qty) AS q FROM batch WHERE qty > 0 AND (expiry IS NULL OR expiry >= ?) GROUP BY medical_id',
        [today]);
    final done = await d.rawQuery(
        'SELECT r.quantity, r.dosage, m.name FROM rx_item r JOIN medical m ON m.id = r.medical_id '
        'WHERE r.opd_id = ? AND r.dispensed = 1 ORDER BY r.id',
        [opdId]);
    final open = await d.rawQuery(
        'SELECT r.medical_id, r.quantity, r.dosage, m.name FROM rx_item r JOIN medical m ON m.id = r.medical_id '
        'WHERE r.opd_id = ? AND r.dispensed = 0 ORDER BY r.id',
        [opdId]);
    for (final r in open) {
      _lines.add(_RxLine(
        medicalId: (r['medical_id'] as num).toInt(),
        name: '${r['name']}',
        q: (r['quantity'] as num).toDouble(),
        dose: '${r['dosage'] ?? ''}',
      ));
    }
    if (!mounted) return;
    setState(() {
      _patient = pat.isEmpty ? '' : '${pat.first['last_name']} ${pat.first['first_name']}';
      _allergies = pat.isEmpty ? '' : '${pat.first['allergies'] ?? ''}';
      _meds = meds;
      _done = done;
      _avail = {for (final r in av) (r['medical_id'] as num).toInt(): (r['q'] as num).toDouble()};
      _loading = false;
    });
  }

  Future<_RxLine?> _pick() async {
    final m = await showDialog<Rec>(
      context: context,
      builder: (_) => _MedPicker(meds: _meds, avail: _avail),
    );
    if (m == null) return null;
    return _RxLine(medicalId: (m['id'] as num).toInt(), name: '${m['name']}');
  }

  Future<void> _add() async {
    final l = await _pick();
    if (l != null) setState(() => _lines.add(l));
  }

  Future<void> _change(int i) async {
    final l = await _pick();
    if (l == null) return;
    setState(() {
      _lines[i].medicalId = l.medicalId;
      _lines[i].name = l.name;
    });
    l.dispose();
  }

  Future<void> _save() async {
    try {
      Guard.require(const ['doctor']);
    } on StateError catch (e) {
      setState(() => _error = e.message);
      return;
    }
    for (final l in _lines) {
      if (l.medicalId == null) {
        setState(() => _error = 'required');
        return;
      }
      if (l.q.isNaN || l.q <= 0) {
        setState(() => _error = 'invalid_number');
        return;
      }
    }
    final hits = [
      for (final l in _lines)
        if (allergyWarning(_allergies, l.name) != null)
          '${l.name}  ←  ${allergyWarning(_allergies, l.name)}'
    ];
    if (hits.isNotEmpty) {
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.warning_amber_rounded, color: Colors.red, size: 36),
          title: Text(ctx.tr('allergy_alert')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final h in hits) Text('• $h'),
            const SizedBox(height: 10),
            Text(ctx.tr('allergy_confirm')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(ctx.tr('confirm_anyway')),
            ),
          ],
        ),
      );
      if (go != true) return;
    }
    final opdId = (widget.opd['id'] as num).toInt();
    final user = '${context.read<AppState>().user?['username'] ?? ''}';
    try {
      await Db.db.transaction((tx) async {
        await tx.delete('rx_item', where: 'opd_id = ? AND dispensed = 0', whereArgs: [opdId]);
        for (final l in _lines) {
          await tx.insert('rx_item', {
            'opd_id': opdId,
            'medical_id': l.medicalId,
            'quantity': l.q,
            'dosage': l.dosage.text.trim().isEmpty ? null : l.dosage.text.trim(),
            'dispensed': 0,
          });
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'db_error');
      return;
    }
    await Db.logAudit(user, 'update', 'opd', opdId, 'rx');
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760, maxHeight: 640),
        child: _loading
            ? const SizedBox(height: 200, child: Center(child: CircularProgressIndicator()))
            : Padding(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Expanded(
                      child: Text('${context.tr('prescription')} · $_patient · ${widget.opd['date']}',
                          style: Theme.of(context)
                              .textTheme
                              .titleMedium
                              ?.copyWith(fontWeight: FontWeight.bold)),
                    ),
                    IconButton(
                        onPressed: () => Navigator.pop(context, false),
                        icon: const Icon(Icons.close)),
                  ]),
                  const SizedBox(height: 8),
                  Flexible(
                    child: ListView(shrinkWrap: true, children: [
                      for (final r in _done)
                        ListTile(
                          dense: true,
                          leading: const Icon(Icons.check_circle, color: Colors.green),
                          title: Text('${r['name']} × ${_n((r['quantity'] as num).toDouble())}'),
                          subtitle: Text('${context.tr('dispensed')} · ${r['dosage'] ?? ''}'),
                        ),
                      for (var i = 0; i < _lines.length; i++)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Expanded(
                              flex: 4,
                              child: InkWell(
                                onTap: () => _change(i),
                                child: InputDecorator(
                                  decoration: InputDecoration(
                                    labelText: context.tr('medical'),
                                    isDense: true,
                                    border: const OutlineInputBorder(),
                                    helperText: _lines[i].medicalId == null
                                        ? null
                                        : (allergyWarning(_allergies, _lines[i].name) != null
                                            ? '⚠ ${context.tr('allergy_alert')} : ${allergyWarning(_allergies, _lines[i].name)}'
                                            : '${context.tr('stock_available')} : ${_n(_avail[_lines[i].medicalId] ?? 0)}'),
                                    helperStyle: TextStyle(
                                        color: (_lines[i].medicalId != null &&
                                                allergyWarning(_allergies, _lines[i].name) != null)
                                            ? Colors.red
                                            : null,
                                        fontWeight: FontWeight.w600),
                                  ),
                                  child: Text(_lines[i].name.isEmpty ? context.tr('choose') : _lines[i].name),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 80,
                              child: TextField(
                                controller: _lines[i].qty,
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                decoration: InputDecoration(
                                    labelText: context.tr('quantity'),
                                    isDense: true,
                                    border: const OutlineInputBorder()),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 4,
                              child: TextField(
                                controller: _lines[i].dosage,
                                decoration: InputDecoration(
                                    labelText: context.tr('dosage'),
                                    isDense: true,
                                    border: const OutlineInputBorder()),
                              ),
                            ),
                            IconButton(
                              tooltip: context.tr('delete'),
                              icon: Icon(Icons.delete_outline, color: cs.error),
                              onPressed: () => setState(() => _lines.removeAt(i).dispose()),
                            ),
                          ]),
                        ),
                    ]),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      onPressed: _add,
                      icon: const Icon(Icons.add),
                      label: Text(context.tr('add_medicine')),
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(context.tr(_error!), style: TextStyle(color: cs.error)),
                    ),
                  const SizedBox(height: 12),
                  Row(mainAxisAlignment: MainAxisAlignment.end, children: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: Text(context.tr('cancel'))),
                    const SizedBox(width: 8),
                    FilledButton(onPressed: _save, child: Text(context.tr('save'))),
                  ]),
                ]),
              ),
      ),
    );
  }
}

class _MedPicker extends StatefulWidget {
  final List<Rec> meds;
  final Map<int, double> avail;
  const _MedPicker({required this.meds, required this.avail});
  @override
  State<_MedPicker> createState() => _MedPickerState();
}

class _MedPickerState extends State<_MedPicker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final shown = widget.meds
        .where((m) => '${m['name']}'.toLowerCase().contains(_q.toLowerCase()))
        .toList();
    return Dialog(
      child: SizedBox(
        width: 520,
        height: 520,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(14),
            child: TextField(
              autofocus: true,
              onChanged: (v) => setState(() => _q = v),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: context.tr('search'),
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
              ),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final m in shown)
                ListTile(
                  dense: true,
                  title: Text('${m['name']}'),
                  subtitle: Text('${m['unit'] ?? ''}'),
                  trailing: Text(_n(widget.avail[(m['id'] as num).toInt()] ?? 0),
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: (widget.avail[(m['id'] as num).toInt()] ?? 0) > 0
                              ? null
                              : Colors.red)),
                  onTap: () => Navigator.pop(context, m),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}
