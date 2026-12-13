import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../db/db.dart';
import '../l10n/strings.dart';

/// Bell with the number of things that need attention (stock, appointments, unpaid bills).
class AlertsButton extends StatefulWidget {
  const AlertsButton({super.key});
  @override
  State<AlertsButton> createState() => _AlertsButtonState();
}

class _AlertsButtonState extends State<AlertsButton> {
  int _low = 0, _appts = 0, _unpaid = 0, _expiry = 0, _backup = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final d = Db.db;
    Future<int> count(String sql, [List<Object?> a = const []]) async =>
        ((await d.rawQuery(sql, a)).first.values.first as num).toInt();
    final today = DateFormat('yyyy-MM-dd').format(DateTime.now());
    final low = await count('SELECT COUNT(*) FROM medical WHERE min_stock > 0 AND stock <= min_stock');
    final appts = await count(
        "SELECT COUNT(*) FROM appointment WHERE date = ? AND status = 'scheduled'", [today]);
    final unpaid = await count('SELECT COUNT(*) FROM bill WHERE paid = 0 AND cancelled = 0');
    final limit =
        DateFormat('yyyy-MM-dd').format(DateTime.now().add(const Duration(days: 30)));
    final expiry = await count(
        'SELECT COUNT(*) FROM batch WHERE qty > 0 AND expiry IS NOT NULL AND expiry <= ?', [limit]);
    final age = await Db.backupAgeDays();
    if (!mounted) return;
    setState(() {
      _backup = (age == null || age >= 2) ? 1 : 0;
      _expiry = expiry;
      _low = low;
      _appts = appts;
      _unpaid = unpaid;
    });
  }

  Future<void> _open() async {
    await _load();
    if (!mounted) return;
    Widget row(IconData icon, Color color, String key, int n) => ListTile(
          leading: Icon(icon, color: n > 0 ? color : Colors.grey),
          title: Text(context.tr(key)),
          trailing: Text('$n', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.tr('notifications')),
        content: SizedBox(
          width: 380,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            row(Icons.warning_amber_rounded, Colors.orange, 'alert_low_stock', _low),
            row(Icons.backup_outlined, Colors.red, 'alert_backup', _backup),
            row(Icons.event_busy, Colors.deepOrange, 'alert_expiry', _expiry),
            row(Icons.event_available, Colors.blue, 'alert_appointments', _appts),
            row(Icons.receipt_long, Colors.red, 'alert_unpaid', _unpaid),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('close'))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = _low + _appts + _unpaid + _expiry + _backup;
    return IconButton(
      tooltip: context.tr('notifications'),
      onPressed: _open,
      icon: Badge(
        isLabelVisible: total > 0,
        label: Text('$total'),
        child: const Icon(Icons.notifications_outlined),
      ),
    );
  }
}
