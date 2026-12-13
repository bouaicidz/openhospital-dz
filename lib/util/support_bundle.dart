import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../db/db.dart';
import 'app_log.dart';
import 'files.dart';
import 'ts.dart';
import 'version.dart';

/// One JSON file for remote support: versions, row counts per table, integrity check,
/// log tail, device info. It contains no patient data.
class SupportBundle {
  static const _tables = [
    'patient', 'opd', 'admission', 'lab', 'vital', 'appointment', 'ticket', 'bill',
    'bill_item', 'payment', 'medical', 'batch', 'movement', 'rx_item', 'exam', 'ward',
    'user', 'audit',
  ];

  static Future<String> export() async {
    final counts = <String, int>{};
    for (final t in _tables) {
      try {
        counts[t] = ((await Db.db.rawQuery('SELECT COUNT(*) FROM $t')).first.values.first as num).toInt();
      } catch (_) {
        counts[t] = -1;
      }
    }
    Object? quick;
    try {
      quick = (await Db.db.rawQuery('PRAGMA quick_check')).first.values.first;
    } catch (e) {
      quick = 'error';
    }
    final info = <String, Object?>{
      'app_version': appVersion,
      'build': appBuild,
      'schema_version': Db.schemaVersion,
      'generated_utc': nowUtc(),
      'os': Platform.operatingSystem,
      'os_version': Platform.operatingSystemVersion,
      'dart': Platform.version.split(' ').first,
      'db_size_kb': (File(Db.path).lengthSync() / 1024).round(),
      'quick_check': quick,
      'audit_failures': Db.auditFailures,
      'row_counts': counts,
      'log_tail': await AppLog.tail(500),
    };
    final dir = await subDir('Exports');
    final file = File(p.join(dir.path, 'support_${Db.stamp()}.json'));
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(info), flush: true);
    return file.path;
  }
}
