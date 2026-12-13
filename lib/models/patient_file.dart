import '../db/db.dart';
import 'rec.dart';

/// Everything recorded about one patient.
class PatientFileData {
  final Rec patient;
  final List<Rec> opd, admissions, labs, bills, vitals, appointments;

  PatientFileData({
    required this.patient,
    required this.opd,
    required this.admissions,
    required this.labs,
    required this.bills,
    required this.vitals,
    required this.appointments,
  });

  static Future<PatientFileData> load(int id) async {
    final d = Db.db;
    final pat = (await d.query('patient', where: 'id = ?', whereArgs: [id])).first;
    return PatientFileData(
      patient: pat,
      opd: await d.query('opd',
          where: 'patient_id = ?', whereArgs: [id], orderBy: 'date DESC, id DESC'),
      admissions: await d.rawQuery(
          'SELECT a.admit_date, a.discharge_date, w.name AS ward, a.diagnosis, a.status '
          'FROM admission a JOIN ward w ON w.id = a.ward_id '
          'WHERE a.patient_id = ? ORDER BY a.admit_date DESC, a.id DESC',
          [id]),
      labs: await d.rawQuery(
          'SELECT l.date, e.name AS exam, l.result, l.status, e.reference_range AS ref_range '
          'FROM lab l JOIN exam e ON e.id = l.exam_id '
          'WHERE l.patient_id = ? ORDER BY l.date DESC, l.id DESC',
          [id]),
      bills: await d.query('bill',
          where: 'patient_id = ?', whereArgs: [id], orderBy: 'date DESC, id DESC'),
      vitals: await d.query('vital',
          where: 'patient_id = ?', whereArgs: [id], orderBy: 'date DESC, id DESC'),
      appointments: await d.query('appointment',
          where: 'patient_id = ?', whereArgs: [id], orderBy: 'date DESC, time DESC'),
    );
  }

  String get fullName => '${patient['last_name']} ${patient['first_name']}';
  String get allergies => '${patient['allergies'] ?? ''}'.trim();
  String get sex => '${patient['sex'] ?? ''}';

  static int? ageOf(Object? birthDate) {
    final b = DateTime.tryParse('${birthDate ?? ''}');
    if (b == null) return null;
    final n = DateTime.now();
    var a = n.year - b.year;
    if (n.month < b.month || (n.month == b.month && n.day < b.day)) a--;
    return a < 0 ? null : a;
  }

  int? get age => ageOf(patient['birth_date']);

  /// Label/value pairs of the identity block (empty values are skipped).
  List<MapEntry<String, String>> infoPairs(
      String Function(String) tr, String Function(String) opt) {
    String s(String k) => '${patient[k] ?? ''}';
    final a = age;
    final out = <MapEntry<String, String>>[
      MapEntry(tr('last_name'), s('last_name')),
      MapEntry(tr('first_name'), s('first_name')),
      MapEntry(tr('birth_date'),
          s('birth_date').isEmpty ? '' : '${s('birth_date')}${a == null ? '' : ' ($a ${tr('years')})'}'),
      MapEntry(tr('sex'), s('sex').isEmpty ? '' : opt(s('sex'))),
      MapEntry(tr('phone'), s('phone')),
      MapEntry(tr('wilaya'), s('wilaya')),
      MapEntry(tr('blood_group'), s('blood_group')),
      MapEntry(tr('allergies'), s('allergies')),
      MapEntry(tr('chronic'), s('chronic')),
      MapEntry(tr('address'), s('address')),
      MapEntry(tr('insurance_no'), s('insurance_no')),
      MapEntry(tr('notes'), s('notes')),
    ];
    return out.where((e) => e.value.isNotEmpty).toList();
  }
}
