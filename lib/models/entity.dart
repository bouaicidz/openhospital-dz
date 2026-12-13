import 'package:flutter/material.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../db/db.dart';
import '../pdf/pdf_service.dart';
import '../ui/dialogs.dart';
import '../ui/patient_file_screen.dart';
import '../ui/cancel_invoice.dart';
import '../ui/invoice_editor.dart';
import '../ui/payment_dialog.dart';
import '../ui/rx_editor.dart';
import '../util/name_norm.dart';
import 'rec.dart';
import 'stock.dart';

export 'rec.dart';

enum FType { text, multiline, number, date, time, select, fk, bool, password }

class Field {
  final String key;
  final String label;
  final FType type;
  final bool required;
  final bool inList;
  final bool inForm;
  final bool requiredOnNew;
  final bool defaultToday;
  final List<String> options;
  final String? fkSql; // must return columns: id, label
  final Object? defaultValue;

  const Field(
    this.key,
    this.label,
    this.type, {
    this.required = false,
    this.inList = true,
    this.inForm = true,
    this.requiredOnNew = false,
    this.defaultToday = false,
    this.options = const [],
    this.fkSql,
    this.defaultValue,
  });
}

/// Extra button shown on every row (e.g. "export PDF").
class RowAction {
  final IconData icon;
  final String tooltipKey;
  final Future<void> Function(BuildContext context, Rec row) run;
  const RowAction(this.icon, this.tooltipKey, this.run);
}

class Entity {
  final String table;
  final String titleKey;
  final String orderBy;
  final List<Field> fields;
  final List<String> roles; // who can open the screen (admin always can)
  final List<String> writeRoles; // who can add/edit/delete
  final Rec Function(Rec values)? beforeSave;

  /// Called inside the transaction. old == null on insert, neu == null on delete.
  /// Throw StateError('<string key>') to abort and show a translated message.
  final Future<void> Function(DatabaseExecutor tx, Rec? old, Rec? neu)? onChange;

  /// Called inside the transaction after the row was inserted/updated (id = its row id).
  final Future<void> Function(DatabaseExecutor tx, Rec saved, int id)? onSaved;

  /// Optional SQL filter for the list (e.g. "qty > 0").
  final String? where;

  /// Replaces the generic add/edit dialog. Returns true when something was saved.
  final Future<bool?> Function(BuildContext context, Rec? row)? customEditor;
  /// False for medical and financial records that must never disappear.
  final bool allowDelete;

  /// Rows that can no longer be edited (e.g. cancelled invoices).
  final bool Function(Rec row)? readOnlyWhen;
  final List<RowAction> rowActions;

  Entity({
    required this.table,
    required this.titleKey,
    required this.orderBy,
    required this.fields,
    required this.roles,
    required this.writeRoles,
    this.beforeSave,
    this.onChange,
    this.onSaved,
    this.where,
    this.customEditor,
    this.allowDelete = true,
    this.readOnlyWhen,
    this.rowActions = const [],
  });
}

const _patientFk =
    "SELECT id, last_name || ' ' || first_name AS label FROM patient ORDER BY last_name";

String _todayIso() {
  final n = DateTime.now();
  return '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

Rec _admissionBefore(Rec v) {
  final out = Rec.from(v);
  if (out['status'] == 'discharged' && out['discharge_date'] == null) {
    out['discharge_date'] = _todayIso();
  }
  return out;
}

Future<void> _admissionChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu == null || neu['status'] != 'admitted') return;
  final ward = await tx.query('ward',
      columns: ['beds'], where: 'id = ?', whereArgs: [neu['ward_id']]);
  final beds = (ward.first['beds'] as num).toInt();
  final r = await tx.rawQuery(
      "SELECT COUNT(*) AS c FROM admission WHERE ward_id = ? AND status = 'admitted' AND id <> ?",
      [neu['ward_id'], neu['id'] ?? -1]);
  if ((r.first['c'] as num).toInt() >= beds) throw StateError('ward_full');
}

Rec _movementBefore(Rec v) {
  final out = Rec.from(v);
  if (out['type'] == 'out') {
    out['lot_no'] = null; // filled with the consumed lots after saving
    out['expiry'] = null;
  }
  return out;
}

Future<void> _movementChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu != null) {
    if (((neu['quantity'] as num?) ?? 0) <= 0) throw StateError('invalid_number');
    final exp = neu['expiry'] as String?;
    if (neu['type'] == 'in' && exp != null && exp.compareTo('${neu['date']}') < 0) {
      throw StateError('expired_on_entry');
    }
  }
  if (old != null) {
    await StockOps.revert(tx, old);
    if (neu == null) {
      // A deleted movement un-dispenses the prescription line that created it.
      await tx.rawUpdate(
          'UPDATE rx_item SET dispensed = 0, movement_id = NULL WHERE movement_id = ?',
          [old['id']]);
    }
  }
}

Rec _userBefore(Rec v) {
  final out = Rec.from(v);
  final pw = (out.remove('password') as String?) ?? '';
  if (pw.isNotEmpty) {
    if (passwordProblem(pw, username: '${out['username'] ?? ''}') != null) {
      throw StateError('password_weak');
    }
    out['password_hash'] = hashPassword(pw);
    out['must_change'] = 1; // a password chosen by an administrator is temporary
  }
  out['failed_attempts'] = 0; // saving a user also unlocks the account
  out['locked_until'] = null;
  return out;
}

Future<void> _userChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (old == null || old['role'] != 'admin' || old['active'] != 1) return;
  final stillAdmin = neu != null && neu['role'] == 'admin' && neu['active'] == 1;
  if (stillAdmin) return;
  final r = await tx.rawQuery(
      "SELECT COUNT(*) AS c FROM user WHERE role = 'admin' AND active = 1 AND id <> ?",
      [old['id']]);
  if ((r.first['c'] as num).toInt() == 0) throw StateError('last_admin');
}

/// BMI is computed from weight (kg) and height (cm).
Rec _vitalBefore(Rec v) {
  final out = Rec.from(v);
  final w = (out['weight'] as num?)?.toDouble();
  final h = (out['height'] as num?)?.toDouble();
  if (w != null && h != null && h > 0) {
    final m = h / 100;
    out['bmi'] = double.parse((w / (m * m)).toStringAsFixed(1));
  } else {
    out['bmi'] = null;
  }
  return out;
}

Future<void> _vitalChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu == null) return;
  bool bad(String k, double lo, double hi) {
    final v = (neu[k] as num?)?.toDouble();
    return v != null && (v < lo || v > hi);
  }

  final s = (neu['systolic'] as num?)?.toDouble();
  final d = (neu['diastolic'] as num?)?.toDouble();
  if (bad('temperature', 25, 45) ||
      bad('systolic', 40, 300) ||
      bad('diastolic', 20, 200) ||
      bad('pulse', 20, 250) ||
      bad('spo2', 0, 100) ||
      bad('weight', 0.3, 500) ||
      bad('height', 20, 260) ||
      (s != null && d != null && d >= s)) {
    throw StateError('invalid_number');
  }
}

/// Paid amount drives the "paid" flag: fully paid when paid_amount >= amount.
Rec _billBefore(Rec v) {
  final out = Rec.from(v);
  final amount = (out['amount'] as num?)?.toDouble() ?? 0;
  final paidAmt = (out['paid_amount'] as num?)?.toDouble() ?? 0;
  out['paid_amount'] = paidAmt;
  out['paid'] = (amount > 0 && paidAmt >= amount) ? 1 : 0;
  return out;
}

Future<void> _billChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu == null) {
    if (old != null) {
      await tx.delete('bill_item', where: 'bill_id = ?', whereArgs: [old['id']]);
      await tx.delete('payment', where: 'bill_id = ?', whereArgs: [old['id']]);
    }
    return;
  }
  final amount = (neu['amount'] as num?)?.toDouble() ?? 0;
  final paidAmt = (neu['paid_amount'] as num?)?.toDouble() ?? 0;
  if (amount <= 0 || paidAmt < 0) throw StateError('invalid_number');
  if (paidAmt > amount) throw StateError('overpaid');
}

Rec _patientBefore(Rec v) {
  final out = Rec.from(v);
  out['last_name_norm'] = normName('${out['last_name'] ?? ''}');
  out['first_name_norm'] = normName('${out['first_name'] ?? ''}');
  return out;
}

/// Same normalised last name + first name + birth date = same person
/// (the unique index in the database is the last line of defence).
Future<void> _patientChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu == null || neu['birth_date'] == null) return;
  final r = await tx.rawQuery(
      'SELECT COUNT(*) AS c FROM patient WHERE last_name_norm = ? '
      'AND first_name_norm = ? AND birth_date = ? AND id <> ?',
      [neu['last_name_norm'], neu['first_name_norm'], neu['birth_date'], neu['id'] ?? -1]);
  if ((r.first['c'] as num).toInt() > 0) throw StateError('duplicate_patient');
}

/// Deleting a visit removes its undispensed prescription lines; dispensed ones block it.
Future<void> _opdChange(DatabaseExecutor tx, Rec? old, Rec? neu) async {
  if (neu != null || old == null) return;
  final done = await tx.rawQuery(
      'SELECT COUNT(*) AS c FROM rx_item WHERE opd_id = ? AND dispensed = 1', [old['id']]);
  if ((done.first['c'] as num).toInt() > 0) throw StateError('in_use');
  await tx.delete('rx_item', where: 'opd_id = ?', whereArgs: [old['id']]);
}

class Entities {
  static const _clinical = ['doctor', 'nurse'];

  static final patient = Entity(
    table: 'patient',
    titleKey: 'patients',
    orderBy: 'last_name COLLATE NOCASE, first_name COLLATE NOCASE',
    roles: ['doctor', 'nurse', 'receptionist'],
    writeRoles: ['doctor', 'nurse', 'receptionist'],
    beforeSave: _patientBefore,
    onChange: _patientChange,
    fields: const [
      Field('last_name', 'last_name', FType.text, required: true),
      Field('first_name', 'first_name', FType.text, required: true),
      Field('birth_date', 'birth_date', FType.date, required: true),
      Field('sex', 'sex', FType.select, required: true, options: ['M', 'F']),
      Field('phone', 'phone', FType.text),
      Field('wilaya', 'wilaya', FType.select, options: wilayas),
      Field('blood_group', 'blood_group', FType.select, inList: false,
          options: ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-']),
      Field('allergies', 'allergies', FType.text, inList: false),
      Field('chronic', 'chronic', FType.text, inList: false),
      Field('address', 'address', FType.text, inList: false),
      Field('insurance_no', 'insurance_no', FType.text, inList: false),
      Field('notes', 'notes', FType.multiline, inList: false),
    ],
    rowActions: [
      RowAction(Icons.folder_shared, 'patient_file', (ctx, r) async {
        await Navigator.of(ctx).push(MaterialPageRoute<void>(
          builder: (_) => PatientFileScreen(patientId: (r['id'] as num).toInt()),
        ));
      }),
      RowAction(Icons.badge_outlined, 'pdf_card',
          (ctx, r) => PdfService.patientCard(ctx, (r['id'] as num).toInt())),
    ],
  );

  static final appointment = Entity(
    table: 'appointment',
    titleKey: 'appointments',
    orderBy: 'date DESC, time DESC, id DESC',
    roles: ['doctor', 'nurse', 'receptionist'],
    writeRoles: ['doctor', 'nurse', 'receptionist'],
    fields: const [
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('time', 'time', FType.time, required: true),
      Field('doctor', 'doctor', FType.text),
      Field('reason', 'reason', FType.text),
      Field('status', 'status', FType.select,
          required: true,
          options: ['scheduled', 'done', 'cancelled', 'noshow'],
          defaultValue: 'scheduled'),
    ],
  );

  static final opd = Entity(
    table: 'opd',
    titleKey: 'opd',
    allowDelete: false,
    orderBy: 'date DESC, id DESC',
    roles: ['doctor', 'nurse'], // reception does not read or edit diagnoses
    writeRoles: ['doctor'],
    onChange: _opdChange,
    fields: const [
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('complaint', 'complaint', FType.text),
      Field('diagnosis', 'diagnosis', FType.text),
      Field('treatment', 'treatment', FType.multiline),
      Field('doctor', 'doctor', FType.text),
    ],
    rowActions: [
      RowAction(Icons.medication_outlined, 'rx_lines', (ctx, r) => showRxEditor(ctx, r)),
      RowAction(Icons.description, 'pdf_prescription',
          (ctx, r) => PdfService.prescription(ctx, r)),
      RowAction(Icons.workspace_premium, 'pdf_certificate', (ctx, r) async {
        final days = await askNumber(ctx, 'rest_days');
        if (days == null || !ctx.mounted) return;
        await PdfService.certificate(ctx, r, days);
      }),
    ],
  );

  static final admission = Entity(
    table: 'admission',
    titleKey: 'admissions',
    allowDelete: false,
    orderBy: 'admit_date DESC, id DESC',
    roles: ['doctor', 'nurse', 'receptionist'],
    writeRoles: ['doctor', 'nurse', 'receptionist'],
    beforeSave: _admissionBefore,
    onChange: _admissionChange,
    fields: const [
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('ward_id', 'ward', FType.fk, required: true,
          fkSql: 'SELECT id, name AS label FROM ward ORDER BY name'),
      Field('admit_date', 'admit_date', FType.date, required: true, defaultToday: true),
      Field('discharge_date', 'discharge_date', FType.date),
      Field('diagnosis', 'diagnosis', FType.text),
      Field('status', 'status', FType.select,
          required: true, options: ['admitted', 'discharged'], defaultValue: 'admitted'),
      Field('notes', 'notes', FType.multiline, inList: false),
    ],
  );

  static final vital = Entity(
    table: 'vital',
    titleKey: 'vitals',
    allowDelete: false,
    orderBy: 'date DESC, id DESC',
    roles: _clinical,
    writeRoles: _clinical,
    beforeSave: _vitalBefore,
    onChange: _vitalChange,
    fields: const [
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('temperature', 'temperature', FType.number),
      Field('systolic', 'systolic', FType.number),
      Field('diastolic', 'diastolic', FType.number),
      Field('pulse', 'pulse', FType.number),
      Field('spo2', 'spo2', FType.number),
      Field('weight', 'weight', FType.number),
      Field('height', 'height', FType.number),
      Field('bmi', 'bmi', FType.number, inForm: false),
    ],
  );

  static final ward = Entity(
    table: 'ward',
    titleKey: 'wards',
    orderBy: 'name COLLATE NOCASE',
    roles: _clinical,
    writeRoles: [],
    fields: const [
      Field('name', 'name', FType.text, required: true),
      Field('beds', 'beds', FType.number, required: true),
      Field('ward_type', 'ward_type', FType.select,
          options: ['medicine', 'surgery', 'pediatrics', 'maternity', 'emergency', 'icu']),
    ],
  );

  static final exam = Entity(
    table: 'exam',
    titleKey: 'lab_exams',
    orderBy: 'name COLLATE NOCASE',
    roles: _clinical,
    writeRoles: [],
    fields: const [
      Field('name', 'name', FType.text, required: true),
      Field('price', 'price', FType.number, required: true),
      Field('reference_range', 'reference_range', FType.text),
    ],
  );

  static final lab = Entity(
    table: 'lab',
    titleKey: 'lab_requests',
    allowDelete: false,
    orderBy: 'date DESC, id DESC',
    roles: _clinical,
    writeRoles: _clinical,
    fields: const [
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('exam_id', 'exam', FType.fk, required: true,
          fkSql: 'SELECT id, name AS label FROM exam ORDER BY name'),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('result', 'result', FType.multiline),
      Field('status', 'status', FType.select,
          required: true, options: ['pending', 'done'], defaultValue: 'pending'),
    ],
    rowActions: [
      RowAction(Icons.picture_as_pdf, 'pdf_lab', (ctx, r) => PdfService.labReport(ctx, r)),
    ],
  );

  static final medical = Entity(
    table: 'medical',
    titleKey: 'pharmacy',
    orderBy: 'name COLLATE NOCASE',
    roles: ['pharmacist', 'doctor', 'nurse'],
    writeRoles: ['pharmacist'],
    fields: const [
      Field('code', 'code', FType.text, required: true),
      Field('name', 'name', FType.text, required: true),
      Field('unit', 'unit', FType.text),
      // Stock is only changed through stock movements.
      Field('stock', 'stock', FType.number, inForm: false),
      Field('min_stock', 'min_stock', FType.number, required: true),
      Field('price', 'price', FType.number, required: true),
    ],
  );

  static final movement = Entity(
    table: 'movement',
    titleKey: 'stock_movements',
    orderBy: 'date DESC, id DESC',
    roles: ['pharmacist'],
    writeRoles: ['pharmacist'],
    beforeSave: _movementBefore,
    onChange: _movementChange,
    onSaved: (tx, saved, id) => StockOps.apply(tx, saved, id),
    fields: const [
      Field('medical_id', 'medical', FType.fk, required: true,
          fkSql: "SELECT id, name || ' (' || code || ')' AS label FROM medical ORDER BY name"),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('type', 'type', FType.select,
          required: true, options: ['in', 'out'], defaultValue: 'in'),
      Field('quantity', 'quantity', FType.number, required: true),
      Field('lot_no', 'lot_no', FType.text),
      Field('expiry', 'expiry', FType.date),
      Field('notes', 'notes', FType.text),
    ],
  );

  /// Stock by lot with expiry dates (read only; lots are created by stock movements).
  static final batch = Entity(
    table: 'batch',
    titleKey: 'batches',
    orderBy: 'CASE WHEN expiry IS NULL THEN 1 ELSE 0 END, expiry, id',
    where: 'qty > 0',
    roles: ['pharmacist', 'doctor', 'nurse'],
    writeRoles: [],
    fields: const [
      Field('medical_id', 'medical', FType.fk,
          fkSql: 'SELECT id, name AS label FROM medical ORDER BY name'),
      Field('lot_no', 'lot_no', FType.text),
      Field('expiry', 'expiry', FType.date),
      Field('qty', 'quantity', FType.number),
    ],
  );

  static final bill = Entity(
    table: 'bill',
    titleKey: 'billing',
    orderBy: 'date DESC, id DESC',
    roles: ['receptionist'],
    writeRoles: ['receptionist'],
    allowDelete: false, // issued invoices are cancelled with a reason, never deleted
    readOnlyWhen: (r) => r['cancelled'] == 1,
    beforeSave: _billBefore,
    onChange: _billChange,
    customEditor: showInvoiceEditor,
    fields: const [
      Field('inv_no', 'invoice_no', FType.text, inForm: false),
      Field('patient_id', 'patient', FType.fk, required: true, fkSql: _patientFk),
      Field('date', 'date', FType.date, required: true, defaultToday: true),
      Field('description', 'description', FType.text, required: true),
      Field('amount', 'amount', FType.number, required: true),
      Field('paid_amount', 'paid_amount', FType.number, defaultValue: 0),
      Field('paid', 'paid', FType.bool, inForm: false),
      Field('cancel_reason', 'cancel_reason', FType.text, inForm: false),
    ],
    rowActions: [
      RowAction(Icons.payments_outlined, 'add_payment', (ctx, r) => showAddPayment(ctx, r)),
      RowAction(Icons.block, 'cancel_invoice', (ctx, r) => showCancelInvoice(ctx, r)),
      RowAction(Icons.picture_as_pdf, 'pdf_invoice',
          (ctx, r) => PdfService.invoice(ctx, r)),
    ],
  );

  static final user = Entity(
    table: 'user',
    titleKey: 'users',
    orderBy: 'username COLLATE NOCASE',
    roles: [],
    writeRoles: [],
    beforeSave: _userBefore,
    onChange: _userChange,
    fields: const [
      Field('username', 'username', FType.text, required: true),
      Field('full_name', 'full_name', FType.text, required: true),
      Field('role', 'role', FType.select,
          required: true,
          options: ['admin', 'doctor', 'nurse', 'pharmacist', 'receptionist']),
      Field('password', 'password', FType.password, inList: false, requiredOnNew: true),
      Field('active', 'active', FType.bool, defaultValue: 1),
    ],
  );

  /// Read-only activity log (admin only).
  static final audit = Entity(
    table: 'audit',
    titleKey: 'audit_log',
    orderBy: 'id DESC',
    roles: [],
    writeRoles: [],
    fields: const [
      Field('ts', 'ts', FType.text),
      Field('username', 'username', FType.text),
      Field('action', 'action', FType.select,
          options: ['insert', 'update', 'delete', 'login', 'login_failed', 'view', 'export', 'cancel']),
      Field('entity', 'entity', FType.text),
      Field('record_id', 'record_id', FType.number),
      Field('detail', 'detail', FType.text),
    ],
  );
}
