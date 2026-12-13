import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/db.dart';
import '../state/guard.dart';
import 'files.dart';
import 'patient_import.dart';

/// CSV import (update-or-insert) of the lab exam catalogue and the medicine list.
class CatalogImport {
  static const Map<String, List<String>> _examAliases = {
    'name': ['name', 'nom', 'examen', 'analyse', 'designation', 'libelle', 'التحليل', 'الاسم'],
    'price': ['price', 'prix', 'tarif', 'cout', 'السعر'],
    'reference_range': ['referencerange', 'reference', 'valeurs', 'valeursdereference', 'normes', 'norme', 'القيمالمرجعية'],
  };

  static const Map<String, List<String>> _medAliases = {
    'code': ['code', 'codeproduit', 'reference', 'ref', 'الرمز'],
    'name': ['name', 'nom', 'designation', 'medicament', 'dci', 'produit', 'الاسم'],
    'unit': ['unit', 'unite', 'forme', 'presentation', 'الوحدة'],
    'min_stock': ['minstock', 'stockmin', 'stockminimum', 'seuil', 'seuilalerte', 'الحدالأدنى'],
    'price': ['price', 'prix', 'tarif', 'prixunitaire', 'السعر'],
  };

  static String? _fieldOf(String header, Map<String, List<String>> aliases) {
    final n = PatientImport.norm(header);
    for (final e in aliases.entries) {
      if (e.key.replaceAll('_', '') == n || e.value.contains(n)) return e.key;
    }
    return null;
  }

  static double? _num(String s) {
    final t = s.trim().replaceAll(RegExp(r'\s'), '').replaceAll(',', '.');
    return t.isEmpty ? null : double.tryParse(t);
  }

  static Future<List<List<String>>> _rows(String rawPath) async {
    final path = rawPath.trim().replaceAll('"', '');
    final file = File(path);
    if (path.isEmpty || !file.existsSync()) throw StateError('file_not_found');
    final bytes = await file.readAsBytes();
    String text;
    try {
      text = utf8.decode(bytes);
    } on FormatException {
      text = latin1.decode(bytes);
    }
    return PatientImport.parseCsv(text);
  }

  /// Existing exams (same name, case-insensitive) are updated, new ones are added.
  static Future<ImportResult> importExams(String rawPath, String user) async {
    Guard.require(const <String>[]); // exam catalogue: administrator
    final rows = await _rows(rawPath);
    final res = ImportResult();
    if (rows.isEmpty) return res;
    final header = [for (final h in rows.first) _fieldOf(h, _examAliases)];
    if (!header.contains('name')) {
      res.missingColumns = true;
      return res;
    }
    await Db.db.transaction((tx) async {
      for (var r = 1; r < rows.length; r++) {
        final row = rows[r];
        String cell(String f) {
          final i = header.indexOf(f);
          return (i < 0 || i >= row.length) ? '' : row[i].trim();
        }

        final name = cell('name');
        final priceTxt = cell('price');
        final price = _num(priceTxt);
        if (name.isEmpty || (priceTxt.isNotEmpty && price == null) || (price != null && price < 0)) {
          res.errors++;
          continue;
        }
        final range = cell('reference_range');
        final ex = await tx.query('exam', where: 'lower(name) = lower(?)', whereArgs: [name]);
        if (ex.isEmpty) {
          await tx.insert('exam', {
            'name': name,
            'price': price ?? 0.0,
            'reference_range': range.isEmpty ? null : range,
          });
          res.imported++;
        } else {
          final upd = <String, Object?>{
            if (price != null) 'price': price,
            if (range.isNotEmpty) 'reference_range': range,
          };
          if (upd.isNotEmpty) {
            await tx.update('exam', upd, where: 'id = ?', whereArgs: [ex.first['id']]);
          }
          res.updated++;
        }
      }
    });
    await Db.logAudit(user, 'update', 'exam', null, 'csv import: +${res.imported} ~${res.updated}');
    return res;
  }

  /// Medicines are matched by code (or by name when no code is given); stock is never touched.
  static Future<ImportResult> importMedicines(String rawPath, String user) async {
    Guard.require(const ['pharmacist']);
    final rows = await _rows(rawPath);
    final res = ImportResult();
    if (rows.isEmpty) return res;
    final header = [for (final h in rows.first) _fieldOf(h, _medAliases)];
    if (!header.contains('name')) {
      res.missingColumns = true;
      return res;
    }
    await Db.db.transaction((tx) async {
      final mx = await tx.rawQuery(
          "SELECT MAX(CAST(SUBSTR(code, 5) AS INTEGER)) AS m FROM medical WHERE code LIKE 'MED-%'");
      var next = ((mx.first['m'] as num?)?.toInt() ?? 0) + 1;
      for (var r = 1; r < rows.length; r++) {
        final row = rows[r];
        String cell(String f) {
          final i = header.indexOf(f);
          return (i < 0 || i >= row.length) ? '' : row[i].trim();
        }

        final name = cell('name');
        final code = cell('code');
        final unit = cell('unit');
        final minTxt = cell('min_stock');
        final priceTxt = cell('price');
        final minStock = _num(minTxt);
        final price = _num(priceTxt);
        if (name.isEmpty ||
            (minTxt.isNotEmpty && minStock == null) ||
            (priceTxt.isNotEmpty && price == null) ||
            (minStock != null && minStock < 0) ||
            (price != null && price < 0)) {
          res.errors++;
          continue;
        }
        final ex = code.isNotEmpty
            ? await tx.query('medical', where: 'code = ?', whereArgs: [code])
            : await tx.query('medical', where: 'lower(name) = lower(?)', whereArgs: [name]);
        if (ex.isEmpty) {
          final newCode = code.isNotEmpty ? code : 'MED-${(next++).toString().padLeft(3, '0')}';
          await tx.insert('medical', {
            'code': newCode,
            'name': name,
            'unit': unit.isEmpty ? null : unit,
            'stock': 0.0,
            'min_stock': minStock ?? 0.0,
            'price': price ?? 0.0,
          });
          res.imported++;
        } else {
          await tx.update(
            'medical',
            {
              'name': name,
              if (unit.isNotEmpty) 'unit': unit,
              if (minStock != null) 'min_stock': minStock,
              if (price != null) 'price': price,
            },
            where: 'id = ?',
            whereArgs: [ex.first['id']],
          );
          res.updated++;
        }
      }
    });
    await Db.logAudit(user, 'update', 'medical', null, 'csv import: +${res.imported} ~${res.updated}');
    return res;
  }

  static Future<String> writeTemplate({required bool exams}) async {
    final dir = await subDir('Exports');
    final file = File(p.join(dir.path, exams ? 'modele_import_analyses.csv' : 'modele_import_medicaments.csv'));
    await file.writeAsString(
      exams
          ? '\uFEFFname;price;reference_range\nGlycémie à jeun;150;0.70 - 1.10 g/L\n'
          : '\uFEFFcode;name;unit;min_stock;price\nMED-900;Paracétamol 1 g;comprimé;100;8\n',
      flush: true,
    );
    try {
      await openPath(file.path);
    } catch (_) {}
    return file.path;
  }
}
