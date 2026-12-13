
Télécharger migration_v7_to_v8_test.dart
// Migration test: schema v7 -> v8 (the hardening release, 3.0.0+30).
//
// Run:  flutter test test/migration_v7_to_v8_test.dart
//
// Each test copies a real v7 database from test/fixtures, opens it with the
// application's own upgrade code (Db.upgradeForTest -> Db._upgrade) and checks
// what a clinic sees the first morning after updating: no lost rows, legal
// invoice numbers, payments consistent with the invoice, and every rule that
// the release promises enforced by the database itself.
//
// Requires one small addition to lib/db/db.dart:
//
//   /// Upgrade hook used by test/migration_v7_to_v8_test.dart only.
//   static Future<void> upgradeForTest(Database d, int from) => _upgrade(d, from, _version);
//
// Keeping it public (and not @visibleForTesting) avoids importing foundation.dart
// just for an annotation.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:openhospital_dz/db/db.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// First column of the first row as an int (no dependency on the Sqflite helper).
int? _int(Object? rows) {
  final list = rows as List;
  if (list.isEmpty) return null;
  return ((list.first as Map).values.first as num?)?.toInt();
}

const _tables = [
  'patient', 'bill', 'payment', 'bill_item', 'lab', 'movement', 'batch', 'audit', 'user',
];

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  Future<Database> upgraded(String fixture) async {
    final dir = Directory.systemTemp.createTempSync('ohdz_migration_');
    final path = p.join(dir.path, 'openhospital_dz.db');
    File(p.join('test', 'fixtures', fixture)).copySync(path);
    return databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 8,
        onConfigure: (d) async {
          await d.execute('PRAGMA foreign_keys = ON');
          await d.rawQuery('PRAGMA journal_mode = WAL');
        },
        onUpgrade: (d, from, to) => Db.upgradeForTest(d, from),
      ),
    );
  }

  Future<int> count(Database db, String table) async =>
      _int(await db.rawQuery('SELECT COUNT(*) FROM $table')) ?? -1;

  Future<void> expectAbort(Database db, String sql,
      {List<Object?> args = const [], String? code}) async {
    Object? error;
    try {
      await db.execute(sql, args);
    } catch (e) {
      error = e;
    }
    expect(error, isNotNull, reason: 'the database accepted: $sql');
    if (code != null) {
      expect('$error', contains('ohdz:$code'), reason: sql);
    }
  }

  group('v7 -> v8 on a clean database', () {
    late Database db;
    late Map<String, int> before;
    late int expectedBackfill;

    setUpAll(() async {
      // counts of the fixture as shipped (v7 state)
      final tmp = Directory.systemTemp.createTempSync('ohdz_v7_');
      final path = p.join(tmp.path, 'v7.db');
      File(p.join('test', 'fixtures', 'v7.db')).copySync(path);
      final v7 = await databaseFactory.openDatabase(path,
          options: OpenDatabaseOptions(readOnly: true));
      before = {for (final t in _tables) t: _int(await v7.rawQuery('SELECT COUNT(*) FROM $t'))!};
      expectedBackfill = _int(await v7.rawQuery(
          'SELECT COUNT(*) FROM bill b WHERE b.paid_amount > 0 '
          'AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.bill_id = b.id)'))!;
      await v7.close();
      db = await upgraded('v7.db');
    });

    test('the schema reached version 8 and the new columns exist', () async {
      final v = await db.rawQuery('PRAGMA user_version');
      expect(v.first.values.first, 8);
      final billCols = (await db.rawQuery('PRAGMA table_info(bill)'))
          .map((r) => r['name']).toSet();
      expect(billCols.containsAll({'inv_no', 'cancelled', 'cancel_reason'}), isTrue);
      final userCols = (await db.rawQuery('PRAGMA table_info(user)'))
          .map((r) => r['name']).toSet();
      expect(userCols.containsAll({'must_change', 'failed_attempts', 'locked_until'}), isTrue);
      final auditCols = (await db.rawQuery('PRAGMA table_info(audit)'))
          .map((r) => r['name']).toSet();
      expect(auditCols.containsAll({'old_json', 'new_json', 'prev_hash', 'hash'}), isTrue);
    });

    test('no row is lost, and only invoices missing a payment get one', () async {
      for (final t in _tables) {
        final want = before[t]! + (t == 'payment' ? expectedBackfill : 0);
        expect(await count(db, t), want, reason: 'table $t');
      }
      expect(await count(db, 'payment'), before['payment']! + expectedBackfill);
    });

    test('every invoice got a gap-free legal number per year', () async {
      final rows = await db.query('bill', columns: ['id', 'date', 'inv_no'],
          orderBy: 'date, id');
      final perYear = <String, int>{};
      for (final r in rows) {
        final year = '${r['date']}'.substring(0, 4);
        perYear[year] = (perYear[year] ?? 0) + 1;
        expect('${r['inv_no']}', 'F-$year-${perYear[year]!.toString().padLeft(6, '0')}');
      }
      final numbered = {
        for (final r in await db.query('numbering'))
          '${r['year']}': (r['last'] as num).toInt(),
      };
      perYear.forEach((year, n) => expect(numbered[year], n, reason: 'numbering $year'));
    });

    test('paid_amount and paid are derived from the payment rows', () async {
      final bad = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM bill WHERE ABS(paid_amount - '
          '(SELECT COALESCE(SUM(amount), 0) FROM payment WHERE bill_id = bill.id)) > 0.005');
      expect(_int(bad), 0);
      final flags = await db.rawQuery(
          "SELECT COUNT(*) AS c FROM bill WHERE paid <> CASE WHEN amount > 0 "
          'AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END');
      expect(_int(flags), 0);
      expect(await count(db, 'payment'), before['payment']! + expectedBackfill);
    });

    test('patient names are normalised for duplicate detection', () async {
      final missing = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM patient WHERE last_name_norm IS NULL '
          'OR first_name_norm IS NULL');
      expect(_int(missing), 0);
      final arabic = await db.query('patient', columns: ['last_name_norm'], where: 'id = 2');
      expect(arabic.first['last_name_norm'], 'زروقي');
      final accented = await db.query('patient', columns: ['last_name_norm'], where: 'id = 1');
      expect(accented.first['last_name_norm'], 'benali');
    });

    test('the same person cannot be registered twice', () async {
      await expectAbort(db,
          "INSERT INTO patient(first_name,last_name,birth_date,sex,last_name_norm,first_name_norm) "
          "VALUES ('Abdelkader','Benali','1985-03-14','M','benali','abdelkader')",
          code: 'UNIQUE');
      // a patient without a birth date is outside the unique index
      await db.insert('patient', {'first_name': 'Sans', 'last_name': 'Date', 'sex': 'M'});
    });

    test('payments: never above the invoice, never on a cancelled one', () async {
      await expectAbort(db,
          'INSERT INTO payment(bill_id,date,amount) VALUES (4,?,?)',
          args: ['2026-12-11', 12001.0], code: 'overpaid');
      await db.update('bill', {'cancelled': 1, 'cancel_reason': 'test'},
          where: 'id = ?', whereArgs: [4]);
      await expectAbort(db,
          'INSERT INTO payment(bill_id,date,amount) VALUES (4,?,?)',
          args: ['2026-12-11', 10.0], code: 'bill_cancelled');
    });

    test('invoices: amount locked after a payment, issued invoices not deleted', () async {
      await expectAbort(db, 'UPDATE bill SET amount = 999 WHERE id = 1', code: 'bill_locked');
      await expectAbort(db, 'DELETE FROM bill WHERE id = 5', code: 'bill_no_delete');
      await expectAbort(db, 'UPDATE bill SET cancelled = 1 WHERE id = 2',
          code: 'cancel_refund_first');
    });

    test('amounts, quantities and dates are guarded', () async {
      await expectAbort(db,
          "INSERT INTO bill(patient_id,date,description,amount) VALUES (1,'2026-12-11','x',-5)",
          code: 'invalid_number');
      await expectAbort(db,
          "INSERT INTO bill_item(bill_id,description,qty,unit_price) VALUES (5,'x',0,10)",
          code: 'invalid_number');
      await expectAbort(db,
          "INSERT INTO opd(patient_id,date) VALUES (1,'21/05/1990')", code: 'invalid_date');
      await expectAbort(db,
          "INSERT INTO movement(medical_id,date,type,quantity) VALUES (1,'2026-12-11','out',-2)",
          code: 'invalid_number');
      await expectAbort(db,
          "INSERT INTO batch(medical_id,lot_no,qty) VALUES (1,'X',-1)",
          code: 'insufficient_stock');
    });

    test('medical.stock follows the lots after the migration', () async {
      await db.insert('batch', {'medical_id': 2, 'lot_no': 'L9', 'expiry': '2029-01-01', 'qty': 10});
      final stock = await db.query('medical', columns: ['stock'], where: 'id = ?', whereArgs: [2]);
      expect((stock.first['stock'] as num).toDouble(), 310.0);
      final sum = await db.rawQuery(
          'SELECT SUM(qty) AS s FROM batch WHERE medical_id = 2');
      expect((sum.first['s'] as num).toDouble(), 310.0);
    });

    test('legacy audit rows survive and stay outside the hash chain', () async {
      final legacy = await db.rawQuery('SELECT * FROM audit WHERE hash IS NULL');
      expect(legacy.length, 2);
      expect(legacy.first['old_json'], isNull);
    });

    test('a new invoice continues the sequence', () async {
      final no = await db.transaction((tx) => Db.nextInvoiceNo(tx, '2026-12-11'));
      expect(no, 'F-2026-000005');
      final again = await db.transaction((tx) => Db.nextInvoiceNo(tx, '2026-12-11'));
      expect(again, 'F-2026-000006');
    });

    test('reopening does not migrate twice', () async {
      final path = db.path;
      await db.close();
      db = await databaseFactory.openDatabase(path,
          options: OpenDatabaseOptions(
              version: 8, onUpgrade: (d, from, to) => Db.upgradeForTest(d, from)));
      expect(await count(db, 'patient'), before['patient']);
      expect(await count(db, 'bill'), before['bill']);
    });
  });

  group('v7 -> v8 where the data already contains duplicates', () {
    late Database db;

    setUpAll(() async {
      db = await upgraded('v7_duplicates.db');
    });

    test('the update does not block on the unique index', () async {
      final v = await db.rawQuery('PRAGMA user_version');
      expect(v.first.values.first, 8);
      final indexes = (await db.rawQuery(
              "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='patient'"))
          .map((r) => '${r['name']}')
          .toSet();
      expect(indexes.contains('uq_patient_identity'), isFalse);
      expect(indexes.contains('idx_patient_identity'), isTrue);
    });

    test('both files of the same person are kept, not merged or dropped', () async {
      final rows = await db.query('patient',
          where: 'last_name_norm = ? AND first_name_norm = ? AND birth_date = ?',
          whereArgs: ['benali', 'abdelkader', '1985-03-14']);
      expect(rows.length, 2);
    });
  });
}