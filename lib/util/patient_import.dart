import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/db.dart';
import '../state/guard.dart';
import 'name_norm.dart';
import 'files.dart';

class ImportResult {
  int imported = 0, skipped = 0, updated = 0, errors = 0;
  bool missingColumns = false;
}

/// Imports patients from a CSV file (UTF-8 or Windows-1252, separator ; , or tab).
class PatientImport {
  static const _templateHeader =
      'last_name;first_name;birth_date;sex;phone;wilaya;address;blood_group;insurance_no;allergies;chronic;notes';

  static const Map<String, List<String>> _aliases = {
    'last_name': ['lastname', 'nom', 'nomdefamille', 'famille', 'surname', 'اللقب'],
    'first_name': ['firstname', 'prenom', 'prenoms', 'givenname', 'الاسم'],
    'birth_date': ['birthdate', 'datenaissance', 'datedenaissance', 'naissance', 'dob', 'datenais', 'تاريخالميلاد'],
    'sex': ['sex', 'sexe', 'genre', 'gender', 'الجنس'],
    'phone': ['phone', 'telephone', 'tel', 'mobile', 'portable', 'الهاتف'],
    'wilaya': ['wilaya', 'الولاية'],
    'address': ['address', 'adresse', 'العنوان'],
    'blood_group': ['bloodgroup', 'groupesanguin', 'groupe', 'فصيلةالدم'],
    'insurance_no': ['insuranceno', 'numerosecuritesociale', 'nss', 'chifa', 'numassure', 'numeroassure', 'رقمالضمانالاجتماعي'],
    'allergies': ['allergies', 'allergie', 'الحساسية'],
    'chronic': ['chronic', 'maladieschroniques', 'antecedents', 'الأمراضالمزمنة'],
    'notes': ['notes', 'note', 'remarques', 'observations', 'ملاحظات'],
  };

  static const Map<String, String> _accents = {
    'à': 'a', 'â': 'a', 'ä': 'a', 'á': 'a', 'ã': 'a', 'ç': 'c',
    'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i',
    'ñ': 'n', 'ó': 'o', 'ò': 'o', 'ô': 'o', 'ö': 'o', 'õ': 'o',
    'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y',
  };

  static String _norm(String s) {
    var t = s.trim().toLowerCase();
    _accents.forEach((k, v) => t = t.replaceAll(k, v));
    return t.replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF]'), '');
  }

  /// Lower-case, accent-free, letters and digits only (header matching).
  static String norm(String s) => _norm(s);

  static String? _field(String header) {
    final n = _norm(header);
    for (final e in _aliases.entries) {
      if (e.value.contains(n)) return e.key;
    }
    return null;
  }

  static int _count(String s, String ch) => ch.allMatches(s).length;

  /// Minimal RFC 4180 parser (quotes, doubled quotes, newlines inside quotes).
  static List<List<String>> parseCsv(String input) {
    var text = input;
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final firstLine = text.split('\n').first;
    final delim = [';', ',', '\t']
        .reduce((a, b) => _count(firstLine, a) >= _count(firstLine, b) ? a : b);
    final rows = <List<String>>[];
    var row = <String>[];
    final cell = StringBuffer();
    var inQuotes = false;

    void endRow() {
      row.add(cell.toString());
      cell.clear();
      if (row.any((c) => c.trim().isNotEmpty)) rows.add(row);
      row = <String>[];
    }

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            cell.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          cell.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
      } else if (ch == delim) {
        row.add(cell.toString());
        cell.clear();
      } else if (ch == '\n' || ch == '\r') {
        if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
        endRow();
      } else {
        cell.write(ch);
      }
    }
    if (cell.isNotEmpty || row.isNotEmpty) endRow();
    return rows;
  }

  static String? _date(String s) {
    final t = s.trim();
    if (t.isEmpty) return null;
    int y, mo, d;
    final a = RegExp(r'^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})$').firstMatch(t);
    if (a != null) {
      y = int.parse(a[1]!);
      mo = int.parse(a[2]!);
      d = int.parse(a[3]!);
    } else {
      final b = RegExp(r'^(\d{1,2})[-/.](\d{1,2})[-/.](\d{4})$').firstMatch(t);
      if (b == null) return null;
      d = int.parse(b[1]!);
      mo = int.parse(b[2]!);
      y = int.parse(b[3]!);
    }
    final dt = DateTime(y, mo, d);
    if (dt.year != y || dt.month != mo || dt.day != d) return null;
    return '${y.toString().padLeft(4, '0')}-${mo.toString().padLeft(2, '0')}-${d.toString().padLeft(2, '0')}';
  }

  static String? _sex(String s) {
    final t = _norm(s);
    if (t.isEmpty) return null;
    if (const ['m', 'h', 'homme', 'male', 'masculin', 'ذكر', '1'].contains(t)) return 'M';
    if (const ['f', 'femme', 'female', 'feminin', 'أنثى', 'انثى', '2'].contains(t)) return 'F';
    return null;
  }

  /// Only values the app's drop-downs know about are kept (anything else would break the edit form).
  static String? _wilaya(String s) {
    final t = s.trim();
    if (t.isEmpty) return null;
    final n = int.tryParse(t);
    if (n != null && n >= 1 && n <= wilayas.length) return wilayas[n - 1];
    final name = _norm(t.replaceAll(RegExp(r'^\d+\s*-\s*'), ''));
    for (final w in wilayas) {
      if (_norm(w.substring(5)) == name) return w;
    }
    return null;
  }

  static String? _blood(String s) {
    final t = s.trim().toUpperCase().replaceAll(' ', '');
    return const ['A+', 'A-', 'B+', 'B-', 'AB+', 'AB-', 'O+', 'O-'].contains(t) ? t : null;
  }

  /// Throws StateError('file_not_found') when the file does not exist.
  static Future<ImportResult> run(String rawPath, String username) async {
    Guard.require(const ['doctor', 'nurse', 'receptionist']);
    final path = rawPath.trim().replaceAll('"', '');
    final file = File(path);
    if (path.isEmpty || !file.existsSync()) throw StateError('file_not_found');

    final bytes = await file.readAsBytes();
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes); // Excel "CSV" files are often Windows-1252
    }

    final res = ImportResult();
    final rows = parseCsv(text);
    if (rows.isEmpty) return res;
    final header = rows.first.map(_field).toList();
    if (!header.contains('last_name') ||
        !header.contains('first_name') ||
        !header.contains('sex') ||
        !header.contains('birth_date')) {
      res.missingColumns = true;
      return res;
    }

    await Db.db.transaction((tx) async {
      final seen = <String>{};
      for (var r = 1; r < rows.length; r++) {
        final row = rows[r];
        String cell(String f) {
          final i = header.indexOf(f);
          return (i < 0 || i >= row.length) ? '' : row[i].trim();
        }

        String? orNull(String v) => v.isEmpty ? null : v;
        final last = cell('last_name');
        final first = cell('first_name');
        final sex = _sex(cell('sex'));
        if (last.isEmpty || first.isEmpty || sex == null) {
          res.errors++;
          continue;
        }
        final birth = _date(cell('birth_date'));
        if (birth == null) {
          res.errors++; // the birth date is mandatory (it identifies the patient)
          continue;
        }
        final ln = normName(last);
        final fn = normName(first);
        final key = '$ln|$fn|$birth';
        final found = await tx.rawQuery(
            'SELECT COUNT(*) AS c FROM patient WHERE last_name_norm = ? '
            'AND first_name_norm = ? AND birth_date = ?',
            [ln, fn, birth]);
        if ((found.first['c'] as num).toInt() > 0 || seen.contains(key)) {
          res.skipped++;
          continue;
        }
        seen.add(key);
        await tx.insert('patient', {
          'last_name': last,
          'first_name': first,
          'last_name_norm': ln,
          'first_name_norm': fn,
          'birth_date': birth,
          'sex': sex,
          'phone': orNull(cell('phone')),
          'wilaya': _wilaya(cell('wilaya')),
          'address': orNull(cell('address')),
          'blood_group': _blood(cell('blood_group')),
          'insurance_no': orNull(cell('insurance_no')),
          'allergies': orNull(cell('allergies')),
          'chronic': orNull(cell('chronic')),
          'notes': orNull(cell('notes')),
        });
        res.imported++;
      }
    });
    await Db.logAudit(username, 'insert', 'patient', null, 'csv import: ${res.imported}');
    return res;
  }

  /// Writes an example CSV (with the accepted column names) and opens it.
  static Future<String> writeTemplate() async {
    final dir = await subDir('Exports');
    final file = File(p.join(dir.path, 'modele_import_patients.csv'));
    await file.writeAsString(
      '\uFEFF$_templateHeader\nBenali;Ahmed;1985-03-12;M;0550000000;09 - Blida;Rue des Martyrs;O+;1234567890;Pénicilline;;Exemple\n',
      flush: true,
    );
    try {
      await openPath(file.path);
    } catch (_) {}
    return file.path;
  }
}
