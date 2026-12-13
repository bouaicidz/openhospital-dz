import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/strings.dart';
import '../models/entity.dart';

class EntityForm extends StatefulWidget {
  final Entity entity;
  final Rec? initial;
  final Map<String, Map<int, String>> fk;

  /// Values pre-filled when adding a new record (e.g. the date picked in the calendar).
  final Rec? presets;
  const EntityForm(
      {super.key, required this.entity, this.initial, required this.fk, this.presets});

  @override
  State<EntityForm> createState() => _EntityFormState();
}

class _EntityFormState extends State<EntityForm> {
  final _formKey = GlobalKey<FormState>();
  final Map<String, Object?> _v = {};
  final Map<String, TextEditingController> _c = {};

  Entity get e => widget.entity;
  bool get _isNew => widget.initial == null;
  List<Field> get _fields => e.fields.where((f) => f.inForm).toList();

  static String _today() => DateFormat('yyyy-MM-dd').format(DateTime.now());

  @override
  void initState() {
    super.initState();
    for (final f in _fields) {
      Object? init = widget.initial?[f.key];
      if (_isNew) {
        init = f.defaultToday ? _today() : f.defaultValue;
        final pr = widget.presets;
        if (pr != null && pr.containsKey(f.key)) init = pr[f.key];
      }
      _v[f.key] = init;
      if (f.type == FType.number) {
        final t = init == null
            ? ''
            : (init is num && init == init.roundToDouble() ? '${init.toInt()}' : '$init');
        _c[f.key] = TextEditingController(text: t);
      } else if (f.type == FType.text ||
          f.type == FType.multiline ||
          f.type == FType.password ||
          f.type == FType.date ||
          f.type == FType.time) {
        _c[f.key] = TextEditingController(text: init == null ? '' : '$init');
      }
    }
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  String? _req(Field f, bool empty) {
    final mustFill = f.required || (f.requiredOnNew && _isNew);
    return (mustFill && empty) ? context.tr('required') : null;
  }

  Future<void> _pickDate(Field f) async {
    final d = await showDatePicker(
      context: context,
      initialDate: DateTime.tryParse('${_v[f.key] ?? ''}') ?? DateTime.now(),
      firstDate: DateTime(1900),
      lastDate: DateTime(2100),
    );
    if (d != null) {
      final s = DateFormat('yyyy-MM-dd').format(d);
      setState(() {
        _v[f.key] = s;
        _c[f.key]!.text = s;
      });
    }
  }

  Future<void> _pickTime(Field f) async {
    var tod = TimeOfDay.now();
    final cur = _v[f.key] as String?;
    if (cur != null && cur.contains(':')) {
      final parts = cur.split(':');
      tod = TimeOfDay(
          hour: int.tryParse(parts[0]) ?? 9, minute: int.tryParse(parts[1]) ?? 0);
    }
    final t = await showTimePicker(context: context, initialTime: tod);
    if (t != null) {
      final s =
          '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      setState(() {
        _v[f.key] = s;
        _c[f.key]!.text = s;
      });
    }
  }

  Widget _field(Field f) {
    final label = context.tr(f.label) + (f.required ? ' *' : '');
    final deco = InputDecoration(labelText: label, border: const OutlineInputBorder());
    switch (f.type) {
      case FType.text:
      case FType.multiline:
      case FType.password:
        return TextFormField(
          controller: _c[f.key],
          obscureText: f.type == FType.password,
          maxLines: f.type == FType.multiline ? 3 : 1,
          decoration: deco,
          validator: (s) => _req(f, s == null || s.trim().isEmpty),
        );
      case FType.number:
        return TextFormField(
          controller: _c[f.key],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: deco,
          validator: (s) {
            final t = (s ?? '').trim();
            if (t.isEmpty) return _req(f, true);
            return double.tryParse(t.replaceAll(',', '.')) == null
                ? context.tr('invalid_number')
                : null;
          },
        );
      case FType.date:
        return TextFormField(
          controller: _c[f.key],
          readOnly: true,
          onTap: () => _pickDate(f),
          decoration: deco.copyWith(suffixIcon: const Icon(Icons.calendar_today)),
          validator: (s) => _req(f, s == null || s.isEmpty),
        );
      case FType.time:
        return TextFormField(
          controller: _c[f.key],
          readOnly: true,
          onTap: () => _pickTime(f),
          decoration: deco.copyWith(suffixIcon: const Icon(Icons.access_time)),
          validator: (s) => _req(f, s == null || s.isEmpty),
        );
      case FType.select:
        return DropdownButtonFormField<String>(
          value: _v[f.key] as String?,
          isExpanded: true,
          decoration: deco,
          items: [
            for (final o in f.options)
              DropdownMenuItem(value: o, child: Text(context.opt(o))),
          ],
          onChanged: (x) => setState(() => _v[f.key] = x),
          validator: (x) => _req(f, x == null),
        );
      case FType.fk:
        final opts = widget.fk[f.key] ?? const <int, String>{};
        final cur = _v[f.key];
        return DropdownButtonFormField<int>(
          value: cur == null ? null : (cur as num).toInt(),
          isExpanded: true,
          decoration: deco,
          items: [
            for (final o in opts.entries)
              DropdownMenuItem(value: o.key, child: Text(o.value)),
          ],
          onChanged: (x) => setState(() => _v[f.key] = x),
          validator: (x) => _req(f, x == null),
        );
      case FType.bool:
        return SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(label),
          value: _v[f.key] == 1,
          onChanged: (x) => setState(() => _v[f.key] = x ? 1 : 0),
        );
    }
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    final out = <String, Object?>{};
    for (final f in _fields) {
      switch (f.type) {
        case FType.text:
        case FType.multiline:
          final t = _c[f.key]!.text.trim();
          out[f.key] = t.isEmpty ? null : t;
        case FType.password:
          out[f.key] = _c[f.key]!.text;
        case FType.number:
          final t = _c[f.key]!.text.trim().replaceAll(',', '.');
          out[f.key] = t.isEmpty ? null : double.parse(t);
        case FType.date:
        case FType.time:
        case FType.select:
        case FType.fk:
          out[f.key] = _v[f.key];
        case FType.bool:
          out[f.key] = _v[f.key] == 1 ? 1 : 0;
      }
    }
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(context.tr(_isNew ? 'add' : 'edit')),
      content: SizedBox(
        width: 480,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final f in _fields)
                  Padding(padding: const EdgeInsets.only(top: 12), child: _field(f)),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context), child: Text(context.tr('cancel'))),
        FilledButton(onPressed: _save, child: Text(context.tr('save'))),
      ],
    );
  }
}
