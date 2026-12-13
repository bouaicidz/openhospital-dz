import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/patient_file.dart';
import '../models/rec.dart';
import '../state/app_state.dart';
import '../state/guard.dart';
import '../util/ts.dart';
import 'patient_file_screen.dart';

/// Waiting room: today's tickets in three columns (waiting / in consultation / done).
class QueueScreen extends StatefulWidget {
  const QueueScreen({super.key});
  @override
  State<QueueScreen> createState() => _QueueScreenState();
}

class _QueueScreenState extends State<QueueScreen> {
  List<Rec> _rows = [];
  bool _loading = true;
  Timer? _timer;

  static final _stampFmt = DateFormat('yyyy-MM-dd HH:mm:ss');
  String get _today => DateFormat('yyyy-MM-dd').format(DateTime.now());
  String get _user => '${context.read<AppState>().user?['username'] ?? ''}';

  @override
  void initState() {
    super.initState();
    _load();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await Db.db.rawQuery(
        "SELECT t.id, t.patient_id, t.number, t.reason, t.status, t.urgent, "
        "t.created_at, t.called_at, t.done_at, "
        "p.last_name || ' ' || p.first_name AS name, p.birth_date, p.allergies "
        "FROM ticket t JOIN patient p ON p.id = t.patient_id "
        "WHERE t.date = ? AND t.status <> 'cancelled' "
        "ORDER BY t.urgent DESC, t.number",
        [_today]);
    if (!mounted) return;
    setState(() {
      _rows = r;
      _loading = false;
    });
  }

  void _snack(String key) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.tr(key))));
  }

  Future<void> _checkIn() async {
    try {
      Guard.require(const ['receptionist', 'doctor', 'nurse']);
    } on StateError catch (e) {
      _snack(e.message);
      return;
    }
    final r = await showDialog<Rec>(context: context, builder: (_) => const _CheckInDialog());
    if (r == null) return;
    final pid = (r['patient_id'] as num).toInt();
    final active = _rows.any((t) =>
        (t['patient_id'] as num).toInt() == pid &&
        (t['status'] == 'waiting' || t['status'] == 'in_progress'));
    if (active) {
      _snack('q_already');
      return;
    }
    final user = _user;
    int number = 0;
    await Db.db.transaction((tx) async {
      final n = await tx.rawQuery(
          'SELECT COALESCE(MAX(number), 0) + 1 AS n FROM ticket WHERE date = ?', [_today]);
      number = (n.first['n'] as num).toInt();
      await tx.insert('ticket', {
        'patient_id': pid,
        'date': _today,
        'number': number,
        'reason': r['reason'],
        'urgent': r['urgent'],
        'status': 'waiting',
        'created_at': nowUtc(),
      });
    });
    await Db.logAudit(user, 'insert', 'ticket', null, '#$number');
    await _load();
  }

  Future<void> _setStatus(Rec t, String status) async {
    try {
      Guard.require(const ['receptionist', 'doctor', 'nurse']);
    } on StateError catch (e) {
      _snack(e.message);
      return;
    }
    final now = nowUtc();
    await Db.db.update(
      'ticket',
      {
        'status': status,
        if (status == 'in_progress') 'called_at': now,
        if (status == 'done') 'done_at': now,
      },
      where: 'id = ?',
      whereArgs: [t['id']],
    );
    await Db.logAudit(_user, 'update', 'ticket', (t['id'] as num).toInt(), status);
    await _load();
  }

  int _minutes(Object? from) {
    final t = parseTs(from);
    return t == null ? 0 : DateTime.now().difference(t).inMinutes;
  }

  String _hhmm(Object? v) => hhmm(v);

  Widget _card(Rec t, Color color) {
    final status = '${t['status']}';
    final urgent = t['urgent'] == 1;
    final age = PatientFileData.ageOf(t['birth_date']);
    final reason = '${t['reason'] ?? ''}';
    final allergies = '${t['allergies'] ?? ''}'.trim();
    final cs = Theme.of(context).colorScheme;
    final number = '#${(t['number'] as num).toInt().toString().padLeft(3, '0')}';

    final actions = <Widget>[
      if (status == 'waiting') ...[
        FilledButton.icon(
          onPressed: () => _setStatus(t, 'in_progress'),
          icon: const Icon(Icons.campaign, size: 18),
          label: Text(context.tr('q_call')),
        ),
        TextButton(
          onPressed: () => _setStatus(t, 'cancelled'),
          child: Text(context.tr('q_cancel')),
        ),
      ],
      if (status == 'in_progress')
        FilledButton.icon(
          onPressed: () => _setStatus(t, 'done'),
          icon: const Icon(Icons.check, size: 18),
          label: Text(context.tr('q_finish')),
        ),
    ];

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(number,
                  style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 18)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: InkWell(
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => PatientFileScreen(patientId: (t['patient_id'] as num).toInt()),
                )),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${t['name']}',
                      style: Theme.of(context)
                          .textTheme
                          .titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                  Text([
                    if (age != null) '$age ${context.tr('years')}',
                    if (reason.isNotEmpty) reason,
                  ].join(' · ')),
                ]),
              ),
            ),
            if (urgent)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.red.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(context.tr('q_urgent'),
                    style: const TextStyle(
                        color: Colors.red, fontWeight: FontWeight.w700, fontSize: 12)),
              ),
          ]),
          if (allergies.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                const Icon(Icons.warning_amber_rounded, size: 16, color: Colors.red),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(allergies,
                      style: const TextStyle(color: Colors.red, fontSize: 12)),
                ),
              ]),
            ),
          const SizedBox(height: 8),
          if (status == 'waiting')
            Text('${context.tr('q_waiting_since')} ${_minutes(t['created_at'])} ${context.tr('min')}',
                style: TextStyle(color: cs.outline)),
          if (status == 'in_progress')
            Text('${_hhmm(t['called_at'])} · ${_minutes(t['called_at'])} ${context.tr('min')}',
                style: TextStyle(color: cs.outline)),
          if (status == 'done')
            Text('${_hhmm(t['called_at'])} → ${_hhmm(t['done_at'])}',
                style: TextStyle(color: cs.outline)),
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, children: actions),
          ],
        ]),
      ),
    );
  }

  Widget _section(String titleKey, Color color, List<Rec> items, {required bool scroll}) {
    final cs = Theme.of(context).colorScheme;
    final header = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        Expanded(
          child: Text(context.tr(titleKey),
              style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 16)),
        ),
        CircleAvatar(
          radius: 13,
          backgroundColor: color,
          child: Text('${items.length}',
              style: const TextStyle(color: Colors.white, fontSize: 12)),
        ),
      ]),
    );
    final cards = items.isEmpty
        ? [Padding(
            padding: const EdgeInsets.all(16),
            child: Text(context.tr('q_empty'), style: TextStyle(color: cs.outline)),
          )]
        : [for (final t in items) _card(t, color)];
    if (scroll) {
      return Column(children: [header, Expanded(child: ListView(children: cards))]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, ...cards]);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final waiting = _rows.where((t) => t['status'] == 'waiting').toList();
    final inProgress = _rows.where((t) => t['status'] == 'in_progress').toList();
    final done = _rows.where((t) => t['status'] == 'done').toList().reversed.toList();

    final controls = Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.icon(
          onPressed: _checkIn,
          icon: const Icon(Icons.how_to_reg),
          label: Text(context.tr('q_add')),
        ),
        FilledButton.tonalIcon(
          onPressed: waiting.isEmpty ? null : () => _setStatus(waiting.first, 'in_progress'),
          icon: const Icon(Icons.campaign),
          label: Text(context.tr('q_call_next')),
        ),
        IconButton(
          tooltip: context.tr('refresh'),
          onPressed: _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
      child: LayoutBuilder(builder: (context, cons) {
        final wide = cons.maxWidth >= 900;
        final cols = [
          ('q_waiting', Colors.orange, waiting),
          ('q_in_progress', Colors.blue, inProgress),
          ('q_done', Colors.green, done),
        ];
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          controls,
          const SizedBox(height: 14),
          Expanded(
            child: wide
                ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (var i = 0; i < cols.length; i++) ...[
                      if (i > 0) const SizedBox(width: 16),
                      Expanded(child: _section(cols[i].$1, cols[i].$2, cols[i].$3, scroll: true)),
                    ],
                  ])
                : ListView(children: [
                    for (final c in cols) ...[
                      _section(c.$1, c.$2, c.$3, scroll: false),
                      const SizedBox(height: 16),
                    ],
                  ]),
          ),
        ]);
      }),
    );
  }
}

/// Pick a patient (search by name/phone), optional reason and urgency.
class _CheckInDialog extends StatefulWidget {
  const _CheckInDialog();
  @override
  State<_CheckInDialog> createState() => _CheckInDialogState();
}

class _CheckInDialogState extends State<_CheckInDialog> {
  List<Rec> _res = [];
  Rec? _sel;
  int _seq = 0;
  bool _urgent = false;
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _search(String text) async {
    final mine = ++_seq;
    final t = text.trim();
    if (t.isEmpty) {
      setState(() => _res = []);
      return;
    }
    final q = '%$t%';
    final r = await Db.db.rawQuery(
        "SELECT id, last_name, first_name, birth_date, phone FROM patient "
        "WHERE last_name LIKE ? OR first_name LIKE ? OR phone LIKE ? "
        "OR (last_name || ' ' || first_name) LIKE ? "
        "ORDER BY last_name COLLATE NOCASE LIMIT 15",
        [q, q, q, q]);
    if (!mounted || mine != _seq) return;
    setState(() => _res = r);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Dialog(
      child: SizedBox(
        width: 520,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(context.tr('q_add'),
                style: Theme.of(context)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 14),
            if (_sel == null) ...[
              TextField(
                autofocus: true,
                onChanged: _search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: context.tr('q_pick_patient'),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                  isDense: true,
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: ListView(shrinkWrap: true, children: [
                  for (final r in _res)
                    ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 16,
                        backgroundColor: cs.primaryContainer,
                        child: Text(
                          ('${r['last_name']}'.isEmpty ? '' : '${r['last_name']}'[0]).toUpperCase(),
                          style: TextStyle(color: cs.onPrimaryContainer, fontSize: 13),
                        ),
                      ),
                      title: Text('${r['last_name']} ${r['first_name']}'),
                      subtitle: Text([
                        if ('${r['birth_date'] ?? ''}'.isNotEmpty) '${r['birth_date']}',
                        if ('${r['phone'] ?? ''}'.isNotEmpty) '${r['phone']}',
                      ].join(' · ')),
                      onTap: () => setState(() => _sel = r),
                    ),
                ]),
              ),
            ] else ...[
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person),
                title: Text('${_sel!['last_name']} ${_sel!['first_name']}'),
                trailing: IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() => _sel = null),
                ),
              ),
              TextField(
                controller: _reason,
                decoration: InputDecoration(
                  labelText: context.tr('reason'),
                  border: const OutlineInputBorder(),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('q_urgent')),
                value: _urgent,
                onChanged: (v) => setState(() => _urgent = v),
              ),
            ],
            const SizedBox(height: 12),
            Row(mainAxisAlignment: MainAxisAlignment.end, children: [
              TextButton(
                  onPressed: () => Navigator.pop(context), child: Text(context.tr('cancel'))),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _sel == null
                    ? null
                    : () => Navigator.pop(context, <String, Object?>{
                          'patient_id': _sel!['id'],
                          'reason': _reason.text.trim().isEmpty ? null : _reason.text.trim(),
                          'urgent': _urgent ? 1 : 0,
                        }),
                child: Text(context.tr('save')),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
