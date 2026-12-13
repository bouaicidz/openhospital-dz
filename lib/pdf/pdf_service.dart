import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' show BuildContext, ScaffoldMessenger, SnackBar, Text;
import 'package:barcode/barcode.dart' as bc;
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../db/db.dart';
import '../l10n/strings.dart';
import '../models/cash_data.dart';
import '../models/patient_file.dart';
import '../models/report_data.dart';
import '../models/rec.dart';
import '../state/guard.dart';
import '../util/files.dart';
import '../util/lab_flag.dart';
import '../util/ts.dart';

/// Per-document helper: language, direction and common widgets.
class _Ctx {
  final String lang;
  final bool rtl;
  _Ctx(this.lang) : rtl = lang == 'ar';

  String t(String k) => trLang(k, lang);
  String o(String v) {
    final k = 'opt_$v';
    final s = t(k);
    return s == k ? v : s;
  }

  List<T> order<T>(List<T> l) => rtl ? l.reversed.toList() : l;

  pw.Widget txt(String s,
          {double size = 10, bool bold = false, pw.TextAlign? align}) =>
      pw.Text(
        s,
        textDirection: rtl ? pw.TextDirection.rtl : pw.TextDirection.ltr,
        textAlign: align ?? (rtl ? pw.TextAlign.right : pw.TextAlign.left),
        style: pw.TextStyle(
            fontSize: size,
            fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal),
      );

  pw.Widget kv(String label, String value) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 2),
        child: pw.Row(
          mainAxisAlignment: rtl ? pw.MainAxisAlignment.end : pw.MainAxisAlignment.start,
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: order<pw.Widget>([
            txt('$label :', bold: true),
            pw.SizedBox(width: 6),
            pw.Flexible(child: txt(value)),
          ]),
        ),
      );

  pw.Widget section(String title) => pw.Padding(
        padding: const pw.EdgeInsets.only(top: 14, bottom: 4),
        child: txt(title, size: 12, bold: true),
      );

  pw.Widget table(List<String> heads, List<List<String>> rows, {List<double>? flex}) {
    final fl = order<double>(flex ?? List<double>.filled(heads.length, 1));
    pw.Widget cell(String s, {bool head = false}) => pw.Padding(
          padding: const pw.EdgeInsets.all(4),
          child: txt(s, size: 9, bold: head),
        );
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey500, width: 0.5),
      columnWidths: <int, pw.TableColumnWidth>{
        for (var i = 0; i < fl.length; i++) i: pw.FlexColumnWidth(fl[i]),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: order<pw.Widget>([for (final h in heads) cell(h, head: true)]),
        ),
        for (final r in rows)
          pw.TableRow(children: order<pw.Widget>([for (final v in r) cell(v)])),
      ],
    );
  }
}

class PdfService {
  // ------------------------------------------------------------------ public
  /// Invoice of one bill.
  static Future<void> invoice(BuildContext context, Rec bill) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final pat = (await Db.db.query('patient',
                where: 'id = ?', whereArgs: [bill['patient_id']]))
            .first;
        final money = NumberFormat('#,##0.00');
        final amount = (bill['amount'] as num).toDouble();
        final paidAmt = (bill['paid_amount'] as num?)?.toDouble() ?? 0;
        final cur = c.t('currency');
        final id = '${bill['inv_no'] ?? '${bill['id']}'.padLeft(5, '0')}';
        final name = '${pat['last_name']} ${pat['first_name']}';
        final ins = '${pat['insurance_no'] ?? ''}';
        String qn(num v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';
        final items = await Db.db.query('bill_item',
            where: 'bill_id = ?', whereArgs: [bill['id']], orderBy: 'id');
        final List<List<String>> lineRows = items.isEmpty
            ? [
                ['${bill['description']}', '1', money.format(amount), money.format(amount)]
              ]
            : [
                for (final it in items)
                  [
                    '${it['description']}',
                    qn(it['qty'] as num),
                    money.format((it['unit_price'] as num).toDouble()),
                    money.format((it['qty'] as num).toDouble() * (it['unit_price'] as num).toDouble()),
                  ]
              ];

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 8),
          c.txt('${c.t('invoice')} N° $id', size: 16, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 14),
          c.kv(c.t('date'), '${bill['date']}'),
          c.kv(c.t('patient'), name),
          if (ins.isNotEmpty) c.kv(c.t('insurance_no'), ins),
          pw.SizedBox(height: 12),
          c.table(
              [c.t('description'), c.t('quantity'), c.t('unit_price'), '${c.t('total')} ($cur)'],
              lineRows,
              flex: [4, 1, 1.6, 1.8]),
          pw.SizedBox(height: 10),
          c.txt('${c.t('total')} : ${money.format(amount)} $cur',
              size: 13, bold: true, align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
          pw.SizedBox(height: 4),
          c.txt('${c.t('paid_amount')} : ${money.format(paidAmt)} $cur',
              align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
          c.txt('${c.t('balance')} : ${money.format(amount - paidAmt)} $cur',
              bold: true, align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
          pw.SizedBox(height: 6),
          c.txt(bill['paid'] == 1 ? c.t('paid') : c.t('unpaid'),
              bold: true, align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
          pw.SizedBox(height: 16),
          pw.Align(
            alignment: c.rtl ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
            child: pw.BarcodeWidget(
              barcode: bc.Barcode.qrCode(),
              data: 'OHDZ:INV:$id:${bill['date']}:${amount.toStringAsFixed(2)}',
              width: 72,
              height: 72,
            ),
          ),
        ]);
        return (doc, 'facture_$id');
      });

  /// Prescription (ordonnance) of one outpatient visit.
  static Future<void> prescription(BuildContext context, Rec opd) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final pat = (await Db.db.query('patient',
                where: 'id = ?', whereArgs: [opd['patient_id']]))
            .first;
        final age = PatientFileData.ageOf(pat['birth_date']);
        final name = '${pat['last_name']} ${pat['first_name']}';
        final lines = '${opd['treatment'] ?? ''}'
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty)
            .toList();
        final doctor = '${opd['doctor'] ?? ''}';
        final diag = '${opd['diagnosis'] ?? ''}';
        String qn(num v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';
        final rxRows = await Db.db.rawQuery(
            'SELECT m.name, r.quantity, r.dosage FROM rx_item r JOIN medical m ON m.id = r.medical_id '
            'WHERE r.opd_id = ? ORDER BY r.id',
            [opd['id']]);

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 8),
          c.txt(c.t('prescription'), size: 18, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 14),
          c.kv(c.t('date'), '${opd['date']}'),
          c.kv(c.t('patient'), age == null ? name : '$name ($age ${c.t('years')})'),
          if (doctor.isNotEmpty) c.kv(c.t('doctor'), doctor),
          if (diag.isNotEmpty) c.kv(c.t('diagnosis'), diag),
          pw.Divider(),
          pw.SizedBox(height: 6),
          if (lines.isEmpty && rxRows.isEmpty) c.txt(c.t('no_records')),
          for (final l in lines)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 4),
              child: c.txt(l, size: 12),
            ),
          if (rxRows.isNotEmpty)
            c.table(
              [c.t('medical'), c.t('quantity'), c.t('dosage')],
              [
                for (final r in rxRows)
                  ['${r['name']}', qn(r['quantity'] as num), '${r['dosage'] ?? ''}']
              ],
              flex: [3, 1, 3],
            ),
          pw.SizedBox(height: 60),
          c.txt(c.t('signature'),
              align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
        ]);
        return (doc, 'ordonnance_${opd['id']}');
      });

  /// Complete patient file.
  static Future<void> patientFile(BuildContext context, int patientId) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final d = await PatientFileData.load(patientId);
        await Db.logAudit(Guard.username, 'export', 'patient', patientId, 'pdf');
        final money = NumberFormat('#,##0.00');
        String s(Object? v) => v == null ? '' : '$v';
        String _n(Object? v) {
          if (v == null) return '';
          final x = (v as num).toDouble();
          return x == x.roundToDouble() ? '${x.toInt()}' : '$x';
        }

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 6),
          c.txt('${c.t('patient_file')} - ${d.fullName}',
              size: 16, bold: true, align: pw.TextAlign.center),
          c.section(c.t('personal_info')),
          for (final e in d.infoPairs(c.t, c.o)) c.kv(e.key, e.value),
          c.section(c.t('opd')),
          if (d.opd.isEmpty)
            c.txt(c.t('no_records'))
          else
            c.table(
              [c.t('date'), c.t('complaint'), c.t('diagnosis'), c.t('treatment'), c.t('doctor')],
              [
                for (final r in d.opd)
                  [s(r['date']), s(r['complaint']), s(r['diagnosis']), s(r['treatment']), s(r['doctor'])]
              ],
              flex: [1.2, 2, 2, 3, 1.5],
            ),
          c.section(c.t('admissions')),
          if (d.admissions.isEmpty)
            c.txt(c.t('no_records'))
          else
            c.table(
              [c.t('admit_date'), c.t('discharge_date'), c.t('ward'), c.t('diagnosis'), c.t('status')],
              [
                for (final r in d.admissions)
                  [s(r['admit_date']), s(r['discharge_date']), s(r['ward']), s(r['diagnosis']), c.o(s(r['status']))]
              ],
              flex: [1.3, 1.3, 2, 2.5, 1.3],
            ),
          c.section(c.t('lab_requests')),
          if (d.labs.isEmpty)
            c.txt(c.t('no_records'))
          else
            c.table(
              [c.t('date'), c.t('exam'), c.t('result'), c.t('status')],
              [
                for (final r in d.labs)
                  [
                    s(r['date']),
                    s(r['exam']),
                    s(r['result']) + _flagText(c, s(r['result']), s(r['ref_range']), d.sex),
                    c.o(s(r['status']))
                  ]
              ],
              flex: [1.3, 3, 3, 1.3],
            ),
          c.section(c.t('vitals')),
          if (d.vitals.isEmpty)
            c.txt(c.t('no_records'))
          else
            c.table(
              [c.t('date'), c.t('temperature'), 'TA', c.t('pulse'), c.t('spo2'), c.t('weight'), c.t('bmi')],
              [
                for (final r in d.vitals)
                  [
                    s(r['date']),
                    s(r['temperature']),
                    (r['systolic'] == null && r['diastolic'] == null)
                        ? ''
                        : '${_n(r['systolic'])}/${_n(r['diastolic'])}',
                    _n(r['pulse']),
                    _n(r['spo2']),
                    _n(r['weight']),
                    _n(r['bmi'])
                  ]
              ],
              flex: [1.3, 1.3, 1.3, 1, 1, 1, 1],
            ),
          c.section(c.t('billing')),
          if (d.bills.isEmpty)
            c.txt(c.t('no_records'))
          else
            c.table(
              [c.t('date'), c.t('description'), '${c.t('amount')} (${c.t('currency')})', c.t('paid')],
              [
                for (final r in d.bills)
                  [
                    s(r['date']),
                    s(r['description']),
                    money.format((r['amount'] as num).toDouble()),
                    r['paid'] == 1 ? '✓' : '—'
                  ]
              ],
              flex: [1.3, 4, 1.7, 0.8],
            ),
        ]);
        return (doc, 'dossier_${patientId}');
      });

  /// Medical certificate (days == 0) or sick-leave certificate (days > 0) for one visit.
  static Future<void> certificate(BuildContext context, Rec opd, int days) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final pat = (await Db.db.query('patient',
                where: 'id = ?', whereArgs: [opd['patient_id']]))
            .first;
        final name = '${pat['last_name']} ${pat['first_name']}';
        final doctor = '${opd['doctor'] ?? ''}'.trim().isEmpty
            ? c.t('doctor_default')
            : '${opd['doctor']}';
        final diag = '${opd['diagnosis'] ?? ''}'.trim();
        final date = '${opd['date']}';
        final leave = days > 0;
        final body = c
            .t(leave ? 'cert_leave_text' : 'cert_plain_text')
            .replaceAll('{doctor}', doctor)
            .replaceAll('{name}', name)
            .replaceAll('{days}', '$days')
            .replaceAll('{date}', date)
            .replaceAll('{diagnosis}', diag.isEmpty ? '-' : diag);

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 24),
          c.txt(c.t(leave ? 'leave_title' : 'certificate'),
              size: 18, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 30),
          c.txt(body, size: 13),
          pw.SizedBox(height: 40),
          c.txt('${c.t('date')} : $date'),
          pw.SizedBox(height: 70),
          c.txt(c.t('signature'),
              align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
        ]);
        return (doc, 'certificat_${opd['id']}');
      });

  /// Laboratory result sheet for one lab request.
  static Future<void> labReport(BuildContext context, Rec lab) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final pat = (await Db.db.query('patient',
                where: 'id = ?', whereArgs: [lab['patient_id']]))
            .first;
        final exam = (await Db.db.query('exam',
                where: 'id = ?', whereArgs: [lab['exam_id']]))
            .first;
        final name = '${pat['last_name']} ${pat['first_name']}';
        final age = PatientFileData.ageOf(pat['birth_date']);

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 8),
          c.txt(c.t('lab_report'), size: 18, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 14),
          c.kv(c.t('date'), '${lab['date']}'),
          c.kv(c.t('patient'), age == null ? name : '$name ($age ${c.t('years')})'),
          pw.SizedBox(height: 12),
          c.table(
            [c.t('exam'), c.t('result'), c.t('reference_range')],
            [
              [
                '${exam['name']}',
                '${lab['result'] ?? ''}${_flagText(c, '${lab['result'] ?? ''}', '${exam['reference_range'] ?? ''}', '${pat['sex'] ?? ''}')}',
                '${exam['reference_range'] ?? ''}',
              ]
            ],
            flex: [3, 3, 2.5],
          ),
          pw.SizedBox(height: 8),
          c.kv(c.t('status'), c.o('${lab['status']}')),
          pw.SizedBox(height: 60),
          c.txt(c.t('signature'),
              align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
        ]);
        return (doc, 'analyse_${lab['id']}');
      });

  /// Activity report for a period.
  static Future<void> report(BuildContext context, ReportData d) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final money = NumberFormat('#,##0.00');
        final cur = c.t('currency');
        String n(num v) => v == v.roundToDouble() ? '${v.toInt()}' : '$v';

        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 6),
          c.txt(c.t('report_title'), size: 18, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 4),
          c.txt('${c.t('period_from')} ${d.from} ${c.t('period_to')} ${d.to}',
              align: pw.TextAlign.center),
          pw.SizedBox(height: 14),
          c.table(
            [c.t('indicator'), c.t('value')],
            [
              [c.t('new_patients'), '${d.newPatients}'],
              [c.t('opd'), '${d.opd}'],
              [c.t('admissions'), '${d.admissions}'],
              [c.t('discharges'), '${d.discharges}'],
              [c.t('lab_requests'), '${d.labs}'],
              [c.t('appt_done'), '${d.apptDone}'],
              [c.t('appt_cancelled'), '${d.apptCancelled}'],
              [c.t('appt_noshow'), '${d.apptNoshow}'],
              ['${c.t('billed_total')} ($cur)', money.format(d.billed)],
              ['${c.t('collected_total')} ($cur)', money.format(d.collected)],
            ],
            flex: [3, 1.5],
          ),
          c.section(c.t('top_diagnoses')),
          if (d.topDiag.isEmpty)
            c.txt(c.t('no_data'))
          else
            c.table(
              [c.t('diagnosis'), c.t('value')],
              [for (final r in d.topDiag) ['${r['label']}', n(r['c'] as num)]],
              flex: [4, 1],
            ),
          c.section(c.t('top_meds')),
          if (d.topMeds.isEmpty)
            c.txt(c.t('no_data'))
          else
            c.table(
              [c.t('medical'), c.t('quantity')],
              [for (final r in d.topMeds) ['${r['label']}', n(r['c'] as num)]],
              flex: [4, 1],
            ),
        ]);
        return (doc, 'rapport_${d.from}_${d.to}');
      });

  /// Patient identity card (A6 landscape).
  static Future<void> patientCard(BuildContext context, int patientId) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final d = await PatientFileData.load(patientId);
        String f(String k) => '${d.patient[k] ?? ''}';
        final doc = pw.Document(theme: await _theme());
        doc.addPage(pw.Page(
          pageFormat: PdfPageFormat.a6.landscape,
          margin: const pw.EdgeInsets.all(18),
          build: (_) => pw.Container(
            decoration: pw.BoxDecoration(
                border: pw.Border.all(color: PdfColors.grey600, width: 1)),
            padding: const pw.EdgeInsets.all(12),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
              c.txt(h['name']!, size: 13, bold: true, align: pw.TextAlign.center),
              pw.Divider(),
              pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: c.order<pw.Widget>([
                  pw.Expanded(
                    child: pw.Column(
                      crossAxisAlignment:
                          c.rtl ? pw.CrossAxisAlignment.end : pw.CrossAxisAlignment.start,
                      children: [
                        c.txt(d.fullName, size: 16, bold: true),
                        pw.SizedBox(height: 4),
                        c.kv(c.t('patient_no'), '$patientId'.padLeft(6, '0')),
                        if (f('birth_date').isNotEmpty) c.kv(c.t('birth_date'), f('birth_date')),
                        if (f('blood_group').isNotEmpty) c.kv(c.t('blood_group'), f('blood_group')),
                        if (f('phone').isNotEmpty) c.kv(c.t('phone'), f('phone')),
                        if (f('insurance_no').isNotEmpty)
                          c.kv(c.t('insurance_no'), f('insurance_no')),
                        if (d.allergies.isNotEmpty) c.kv(c.t('allergies'), d.allergies),
                      ],
                    ),
                  ),
                  pw.SizedBox(width: 10),
                  pw.BarcodeWidget(
                    barcode: bc.Barcode.qrCode(),
                    data: 'OHDZ:PAT:${'$patientId'.padLeft(6, '0')}',
                    width: 84,
                    height: 84,
                  ),
                ]),
              ),
            ]),
          ),
        ));
        return (doc, 'carte_$patientId');
      });

  /// Daily cash closing sheet.
  static Future<void> cashClosing(BuildContext context, CashData d, String cashier) =>
      _run(context, (c) async {
        final h = await _hospital(c);
        final money = NumberFormat('#,##0.00');
        final cur = c.t('currency');
        final doc = pw.Document(theme: await _theme());
        _page(doc, [
          _header(c, h),
          pw.SizedBox(height: 6),
          c.txt(c.t('cash_closing'), size: 18, bold: true, align: pw.TextAlign.center),
          pw.SizedBox(height: 4),
          c.txt('${c.t('date')} : ${d.date}', align: pw.TextAlign.center),
          if (d.mineOnly) c.txt('${c.t('cashier')} : $cashier', align: pw.TextAlign.center),
          pw.SizedBox(height: 14),
          if (d.payments.isEmpty)
            c.txt(c.t('no_data'))
          else
            c.table(
              [c.t('time'), c.t('invoice_no'), c.t('patient'), c.t('method'), '${c.t('amount')} ($cur)'],
              [
                for (final p in d.payments)
                  [
                    hhmm(p['created_at']),
                    '${p['inv_no'] ?? p['bill_id']}',
                    '${p['patient']}',
                    c.o('${p['method']}'),
                    money.format((p['amount'] as num).toDouble()),
                  ]
              ],
              flex: [1, 1, 3, 1.8, 1.8],
            ),
          c.section(c.t('method')),
          c.table(
            [c.t('method'), '${c.t('amount')} ($cur)'],
            [
              for (final e in d.byMethod.entries) [c.o(e.key), money.format(e.value)]
            ],
            flex: [3, 2],
          ),
          pw.SizedBox(height: 10),
          c.txt('${c.t('total_collected')} : ${money.format(d.total)} $cur',
              size: 14, bold: true, align: c.rtl ? pw.TextAlign.left : pw.TextAlign.right),
          pw.SizedBox(height: 50),
          pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: c.order<pw.Widget>([c.txt(c.t('cashier')), c.txt(c.t('supervisor'))]),
          ),
        ]);
        return (doc, 'caisse_${d.date}');
      });

  // ----------------------------------------------------------------- helpers
  static Future<void> _run(
    BuildContext context,
    Future<(pw.Document, String)> Function(_Ctx c) build,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    final c = _Ctx(context.lang);
    try {
      final (doc, name) = await build(c);
      final dir = Directory(p.join(await Db.docsDir(), 'PDF'));
      await dir.create(recursive: true);
      final file = File(p.join(dir.path, '${name}_${Db.stamp()}.pdf'));
      await file.writeAsBytes(await doc.save(), flush: true);
      try {
        await openPath(file.path);
      } catch (_) {/* the file is saved anyway */}
      messenger.showSnackBar(SnackBar(content: Text('${c.t('saved_pdf')} ${file.path}')));
    } catch (_) {
      messenger.showSnackBar(SnackBar(content: Text(c.t('pdf_error'))));
    }
  }

  static void _page(pw.Document doc, List<pw.Widget> children) {
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      build: (_) => children,
    ));
  }

  static Future<Map<String, String>> _hospital(_Ctx c) async {
    final name = await Db.getSetting('hosp_name');
    return {
      'name': name.isEmpty ? c.t('app_title') : name,
      'address': await Db.getSetting('hosp_address'),
      'phone': await Db.getSetting('hosp_phone'),
      'legal': [
        for (final k in const ['nif', 'nis', 'rc', 'ai'])
          if ((await Db.getSetting('hosp_$k')).trim().isNotEmpty)
            '${k.toUpperCase()} : ${(await Db.getSetting('hosp_$k')).trim()}'
      ].join('   ·   '),
    };
  }

  static pw.Widget _header(_Ctx c, Map<String, String> h) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.center,
        children: [
          c.txt(h['name']!, size: 16, bold: true, align: pw.TextAlign.center),
          if (h['address']!.isNotEmpty) c.txt(h['address']!, align: pw.TextAlign.center),
          if (h['phone']!.isNotEmpty)
            c.txt('${c.t('phone')} : ${h['phone']}', align: pw.TextAlign.center),
          if (h['legal']!.isNotEmpty) c.txt(h['legal']!, size: 9, align: pw.TextAlign.center),
          pw.Divider(thickness: 1),
        ],
      );

  static String _flagText(_Ctx c, String result, String range, String sex) {
    final f = labFlag(result, range, sex: sex);
    if (f == null) return '';
    return ' (${c.t(f == 'H' ? 'flag_high' : 'flag_low')})';
  }

  static ByteData _bd(Uint8List b) => ByteData.view(b.buffer, b.offsetInBytes, b.length);

  /// Uses a Windows system font that covers Latin + Arabic (Arial, then Tahoma,
  /// then Segoe UI). Falls back to the built-in Latin-only font.
  static Future<pw.ThemeData> _theme() async {
    final win = Platform.environment['WINDIR'] ?? r'C:\Windows';
    final dir = p.join(win, 'Fonts');
    const pairs = [
      ['arial.ttf', 'arialbd.ttf'],
      ['tahoma.ttf', 'tahomabd.ttf'],
      ['segoeui.ttf', 'segoeuib.ttf'],
    ];
    for (final pr in pairs) {
      final f1 = File(p.join(dir, pr[0]));
      final f2 = File(p.join(dir, pr[1]));
      if (await f1.exists() && await f2.exists()) {
        return pw.ThemeData.withFont(
          base: pw.Font.ttf(_bd(await f1.readAsBytes())),
          bold: pw.Font.ttf(_bd(await f2.readAsBytes())),
        );
      }
    }
    return pw.ThemeData.base();
  }
}
