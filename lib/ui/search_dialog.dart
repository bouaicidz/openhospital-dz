import 'package:flutter/material.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import 'patient_file_screen.dart';

/// Ctrl+K: find a patient by name, phone or insurance number and open the file.
Future<void> showPatientSearch(BuildContext context) =>
    showDialog<void>(context: context, builder: (_) => const _SearchDialog());

class _SearchDialog extends StatefulWidget {
  const _SearchDialog();

  @override
  State<_SearchDialog> createState() => _SearchDialogState();
}

class _SearchDialogState extends State<_SearchDialog> {
  List<Map<String, Object?>> _results = [];
  String _text = '';
  int _seq = 0;

  Future<void> _search(String text) async {
    final mine = ++_seq;
    final t = text.trim();
    if (t.isEmpty) {
      setState(() {
        _text = '';
        _results = [];
      });
      return;
    }
    final q = '%$t%';
    // A scanned patient card types "OHDZ:PAT:000123" followed by Enter.
    final scan = RegExp(r'^OHDZ:PAT:(\d+)$').firstMatch(t);
    final r = scan != null
        ? await Db.db.rawQuery(
            'SELECT id, last_name, first_name, phone, birth_date, insurance_no FROM patient WHERE id = ?',
            [int.parse(scan[1]!)])
        : await Db.db.rawQuery(
        "SELECT id, last_name, first_name, phone, birth_date, insurance_no FROM patient "
        "WHERE last_name LIKE ? OR first_name LIKE ? OR phone LIKE ? OR insurance_no LIKE ? "
        "OR (last_name || ' ' || first_name) LIKE ? OR (first_name || ' ' || last_name) LIKE ? "
        "ORDER BY last_name COLLATE NOCASE LIMIT 20",
        [q, q, q, q, q, q]);
    if (!mounted || mine != _seq) return; // a newer query is already running
    setState(() {
      _text = t;
      _results = r;
    });
  }

  void _open(Map<String, Object?> r) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    final id = (r['id'] as num).toInt();
    nav.pop();
    nav.push(MaterialPageRoute<void>(builder: (_) => PatientFileScreen(patientId: id)));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Dialog(
      child: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: TextField(
                autofocus: true,
                onChanged: _search,
                onSubmitted: (v) async {
                  await _search(v);
                  if (_results.length == 1) _open(_results.first);
                },
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: context.tr('search_everything'),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                ),
              ),
            ),
            if (_text.isNotEmpty && _results.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: Text(context.tr('no_results'), style: TextStyle(color: cs.outline)),
              ),
            if (_results.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 380),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final r in _results)
                      ListTile(
                        leading: CircleAvatar(
                          backgroundColor: cs.primaryContainer,
                          child: Text(
                            ('${r['last_name']}'.isEmpty ? '' : '${r['last_name']}'[0]).toUpperCase(),
                            style: TextStyle(color: cs.onPrimaryContainer),
                          ),
                        ),
                        title: Text('${r['last_name']} ${r['first_name']}'),
                        subtitle: Text([
                          if ('${r['birth_date'] ?? ''}'.isNotEmpty) '${r['birth_date']}',
                          if ('${r['phone'] ?? ''}'.isNotEmpty) '${r['phone']}',
                          if ('${r['insurance_no'] ?? ''}'.isNotEmpty) '${r['insurance_no']}',
                        ].join('  ·  ')),
                        trailing: const Icon(Icons.folder_shared_outlined),
                        onTap: () => _open(r),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
