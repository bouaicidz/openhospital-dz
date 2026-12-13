import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/payment.dart';
import '../models/rec.dart';
import '../state/app_state.dart';
import '../state/guard.dart';
import '../util/db_errors.dart';
import '../util/ts.dart';

/// Multi-line invoice editor. Returns true when something was saved.
Future<bool?> showInvoiceEditor(BuildContext context, Rec? bill) => showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _InvoiceEditor(bill: bill),
    );

String _fmtNum(double v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

double _parse(String s) => double.tryParse(s.trim().replaceAll(',', '.')) ?? double.nan;

class _Line {
  final TextEditingController desc;
  final TextEditingController qty;
  final TextEditingController price;

  _Line({String d = '', double q = 1, double p = 0})
      : desc = TextEditingController(text: d),
        qty = TextEditingController(text: _fmtNum(q)),
        price = TextEditingController(text: _fmtNum(p));

  double get total {
    final q = _parse(qty.text), p = _parse(price.text);
    return (q.isNaN || p.isNaN) ? 0 : q * p;
  }

  bool get isBlank => desc.text.trim().isEmpty && (_parse(price.text).isNaN || _parse(price.text) == 0);

  void dispose() {
    desc.dispose();
    qty.dispose();
    price.dispose();
  }
}

class _InvoiceEditor extends StatefulWidget {
  final Rec? bill;
  const _InvoiceEditor({required this.bill});

  @override
  State<_InvoiceEditor> createState() => _InvoiceEditorState();
}

class _InvoiceEditorState extends State<_InvoiceEditor> {
  bool _loading = true;
  List<MapEntry<int, String>> _patients = [];
  List<Rec> _exams = [];
  List<Rec> _meds = [];
  int? _patientId;
  String _date = DateFormat('yyyy-MM-dd').format(DateTime.now());
  final List<_Line> _lines = [];
  final _paid = TextEditingController(text: '0');
  String? _error;
  String _method = 'cash';

  /// After the first payment the invoice lines are frozen (correct by cancelling and re-issuing).
  bool get _locked {
    final b = widget.bill;
    return b != null && (((b['paid_amount'] as num?) ?? 0) > 0.005 || b['cancelled'] == 1);
  }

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
    _paid.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    final d = Db.db;
    final pats = await d.rawQuery(
        "SELECT id, last_name || ' ' || first_name AS label FROM patient ORDER BY last_name COLLATE NOCASE");
    final exams = await d.query('exam', orderBy: 'name COLLATE NOCASE');
    final meds = await d.query('medical', orderBy: 'name COLLATE NOCASE');
    final b = widget.bill;
    if (b != null) {
      _patientId = (b['patient_id'] as num).toInt();
      _date = '${b['date']}';
      _paid.text = _fmtNum((b['paid_amount'] as num?)?.toDouble() ?? 0);
      final items = await d.query('bill_item',
          where: 'bill_id = ?', whereArgs: [b['id']], orderBy: 'id');
      if (items.isEmpty) {
        _lines.add(_Line(d: '${b['description']}', q: 1, p: (b['amount'] as num).toDouble()));
      } else {
        for (final it in items) {
          _lines.add(_Line(
              d: '${it['description']}',
              q: (it['qty'] as num).toDouble(),
              p: (it['unit_price'] as num).toDouble()));
        }
      }
    } else {
      _lines.add(_Line());
    }
    if (!mounted) return;
    setState(() {
      _patients = [for (final r in pats) MapEntry((r['id'] as num).toInt(), '${r['label']}')];
      _exams = exams;
      _meds = meds;
      _loading = false;
    });
  }

  double get _total => _lines.fold<double>(0, (a, l) => a + l.total);

  Future<void> _pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_date) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d != null) setState(() => _date = DateFormat('yyyy-MM-dd').format(d));
  }

  Future<void> _pickItem(List<Rec> items, String priceKey) async {
    final it = await showDialog<Rec>(
      context: context,
      builder: (_) => _Picker(items: items, priceKey: priceKey),
    );
    if (it == null) return;
    setState(() {
      final line = _Line(
          d: '${it['name']}', q: 1, p: (it[priceKey] as num?)?.toDouble() ?? 0);
      if (_lines.length == 1 && _lines.first.isBlank) {
        _lines.first.dispose();
        _lines[0] = line;
      } else {
        _lines.add(line);
      }
    });
  }

  Future<void> _save() async {
    final bill = widget.bill;
    final user = Guard.username;
    try {
      Guard.require(const ['receptionist']);
    } on StateError catch (e) {
      setState(() => _error = e.message);
      return;
    }
    final paid = _parse(_paid.text.trim().isEmpty ? '0' : _paid.text);
    if (paid.isNaN || paid < 0) {
      setState(() => _error = 'invalid_number');
      return;
    }

    // ---- lines: not read when the invoice is locked
    final items = <Rec>[];
    var total = 0.0;
    if (_locked) {
      total = (bill!['amount'] as num).toDouble();
    } else {
      String? err;
      for (final l in _lines) {
        if (l.isBlank) continue;
        final q = _parse(l.qty.text), p = _parse(l.price.text);
        if (l.desc.text.trim().isEmpty) {
          err = 'required';
          break;
        }
        if (q.isNaN || p.isNaN || q <= 0 || p < 0) {
          err = 'invalid_number';
          break;
        }
        items.add({
          'description': l.desc.text.trim(),
          'qty': q,
          'unit_price': double.parse(p.toStringAsFixed(2)),
        });
      }
      for (final it in items) {
        total += (it['qty'] as double) * (it['unit_price'] as double);
      }
      total = double.parse(total.toStringAsFixed(2));
      if (err == null && _patientId == null) err = 'required';
      if (err == null && items.isEmpty) err = 'no_lines';
      if (err == null && total <= 0) err = 'invalid_number';
      if (err != null) {
        setState(() => _error = err);
        return;
      }
    }
    if (paid > total + 0.005) {
      setState(() => _error = 'overpaid');
      return;
    }

    var billId = bill == null ? 0 : (bill['id'] as num).toInt();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    try {
      await Db.db.transaction((tx) async {
        if (!_locked) {
          final summary = items.length == 1
              ? '${items.first['description']}'
              : '${items.first['description']} +${items.length - 1}';
          final values = <String, Object?>{
            'patient_id': _patientId,
            'date': _date,
            'description': summary,
            'amount': total,
          };
          if (bill == null) {
            values['inv_no'] = await Db.nextInvoiceNo(tx, _date);
            billId = await tx.insert('bill', values);
          } else {
            await tx.update('bill', values, where: 'id = ?', whereArgs: [billId]);
            await tx.delete('bill_item', where: 'bill_id = ?', whereArgs: [billId]);
          }
          for (final it in items) {
            await tx.insert('bill_item', {...it, 'bill_id': billId});
          }
        }
        // The payment history is the source of truth: money received (or given back)
        // by this save becomes a payment row; the database derives paid_amount from it.
        final current = bill == null
            ? 0.0
            : ((await tx.query('bill', columns: ['paid_amount'], where: 'id = ?', whereArgs: [billId]))
                    .first['paid_amount'] as num)
                .toDouble();
        final delta = double.parse((paid - current).toStringAsFixed(2));
        if (delta.abs() > 0.005) {
          if (delta < 0 && !Guard.isAdmin) throw StateError('refund_admin_only');
          await tx.insert('payment', {
            'bill_id': billId,
            'date': today,
            'amount': delta,
            'method': _method,
            'username': user,
            'created_at': nowUtc(),
          });
        }
        await Db.logAuditTx(tx, user, bill == null ? 'insert' : 'update', 'bill', billId,
            detail: 'total ${total.toStringAsFixed(2)} paid ${paid.toStringAsFixed(2)}');
      });
    } on StateError catch (e) {
      if (mounted) setState(() => _error = e.message);
      return;
    } catch (e) {
      if (mounted) setState(() => _error = dbErrorKey(e));
      return;
    }
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,##0.00');
    final cur = context.tr('currency');
    final cs = Theme.of(context).colorScheme;
    final paid = _parse(_paid.text.isEmpty ? '0' : _paid.text);
    final balance = _total - (paid.isNaN ? 0 : paid);

    InputDecoration dense(String? hint) => InputDecoration(
          isDense: true,
          hintText: hint,
          border: const OutlineInputBorder(),
        );

    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880, maxHeight: 680),
        child: _loading
            ? const SizedBox(height: 200, child: Center(child: CircularProgressIndicator()))
            : Padding(
                padding: const EdgeInsets.all(20),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Row(children: [
                    Expanded(
                      child: Text(
                        widget.bill == null ? context.tr('invoice') : '${context.tr('invoice')} N° ${widget.bill!['id']}',
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(fontWeight: FontWeight.bold),
                      ),
                    ),
                    IconButton(
                        onPressed: () => Navigator.pop(context, false),
                        icon: const Icon(Icons.close)),
                  ]),
                  const SizedBox(height: 8),
                  if (_locked)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.orange.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(context.tr('bill_locked'),
                          style: const TextStyle(color: Colors.orange)),
                    ),
                  Row(children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<int>(
                        value: _patientId,
                        isExpanded: true,
                        decoration: InputDecoration(
                            labelText: '${context.tr('patient')} *',
                            border: const OutlineInputBorder(),
                            isDense: true),
                        items: [
                          for (final p in _patients)
                            DropdownMenuItem(value: p.key, child: Text(p.value)),
                        ],
                        onChanged: _locked ? null : (v) => setState(() => _patientId = v),
                      ),
                    ),
                    const SizedBox(width: 12),
                    OutlinedButton.icon(
                      onPressed: _locked ? null : _pickDate,
                      icon: const Icon(Icons.calendar_today, size: 18),
                      label: Text(_date),
                    ),
                  ]),
                  const SizedBox(height: 14),
                  Row(children: [
                    Expanded(
                        flex: 5,
                        child: Text(context.tr('description'),
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                    const SizedBox(width: 8),
                    SizedBox(
                        width: 80,
                        child: Text(context.tr('quantity'),
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                    const SizedBox(width: 8),
                    SizedBox(
                        width: 120,
                        child: Text(context.tr('unit_price'),
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                    const SizedBox(width: 8),
                    SizedBox(
                        width: 110,
                        child: Text(context.tr('total'),
                            textAlign: TextAlign.end,
                            style: const TextStyle(fontWeight: FontWeight.w700))),
                    const SizedBox(width: 48),
                  ]),
                  const SizedBox(height: 6),
                  Flexible(
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (var i = 0; i < _lines.length; i++)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(children: [
                              Expanded(
                                flex: 5,
                                child: TextField(
                                  controller: _lines[i].desc,
                                  readOnly: _locked,
                                  decoration: dense(null),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 80,
                                child: TextField(
                                  controller: _lines[i].qty,
                                  readOnly: _locked,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(decimal: true),
                                  decoration: dense(null),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 120,
                                child: TextField(
                                  controller: _lines[i].price,
                                  readOnly: _locked,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(decimal: true),
                                  decoration: dense(null),
                                  onChanged: (_) => setState(() {}),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 110,
                                child: Text(money.format(_lines[i].total),
                                    textAlign: TextAlign.end),
                              ),
                              IconButton(
                                tooltip: context.tr('delete'),
                                icon: Icon(Icons.delete_outline, color: cs.error),
                                onPressed: (_lines.length <= 1 || _locked)
                                    ? null
                                    : () => setState(() {
                                          _lines.removeAt(i).dispose();
                                        }),
                              ),
                            ]),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      OutlinedButton.icon(
                        onPressed: _locked ? null : () => setState(() => _lines.add(_Line())),
                        icon: const Icon(Icons.add),
                        label: Text(context.tr('add_line')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _locked ? null : () => _pickItem(_exams, 'price'),
                        icon: const Icon(Icons.biotech_outlined),
                        label: Text(context.tr('from_exams')),
                      ),
                      OutlinedButton.icon(
                        onPressed: _locked ? null : () => _pickItem(_meds, 'price'),
                        icon: const Icon(Icons.medication_outlined),
                        label: Text(context.tr('from_medicines')),
                      ),
                    ]),
                  ),
                  const Divider(height: 28),
                  Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      Text('${context.tr('total')} : ${money.format(_total)} $cur',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                      const SizedBox(width: 24),
                      SizedBox(
                        width: 170,
                        child: TextField(
                          controller: _paid,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true),
                          decoration: InputDecoration(
                              labelText: context.tr('paid_amount'),
                              isDense: true,
                              border: const OutlineInputBorder()),
                          onChanged: (_) => setState(() {}),
                        ),
                      ),
                      SizedBox(
                        width: 190,
                        child: DropdownButtonFormField<String>(
                          value: _method,
                          isExpanded: true,
                          decoration: InputDecoration(
                              labelText: context.tr('method'),
                              isDense: true,
                              border: const OutlineInputBorder()),
                          items: [
                            for (final m in payMethods)
                              DropdownMenuItem(value: m, child: Text(context.opt(m))),
                          ],
                          onChanged: (v) => setState(() => _method = v ?? 'cash'),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Text('${context.tr('balance')} : ${money.format(balance)} $cur',
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: balance > 0.005 ? Colors.orange : Colors.green)),
                    ],
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(context.tr(_error!), style: TextStyle(color: cs.error)),
                    ),
                  const SizedBox(height: 14),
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

/// Searchable list of exams or medicines with their price.
class _Picker extends StatefulWidget {
  final List<Rec> items;
  final String priceKey;
  const _Picker({required this.items, required this.priceKey});

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  String _q = '';

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,##0.00');
    final shown = widget.items
        .where((r) => '${r['name']}'.toLowerCase().contains(_q.toLowerCase()))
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
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                isDense: true,
              ),
            ),
          ),
          Expanded(
            child: ListView(children: [
              for (final r in shown)
                ListTile(
                  dense: true,
                  title: Text('${r['name']}'),
                  trailing: Text(money.format((r[widget.priceKey] as num?)?.toDouble() ?? 0)),
                  onTap: () => Navigator.pop(context, r),
                ),
            ]),
          ),
        ]),
      ),
    );
  }
}
