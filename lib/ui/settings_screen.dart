import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../db/db.dart';
import '../l10n/strings.dart';
import '../state/app_state.dart';
import '../util/support_bundle.dart';
import '../util/version.dart';
import '../util/catalog_import.dart';
import '../util/patient_import.dart';
import 'dialogs.dart';

/// Appearance, security, facility info (used on PDFs) and backup / restore. Admin only.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _name = TextEditingController();
  final _addr = TextEditingController();
  final _phone = TextEditingController();
  final _path = TextEditingController();
  final _idle = TextEditingController();
  final _csv = TextEditingController();
  final _csvExam = TextEditingController();
  final _csvMed = TextEditingController();
  final _extra = TextEditingController();
  final _nif = TextEditingController();
  final _nis = TextEditingController();
  final _rc = TextEditingController();
  final _ai = TextEditingController();
  List<File> _backups = [];
  String _dir = '';
  String _extraStatus = '';
  String _lastOk = '';
  double _scale = 1.0;

  @override
  void initState() {
    super.initState();
    final app = context.read<AppState>();
    _scale = app.fontScale;
    _idle.text = '${app.autoLogoutMin}';
    _load();
  }

  @override
  void dispose() {
    _name.dispose();
    _addr.dispose();
    _phone.dispose();
    _path.dispose();
    _idle.dispose();
    _csv.dispose();
    _csvExam.dispose();
    _csvMed.dispose();
    _extra.dispose();
    _nif.dispose();
    _nis.dispose();
    _rc.dispose();
    _ai.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final name = await Db.getSetting('hosp_name');
    final addr = await Db.getSetting('hosp_address');
    final phone = await Db.getSetting('hosp_phone');
    final nif = await Db.getSetting('hosp_nif');
    final nis = await Db.getSetting('hosp_nis');
    final rc = await Db.getSetting('hosp_rc');
    final ai = await Db.getSetting('hosp_ai');
    final extra = await Db.getSetting('backup_extra_dir');
    final extraStatus = await Db.getSetting('backup_extra_status');
    final lastOk = await Db.getSetting('backup_last_ok');
    final dir = await Db.backupDir();
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.db'))
        .toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    if (!mounted) return;
    setState(() {
      _name.text = name;
      _addr.text = addr;
      _phone.text = phone;
      _nif.text = nif;
      _nis.text = nis;
      _rc.text = rc;
      _ai.text = ai;
      _extra.text = extra;
      _extraStatus = extraStatus;
      _lastOk = lastOk;
      _dir = dir.path;
      _backups = files;
    });
  }

  void _snack(String key) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.tr(key))));
  }

  Future<void> _saveInfo() async {
    await Db.setSetting('hosp_name', _name.text.trim());
    await Db.setSetting('hosp_address', _addr.text.trim());
    await Db.setSetting('hosp_phone', _phone.text.trim());
    await Db.setSetting('hosp_nif', _nif.text.trim());
    await Db.setSetting('hosp_nis', _nis.text.trim());
    await Db.setSetting('hosp_rc', _rc.text.trim());
    await Db.setSetting('hosp_ai', _ai.text.trim());
    _snack('done');
  }

  Future<void> _saveIdle() async {
    await context.read<AppState>().setAutoLogout(int.tryParse(_idle.text.trim()) ?? 0);
    _snack('done');
  }

  Future<void> _backupNow() async {
    try {
      await Db.backup();
      await _load();
      _snack('backup_done');
    } catch (_) {
      _snack('db_error');
    }
  }

  Future<void> _restore(String path) async {
    final app = context.read<AppState>();
    final messenger = ScaffoldMessenger.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(context.tr('restore_confirm')),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false), child: Text(context.tr('cancel'))),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true), child: Text(context.tr('restore'))),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await Db.restore(path);
      await app.afterRestore(); // signs out: this screen is closed from here on
      messenger.showSnackBar(SnackBar(content: Text(trLang('restore_done', app.lang))));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(trLang('restore_failed', app.lang))));
    }
  }

  Future<void> _makeTemplate() async {
    try {
      final path = await PatientImport.writeTemplate();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('${context.tr('exported')} $path')));
    } catch (_) {
      _snack('db_error');
    }
  }

  Future<void> _importCsv() async {
    final username = '${context.read<AppState>().user?['username'] ?? ''}';
    try {
      final r = await PatientImport.run(_csv.text, username);
      if (!mounted) return;
      if (r.missingColumns) {
        _snack('import_missing');
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ctx.tr('import_done')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${ctx.tr('imported')} : ${r.imported}'),
            Text('${ctx.tr('skipped')} : ${r.skipped}'),
            Text('${ctx.tr('import_errors')} : ${r.errors}'),
          ]),
          actions: [
            FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('close'))),
          ],
        ),
      );
    } on StateError catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('db_error');
    }
  }

  Future<void> _saveExtra() async {
    await Db.setSetting('backup_extra_dir', _extra.text.trim());
    _snack('done');
  }

  Future<void> _verifyAudit() async {
    final bad = await Db.verifyAuditChain();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(bad == null ? Icons.verified_outlined : Icons.report_problem_outlined,
            color: bad == null ? Colors.green : Colors.red, size: 36),
        content: Text(bad == null
            ? ctx.tr('audit_intact')
            : '${ctx.tr('audit_broken')} $bad'),
        actions: [FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('close')))],
      ),
    );
  }

  Future<void> _support() async {
    try {
      final path = await SupportBundle.export();
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('${context.tr('exported')} $path')));
    } catch (_) {
      _snack('db_error');
    }
  }

  Future<void> _resultDialog(ImportResult r) => showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(ctx.tr('import_done')),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${ctx.tr('imported')} : ${r.imported}'),
            if (r.updated > 0) Text('${ctx.tr('updated')} : ${r.updated}'),
            Text('${ctx.tr('import_errors')} : ${r.errors}'),
          ]),
          actions: [
            FilledButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('close'))),
          ],
        ),
      );

  Future<void> _runCatalog(bool exams) async {
    final user = '${context.read<AppState>().user?['username'] ?? ''}';
    try {
      final r = exams
          ? await CatalogImport.importExams(_csvExam.text, user)
          : await CatalogImport.importMedicines(_csvMed.text, user);
      if (!mounted) return;
      if (r.missingColumns) {
        _snack('import_missing');
        return;
      }
      await _resultDialog(r);
    } on StateError catch (e) {
      _snack(e.message);
    } catch (_) {
      _snack('db_error');
    }
  }

  Future<void> _catalogTemplate(bool exams) async {
    try {
      final path = await CatalogImport.writeTemplate(exams: exams);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('${context.tr('exported')} $path')));
    } catch (_) {
      _snack('db_error');
    }
  }

  InputDecoration _deco(String key) =>
      InputDecoration(labelText: context.tr(key), border: const OutlineInputBorder());

  Widget _card(String titleKey, IconData icon, List<Widget> children) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, color: cs.primary),
            const SizedBox(width: 10),
            Text(context.tr(titleKey),
                style: Theme.of(context)
                    .textTheme
                    .titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600)),
          ]),
          const SizedBox(height: 14),
          ...children,
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final df = DateFormat('yyyy-MM-dd HH:mm');
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
      children: [
        _card('appearance', Icons.palette_outlined, [
          Text(context.tr('theme_mode')),
          const SizedBox(height: 8),
          SegmentedButton<ThemeMode>(
            showSelectedIcon: false,
            segments: [
              ButtonSegment(
                  value: ThemeMode.system,
                  icon: const Icon(Icons.brightness_auto),
                  label: Text(context.tr('theme_system'))),
              ButtonSegment(
                  value: ThemeMode.light,
                  icon: const Icon(Icons.light_mode),
                  label: Text(context.tr('theme_light'))),
              ButtonSegment(
                  value: ThemeMode.dark,
                  icon: const Icon(Icons.dark_mode),
                  label: Text(context.tr('theme_dark'))),
            ],
            selected: {app.themeMode},
            onSelectionChanged: (s) => app.setThemeMode(s.first),
          ),
          const SizedBox(height: 18),
          Text(context.tr('accent_color')),
          const SizedBox(height: 10),
          Wrap(spacing: 12, runSpacing: 12, children: [
            for (var i = 0; i < accentColors.length; i++)
              InkWell(
                customBorder: const CircleBorder(),
                onTap: () => app.setAccent(i),
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: accentColors[i],
                  child: app.accent == i
                      ? const Icon(Icons.check, color: Colors.white, size: 20)
                      : null,
                ),
              ),
          ]),
          const SizedBox(height: 18),
          Text('${context.tr('font_size')} : ${(_scale * 100).round()} %'),
          Slider(
            value: _scale,
            min: 0.85,
            max: 1.3,
            divisions: 9,
            label: '${(_scale * 100).round()} %',
            onChanged: (v) => setState(() => _scale = v),
            onChangeEnd: (v) => app.setFontScale(double.parse(v.toStringAsFixed(2))),
          ),
        ]),
        _card('security', Icons.shield_outlined, [
          Text(context.tr('auto_logout')),
          const SizedBox(height: 8),
          Row(children: [
            SizedBox(
              width: 140,
              child: TextField(
                controller: _idle,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(onPressed: _saveIdle, child: Text(context.tr('save'))),
          ]),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: () => showChangePassword(context),
            icon: const Icon(Icons.lock_reset),
            label: Text(context.tr('change_password')),
          ),
        ]),
        _card('hospital_info', Icons.local_hospital_outlined, [
          TextField(controller: _name, decoration: _deco('hospital_name')),
          const SizedBox(height: 12),
          TextField(controller: _addr, decoration: _deco('address')),
          const SizedBox(height: 12),
          TextField(controller: _phone, decoration: _deco('phone')),
          const SizedBox(height: 12),
          Text(context.tr('legal_ids')),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 12, children: [
            SizedBox(width: 200, child: TextField(controller: _nif, decoration: _deco('nif'))),
            SizedBox(width: 200, child: TextField(controller: _nis, decoration: _deco('nis'))),
            SizedBox(width: 200, child: TextField(controller: _rc, decoration: _deco('rc'))),
            SizedBox(width: 200, child: TextField(controller: _ai, decoration: _deco('ai'))),
          ]),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton(onPressed: _saveInfo, child: Text(context.tr('save'))),
          ),
        ]),
        _card('import_patients', Icons.upload_file_outlined, [
          Text(context.tr('import_hint')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _csv, decoration: _deco('file_path'))),
            const SizedBox(width: 12),
            FilledButton(onPressed: _importCsv, child: Text(context.tr('import_run'))),
          ]),
          const SizedBox(height: 10),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: _makeTemplate,
              icon: const Icon(Icons.description_outlined),
              label: Text(context.tr('import_template')),
            ),
          ),
        ]),
        _card('import_catalogs', Icons.library_add_outlined, [
          Text(context.tr('import_catalog_hint')),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _csvExam, decoration: _deco('file_path'))),
            const SizedBox(width: 8),
            FilledButton(
                onPressed: () => _runCatalog(true), child: Text(context.tr('import_exams'))),
            IconButton(
              tooltip: context.tr('import_template'),
              onPressed: () => _catalogTemplate(true),
              icon: const Icon(Icons.description_outlined),
            ),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _csvMed, decoration: _deco('file_path'))),
            const SizedBox(width: 8),
            FilledButton(
                onPressed: () => _runCatalog(false), child: Text(context.tr('import_meds'))),
            IconButton(
              tooltip: context.tr('import_template'),
              onPressed: () => _catalogTemplate(false),
              icon: const Icon(Icons.description_outlined),
            ),
          ]),
        ]),
        _card('about', Icons.info_outline, [
          SelectableText('${context.tr('db_file')} : ${Db.path}'),
          const SizedBox(height: 6),
          Text('${context.tr('db_size')} : ${(File(Db.path).lengthSync() / 1024).round()} KB'),
          Text('${context.tr('schema_version')} : ${Db.schemaVersion}'),
          Text('${context.tr('app_version')} : $appVersion ($appBuild)'),
          Text('${context.tr('audit_failures')} : ${Db.auditFailures}'),
          const SizedBox(height: 10),
          Wrap(spacing: 10, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: _verifyAudit,
              icon: const Icon(Icons.verified_outlined),
              label: Text(context.tr('audit_verify')),
            ),
            OutlinedButton.icon(
              onPressed: _support,
              icon: const Icon(Icons.support_agent),
              label: Text(context.tr('support_bundle')),
            ),
          ]),
        ]),
        _card('backup_section', Icons.backup_outlined, [
          SelectableText('${context.tr('backup_folder')} : $_dir'),
          if (_lastOk.isNotEmpty) Text('${context.tr('backup_last_ok')} : $_lastOk'),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: TextField(controller: _extra, decoration: _deco('backup_extra_dir'))),
            const SizedBox(width: 8),
            FilledButton(onPressed: _saveExtra, child: Text(context.tr('save'))),
          ]),
          if (_extraStatus.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('${context.tr('backup_extra_status')} : $_extraStatus'),
            ),
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              onPressed: _backupNow,
              icon: const Icon(Icons.save_alt),
              label: Text(context.tr('backup_now')),
            ),
          ),
          const Divider(height: 28),
          if (_backups.isEmpty)
            Text(context.tr('no_backups'))
          else
            for (final f in _backups)
              ListTile(
                dense: true,
                leading: const Icon(Icons.storage),
                title: Text(p.basename(f.path)),
                subtitle: Text(
                    '${df.format(f.lastModifiedSync())} · ${(f.lengthSync() / 1024).round()} KB'),
                trailing: TextButton.icon(
                  onPressed: () => _restore(f.path),
                  icon: const Icon(Icons.restore),
                  label: Text(context.tr('restore')),
                ),
              ),
          const Divider(height: 28),
          Text(context.tr('restore_from_path')),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: TextField(controller: _path, decoration: _deco('file_path'))),
            const SizedBox(width: 12),
            OutlinedButton(
              onPressed: () => _restore(_path.text),
              child: Text(context.tr('restore')),
            ),
          ]),
        ]),
      ],
    );
  }
}

