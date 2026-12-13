import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/cash_data.dart';
import '../pdf/pdf_service.dart';
import '../state/app_state.dart';
import '../util/ts.dart';

/// Daily cash desk: payments of one day, totals per method, closing sheet (PDF).
class CashScreen extends StatefulWidget {
  const CashScreen({super.key});
  @override
  State<CashScreen> createState() => _CashScreenState();
}

class _CashScreenState extends State<CashScreen> {
  static final _iso = DateFormat('yyyy-MM-dd');
  late String _date;
  late bool _mine;
  late Future<CashData> _future;

  String get _user => '${context.read<AppState>().user?['username'] ?? ''}';

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _date = _iso.format(DateTime.now());
    _mine = !app.can(const <String>[]); // admin sees everything, others only their own
    _future = CashData.load(_date, username: _mine ? _user : null);
  }

  void _reload() {
    setState(() {
      _future = CashData.load(_date, username: _mine ? _user : null);
    });
  }

  Future<void> _pick() async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse(_date) ?? DateTime.now(),
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (d == null) return;
    _date = _iso.format(d);
    _reload();
  }

  void _shift(int days) {
    final d = DateTime.tryParse(_date) ?? DateTime.now();
    _date = _iso.format(DateTime(d.year, d.month, d.day + days));
    _reload();
  }

  Widget _stat(String label, String value, IconData icon, Color color) => SizedBox(
        width: 230,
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
                  Text(label, style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
            ]),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final money = NumberFormat('#,##0.00');
    final cur = context.tr('currency');
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final app = context.read<AppState>();
    return FutureBuilder<CashData>(
      future: _future,
      builder: (context, snap) {
        final d = snap.data;
        return ListView(
          padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
          children: [
            Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
              IconButton(
                  onPressed: () => _shift(-1),
                  icon: Icon(rtl ? Icons.chevron_right : Icons.chevron_left)),
              OutlinedButton.icon(
                onPressed: _pick,
                icon: const Icon(Icons.calendar_today, size: 18),
                label: Text(_date),
              ),
              IconButton(
                  onPressed: () => _shift(1),
                  icon: Icon(rtl ? Icons.chevron_left : Icons.chevron_right)),
              ActionChip(
                label: Text(context.tr('today')),
                onPressed: () {
                  _date = _iso.format(DateTime.now());
                  _reload();
                },
              ),
              FilterChip(
                label: Text(context.tr('only_mine')),
                selected: _mine,
                onSelected: (v) {
                  _mine = v;
                  _reload();
                },
              ),
              if (d != null)
                FilledButton.icon(
                  onPressed: () async {
                    await Db.logAudit(_user, 'insert', 'cash_closing', null,
                        '${d.date} ${d.total.toStringAsFixed(2)}');
                    if (!context.mounted) return;
                    await PdfService.cashClosing(
                        context, d, '${app.user?['full_name'] ?? _user}');
                  },
                  icon: const Icon(Icons.picture_as_pdf),
                  label: Text(context.tr('cash_closing')),
                ),
            ]),
            const SizedBox(height: 16),
            if (d == null)
              const Padding(
                  padding: EdgeInsets.all(48), child: Center(child: CircularProgressIndicator()))
            else ...[
              Wrap(spacing: 14, runSpacing: 14, children: [
                _stat('${context.tr('total_collected')} ($cur)', money.format(d.total),
                    Icons.payments, Colors.green),
                _stat(context.tr('payment_count'), '${d.payments.length}', Icons.receipt, Colors.blue),
                _stat('${context.tr('billed_total')} ($cur) · ${d.invoiceCount}',
                    money.format(d.invoiced), Icons.receipt_long, Colors.orange),
              ]),
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final e in d.byMethod.entries)
                  Chip(
                    avatar: const Icon(Icons.account_balance_wallet_outlined, size: 18),
                    label: Text('${context.opt(e.key)} : ${money.format(e.value)}'),
                  ),
              ]),
              const SizedBox(height: 14),
              Card(
                margin: EdgeInsets.zero,
                clipBehavior: Clip.antiAlias,
                child: d.payments.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(child: Text(context.tr('no_data'))),
                      )
                    : SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: DataTable(
                          columns: [
                            DataColumn(label: Text(context.tr('time'))),
                            DataColumn(label: Text(context.tr('invoice_no'))),
                            DataColumn(label: Text(context.tr('patient'))),
                            DataColumn(label: Text(context.tr('method'))),
                            DataColumn(label: Text(context.tr('username'))),
                            DataColumn(label: Text('${context.tr('amount')} ($cur)'), numeric: true),
                          ],
                          rows: [
                            for (final p in d.payments)
                              DataRow(cells: [
                                DataCell(Text(hhmm(p['created_at']))),
                                DataCell(Text('${p['inv_no'] ?? p['bill_id']}')),
                                DataCell(Text('${p['patient']}')),
                                DataCell(Text(context.opt('${p['method']}'))),
                                DataCell(Text('${p['username'] ?? ''}')),
                                DataCell(Text(
                                  money.format((p['amount'] as num).toDouble()),
                                  style: TextStyle(
                                      color: (p['amount'] as num) < 0 ? Colors.red : null),
                                )),
                              ]),
                          ],
                        ),
                      ),
              ),
            ],
          ],
        );
      },
    );
  }
}

