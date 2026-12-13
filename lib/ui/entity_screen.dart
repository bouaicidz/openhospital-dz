import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/entity.dart';
import '../state/guard.dart';
import '../util/app_log.dart';
import '../util/db_errors.dart';
import '../state/app_state.dart';
import '../util/files.dart';
import 'entity_form.dart';

/// Red = expired, orange = within 30 days, amber = within 90 days, null = fine.
Color? _expiryColor(String iso) {
  final d = DateTime.tryParse(iso);
  if (d == null) return null;
  final days = d.difference(DateTime.now()).inDays;
  if (d.isBefore(DateTime.now().subtract(const Duration(days: 1)))) return Colors.red;
  if (days <= 30) return Colors.orange;
  if (days <= 90) return Colors.amber.shade800;
  return null;
}

Color _statusColor(String v) {
  switch (v) {
    case 'done':
    case 'discharged':
      return Colors.green;
    case 'scheduled':
    case 'admitted':
      return Colors.blue;
    case 'pending':
      return Colors.orange;
    case 'cancelled':
      return Colors.red;
    default:
      return Colors.grey;
  }
}

/// Generic list + add/edit/delete screen driven by an [Entity] definition:
/// search, column sorting, pagination, status badges, CSV export, activity log.
class EntityScreen extends StatefulWidget {
  final Entity entity;
  const EntityScreen({super.key, required this.entity});

  @override
  State<EntityScreen> createState() => _EntityScreenState();
}

class _EntityScreenState extends State<EntityScreen> {
  static const int _pageSize = 50;

  List<Rec> _rows = [];
  Map<String, Map<int, String>> _fk = {};
  String _query = '';
  bool _loading = true;
  int? _sortCol;
  bool _asc = true;
  int _page = 0;
  final _vc = ScrollController();

  Entity get e => widget.entity;
  List<Field> get _cols =>
      e.fields.where((f) => f.inList && f.type != FType.password).toList();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _vc.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final rows = await Db.db.query(e.table, where: e.where, orderBy: e.orderBy);
    final fk = <String, Map<int, String>>{};
    for (final f in e.fields.where((f) => f.type == FType.fk)) {
      final opts = await Db.db.rawQuery(f.fkSql!);
      fk[f.key] = {for (final o in opts) (o['id'] as num).toInt(): '${o['label']}'};
    }
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _fk = fk;
      _loading = false;
    });
  }

  String _show(Field f, Object? v) {
    if (v == null) return '';
    switch (f.type) {
      case FType.bool:
        return v == 1 ? '✓' : '—';
      case FType.fk:
        return _fk[f.key]?[(v as num).toInt()] ?? '$v';
      case FType.select:
        return context.opt('$v');
      case FType.number:
        return (v is num && v == v.roundToDouble()) ? '${v.toInt()}' : '$v';
      default:
        return '$v';
    }
  }

  Widget _cell(Field f, Rec r) {
    final v = r[f.key];
    if (f.type == FType.bool) {
      return Icon(v == 1 ? Icons.check_circle : Icons.cancel_outlined,
          size: 20, color: v == 1 ? Colors.green : Colors.grey);
    }
    if (f.type == FType.select && f.key == 'status' && v != null) {
      final c = _statusColor('$v');
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.15),
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(context.opt('$v'),
            style: TextStyle(color: c, fontWeight: FontWeight.w600, fontSize: 12)),
      );
    }
    final text = _show(f, v);
    if (f.key == 'expiry' && v != null) {
      final c = _expiryColor('$v');
      if (c != null) {
        return Text(text, style: TextStyle(color: c, fontWeight: FontWeight.w700));
      }
    }
    if (e.table == 'medical' && f.key == 'stock') {
      final stock = (v as num?)?.toDouble() ?? 0;
      final min = (r['min_stock'] as num?)?.toDouble() ?? 0;
      if (min > 0 && stock <= min) {
        return Text(text,
            style: const TextStyle(color: Colors.red, fontWeight: FontWeight.bold));
      }
    }
    return Text(text);
  }

  Object? _sortKey(Field f, Rec r) {
    if (f.type == FType.fk || f.type == FType.select) return _show(f, r[f.key]).toLowerCase();
    final v = r[f.key];
    return v is String ? v.toLowerCase() : v;
  }

  int _cmp(Object? a, Object? b) {
    if (a == null && b == null) return 0;
    if (a == null) return -1;
    if (b == null) return 1;
    if (a is num && b is num) return a.compareTo(b);
    return '$a'.compareTo('$b');
  }

  List<Rec> _visible() {
    final q = _query.trim().toLowerCase();
    final cols = _cols;
    final list = _rows
        .where((r) =>
            q.isEmpty || cols.any((f) => _show(f, r[f.key]).toLowerCase().contains(q)))
        .toList();
    final sc = _sortCol;
    if (sc != null && sc < cols.length) {
      final f = cols[sc];
      list.sort((a, b) => _asc ? _cmp(_sortKey(f, a), _sortKey(f, b)) : _cmp(_sortKey(f, b), _sortKey(f, a)));
    }
    return list;
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _guard(Future<void> Function() action) async {
    try {
      await action();
      await _load();
      _snack(context.tr('done'));
    } on StateError catch (ex) {
      _snack(context.tr(ex.message));
    } on DatabaseException catch (ex) {
      AppLog.error('db.${e.table}', ex);
      _snack(context.tr(dbErrorKey(ex, table: e.table)));
    } catch (ex, st) {
      AppLog.error('screen.${e.table}', ex, st);
      _snack(context.tr('db_error'));
    }
  }

  String get _username => '${context.read<AppState>().user?['username'] ?? ''}';

  Future<void> _edit(Rec? row) async {
    if (e.customEditor != null) {
      final saved = await e.customEditor!(context, row);
      if (saved == true) {
        await _load();
        _snack(context.tr('done'));
      }
      return;
    }
    final result = await showDialog<Rec>(
      context: context,
      builder: (_) => EntityForm(entity: e, initial: row, fk: _fk),
    );
    if (result == null) return;
    final user = _username;
    int? recordId = row == null ? null : (row['id'] as num).toInt();
    await _guard(() async {
      Guard.require(e.writeRoles);
      await Db.db.transaction((tx) async {
        final values = e.beforeSave != null ? e.beforeSave!(result) : result;
        final neu = row == null ? values : {...values, 'id': row['id']};
        await e.onChange?.call(tx, row, neu);
        if (row == null) {
          recordId = await tx.insert(e.table, values);
        } else {
          await tx.update(e.table, values, where: 'id = ?', whereArgs: [row['id']]);
        }
        await e.onSaved?.call(tx, {...values, 'id': recordId}, recordId!);
        // The audit entry is part of the same transaction: no change without a trace.
        await Db.logAuditTx(tx, user, row == null ? 'insert' : 'update', e.table, recordId,
            oldJson: _json(row), newJson: _json(values));
      });
    });
  }

  Future<void> _delete(Rec row) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(context.tr('confirm_delete')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: Text(context.tr('cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(context.tr('delete'))),
        ],
      ),
    );
    if (ok != true) return;
    final user = _username;
    await _guard(() async {
      Guard.require(e.writeRoles);
      if (!e.allowDelete) throw StateError('forbidden');
      await Db.db.transaction((tx) async {
        await e.onChange?.call(tx, row, null);
        await tx.delete(e.table, where: 'id = ?', whereArgs: [row['id']]);
        await Db.logAuditTx(tx, user, 'delete', e.table, (row['id'] as num).toInt(),
            oldJson: _json(row));
      });
    });
  }

  /// Record as JSON for the audit trail (never the password hash).
  String? _json(Rec? r) {
    if (r == null) return null;
    final m = Map<String, Object?>.of(r)
      ..remove('password_hash')
      ..remove('password');
    return jsonEncode(m);
  }

  /// CSV cell. A text starting with = + - @ would be run as a formula by Excel
  /// (CSV injection), so it is prefixed with an apostrophe. Numbers are left alone.
  String _csv(String s, {bool numeric = false}) {
    var t = s;
    final isNumber = numeric && double.tryParse(t.replaceAll(',', '.')) != null;
    if (!isNumber && t.isNotEmpty && '=+-@\t\r'.contains(t[0])) t = "'$t";
    return '"${t.replaceAll('"', '""')}"';
  }

  /// Exports the filtered rows (all pages) as a UTF-8 CSV that Excel opens correctly.
  Future<void> _export() async {
    try {
      final fields = e.fields.where((f) => f.type != FType.password).toList();
      final rows = _visible();
      final sb = StringBuffer('\uFEFF');
      sb.writeln(fields.map((f) => _csv(context.tr(f.label))).join(';'));
      for (final r in rows) {
        sb.writeln(fields
            .map((f) => _csv(_show(f, r[f.key]), numeric: f.type == FType.number))
            .join(';'));
      }
      final dir = await subDir('Exports');
      final file = File(p.join(dir.path, '${e.table}_${Db.stamp()}.csv'));
      await file.writeAsString(sb.toString(), flush: true);
      await Db.logAudit(_username, 'export', e.table, null, '${rows.length} rows (csv)');
      try {
        await openPath(file.path);
      } catch (ex, st) {
        AppLog.error('export.open', ex, st);
      }
      _snack('${context.tr('exported')} ${file.path}');
    } catch (ex, st) {
      AppLog.error('export', ex, st);
      _snack(context.tr('db_error'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = context.read<AppState>().can(e.writeRoles);
    final showActions = canWrite || e.rowActions.isNotEmpty;
    final cols = _cols;
    final all = _visible();
    final pages = all.isEmpty ? 1 : (all.length / _pageSize).ceil();
    final page = _page.clamp(0, pages - 1);
    final shown = all.skip(page * _pageSize).take(_pageSize).toList();
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final cs = Theme.of(context).colorScheme;

    Widget body;
    if (_loading) {
      body = const Center(child: CircularProgressIndicator());
    } else if (shown.isEmpty) {
      body = Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.inbox_outlined, size: 56, color: cs.outline),
          const SizedBox(height: 8),
          Text(context.tr('no_data'), style: TextStyle(color: cs.outline)),
        ]),
      );
    } else {
      body = LayoutBuilder(
        builder: (ctx, cons) => Scrollbar(
          controller: _vc,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _vc,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: cons.maxWidth),
                child: DataTable(
                  sortColumnIndex: _sortCol,
                  sortAscending: _asc,
                  headingRowColor: WidgetStatePropertyAll(cs.surfaceContainerHighest),
                  dataRowMinHeight: 48,
                  dataRowMaxHeight: 56,
                  columns: [
                    for (var i = 0; i < cols.length; i++)
                      DataColumn(
                        label: Text(context.tr(cols[i].label),
                            style: const TextStyle(fontWeight: FontWeight.w700)),
                        numeric: false,
                        onSort: (idx, asc) => setState(() {
                          _sortCol = idx;
                          _asc = asc;
                          _page = 0;
                        }),
                      ),
                    if (showActions) DataColumn(label: Text(context.tr('actions'))),
                  ],
                  rows: [
                    for (final r in shown)
                      DataRow(cells: [
                        for (final f in cols) DataCell(_cell(f, r)),
                        if (showActions)
                          DataCell(Row(children: [
                            for (final a in e.rowActions)
                              IconButton(
                                tooltip: context.tr(a.tooltipKey),
                                visualDensity: VisualDensity.compact,
                                icon: Icon(a.icon, color: cs.primary),
                                onPressed: () async {
                                  await a.run(context, Rec.from(r));
                                  if (mounted) _load();
                                },
                              ),
                            if (canWrite && !(e.readOnlyWhen?.call(r) ?? false))
                              IconButton(
                                tooltip: context.tr('edit'),
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(Icons.edit_outlined),
                                onPressed: () => _edit(Rec.from(r)),
                              ),
                            if (canWrite && e.allowDelete)
                              IconButton(
                                tooltip: context.tr('delete'),
                                visualDensity: VisualDensity.compact,
                                icon: Icon(Icons.delete_outline, color: cs.error),
                                onPressed: () => _delete(Rec.from(r)),
                              ),
                          ])),
                      ]),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
      child: Column(
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: cs.primaryContainer,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text('${all.length} ${context.tr('rows')}',
                      style: TextStyle(
                          color: cs.onPrimaryContainer, fontWeight: FontWeight.w600)),
                ),
                SizedBox(
                  width: 280,
                  child: TextField(
                    onChanged: (v) => setState(() {
                      _query = v;
                      _page = 0;
                    }),
                    decoration: InputDecoration(
                      prefixIcon: const Icon(Icons.search),
                      hintText: context.tr('search'),
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(24)),
                    ),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: all.isEmpty ? null : _export,
                  icon: const Icon(Icons.file_download_outlined),
                  label: Text(context.tr('export_csv')),
                ),
                if (canWrite)
                  FilledButton.icon(
                    onPressed: () => _edit(null),
                    icon: const Icon(Icons.add),
                    label: Text(context.tr('add')),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              margin: EdgeInsets.zero,
              child: SizedBox.expand(child: body),
            ),
          ),
          if (pages > 1)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    onPressed: page > 0 ? () => setState(() => _page = page - 1) : null,
                    icon: Icon(rtl ? Icons.chevron_right : Icons.chevron_left),
                  ),
                  Text('${context.tr('page')} ${page + 1} / $pages'),
                  IconButton(
                    onPressed: page < pages - 1 ? () => setState(() => _page = page + 1) : null,
                    icon: Icon(rtl ? Icons.chevron_left : Icons.chevron_right),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
