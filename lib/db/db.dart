import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../state/guard.dart';
import '../util/app_log.dart';
import '../util/name_norm.dart';
import '../util/password.dart';
import '../util/ts.dart';

export '../util/password.dart'
    show hashPassword, verifyPassword, legacyHash, isLegacyHash, passwordProblem;

/// The 58 Algerian wilayas, stored as "NN - Name".
const List<String> wilayas = [
  '01 - Adrar', '02 - Chlef', '03 - Laghouat', '04 - Oum El Bouaghi',
  '05 - Batna', '06 - Béjaïa', '07 - Biskra', '08 - Béchar', '09 - Blida',
  '10 - Bouira', '11 - Tamanrasset', '12 - Tébessa', '13 - Tlemcen',
  '14 - Tiaret', '15 - Tizi Ouzou', '16 - Alger', '17 - Djelfa', '18 - Jijel',
  '19 - Sétif', '20 - Saïda', '21 - Skikda', '22 - Sidi Bel Abbès',
  '23 - Annaba', '24 - Guelma', '25 - Constantine', '26 - Médéa',
  '27 - Mostaganem', "28 - M'Sila", '29 - Mascara', '30 - Ouargla',
  '31 - Oran', '32 - El Bayadh', '33 - Illizi', '34 - Bordj Bou Arréridj',
  '35 - Boumerdès', '36 - El Tarf', '37 - Tindouf', '38 - Tissemsilt',
  '39 - El Oued', '40 - Khenchela', '41 - Souk Ahras', '42 - Tipaza',
  '43 - Mila', '44 - Aïn Defla', '45 - Naâma', '46 - Aïn Témouchent',
  '47 - Ghardaïa', '48 - Relizane', '49 - Timimoun',
  '50 - Bordj Badji Mokhtar', '51 - Ouled Djellal', '52 - Béni Abbès',
  '53 - In Salah', '54 - In Guezzam', '55 - Touggourt', '56 - Djanet',
  "57 - El M'Ghair", '58 - El Meniaa',
];

class Db {
  static const int _version = 8;
  static late Database db;
  static late String path;
  static int get schemaVersion => _version;

  static Future<void> open() async {
    final dir = await getApplicationSupportDirectory();
    await Directory(dir.path).create(recursive: true);
    path = p.join(dir.path, 'openhospital_dz.db');
    // Safety copy of the file as it was before this start (a schema upgrade may run below).
    await _preOpenCopy();
    db = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: _version,
        onConfigure: (d) async {
          await d.execute('PRAGMA foreign_keys = ON');
          await d.rawQuery('PRAGMA journal_mode = WAL');
          await d.execute('PRAGMA synchronous = NORMAL');
          await d.execute('PRAGMA busy_timeout = 5000');
        },
        onCreate: _create,
        onUpgrade: _upgrade,
      ),
    );
    await reconcileStock();
  }

  // ---------------------------------------------------------------- settings
  static Future<String> getSetting(String k, [String def = '']) async {
    final r = await db.query('setting', where: 'k = ?', whereArgs: [k]);
    if (r.isEmpty) return def;
    return (r.first['v'] as String?) ?? def;
  }

  static Future<void> setSetting(String k, String v) async {
    await db.insert('setting', {'k': k, 'v': v},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ------------------------------------------------------- folders / backups
  /// Documents/OpenHospitalDZ
  static Future<String> docsDir() async {
    final d = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(d.path, 'OpenHospitalDZ'));
    await dir.create(recursive: true);
    return dir.path;
  }

  static Future<Directory> backupDir() async {
    final dir = Directory(p.join(await docsDir(), 'Backups'));
    await dir.create(recursive: true);
    return dir;
  }

  static String stamp() {
    final n = DateTime.now();
    String t(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${t(n.month)}${t(n.day)}_${t(n.hour)}${t(n.minute)}${t(n.second)}';
  }

  // ------------------------------------------------------------------ backups
  /// Keeps the 5 newest copies (main file + WAL side files) taken before each start.
  static Future<void> _preOpenCopy() async {
    try {
      if (!File(path).existsSync()) return;
      final b = await backupDir();
      final base = p.join(b.path, 'pre_open_${stamp()}.db');
      await File(path).copy(base);
      for (final ext in ['-wal', '-shm']) {
        final side = File('$path$ext');
        if (side.existsSync()) await side.copy('$base$ext');
      }
      final olds = b
          .listSync()
          .whereType<File>()
          .where((f) {
            final n = p.basename(f.path);
            return n.startsWith('pre_open_') && n.endsWith('.db');
          })
          .toList()
        ..sort((a, c) => c.path.compareTo(a.path));
      for (final f in olds.skip(5)) {
        for (final ext in ['', '-wal', '-shm']) {
          final x = File('${f.path}$ext');
          if (x.existsSync()) await x.delete();
        }
      }
    } catch (e, st) {
      AppLog.error('db.preOpenCopy', e, st);
    }
  }

  /// Opens [file] read-only and runs PRAGMA integrity_check; throws StateError(failKey).
  static Future<void> _verifyFile(String file, String failKey) async {
    Database? t;
    try {
      t = await databaseFactory.openDatabase(file,
          options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      final ic = await t.rawQuery('PRAGMA integrity_check');
      if (ic.isEmpty || ic.first.values.first != 'ok') throw StateError(failKey);
    } on DatabaseException {
      throw StateError(failKey);
    } finally {
      await t?.close();
    }
  }

  static Future<void> _recordBackup({required bool ok, String? error}) async {
    try {
      if (ok) {
        await setSetting('backup_last_ok', nowUtc());
      } else {
        await setSetting('backup_last_error', '${nowUtc()} ${error ?? ''}'.split('\n').first);
      }
    } catch (_) {}
  }

  /// Whole days since the last verified backup (null = never).
  static Future<int?> backupAgeDays() async {
    final t = parseTs(await getSetting('backup_last_ok'));
    return t == null ? null : DateTime.now().difference(t).inDays;
  }

  /// Consistent snapshot of the live database (VACUUM INTO), verified before it counts.
  static Future<String> backup({String prefix = 'backup'}) async {
    final dir = await backupDir();
    final file = p.join(dir.path, '${prefix}_${stamp()}.db');
    try {
      try {
        await db.execute("VACUUM INTO '${file.replaceAll("'", "''")}'");
      } catch (_) {
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
        await File(path).copy(file);
      }
      await _verifyFile(file, 'backup_failed');
    } catch (e, st) {
      try {
        File(file).deleteSync();
      } catch (_) {}
      AppLog.error('backup', e, st);
      await _recordBackup(ok: false, error: '$e');
      rethrow;
    }
    await _recordBackup(ok: true);
    if (prefix == 'auto' || prefix == 'backup') await _mirror(file, prefix);
    return file;
  }

  /// Copy to the second location chosen in Settings (USB drive, network folder), keep 30.
  static Future<void> _mirror(String file, String prefix) async {
    final dirPath = (await getSetting('backup_extra_dir')).trim();
    if (dirPath.isEmpty) return;
    try {
      final d = Directory(dirPath);
      await d.create(recursive: true);
      await File(file).copy(p.join(d.path, p.basename(file)));
      final mine = d
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).startsWith('${prefix}_') && f.path.endsWith('.db'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final f in mine.take(mine.length > 30 ? mine.length - 30 : 0)) {
        await f.delete();
      }
      await setSetting('backup_extra_status', 'ok ${nowUtc()}');
    } catch (e, st) {
      AppLog.error('backup.mirror', e, st);
      await setSetting('backup_extra_status', 'error ${nowUtc()} ${e.toString().split('\n').first}');
    }
  }

  /// One automatic backup per 24 h, keeping the 14 newest.
  static Future<void> autoBackup() async {
    final dir = await backupDir();
    List<File> autos() => dir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('auto_'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    var list = autos();
    final recent = list.isNotEmpty &&
        DateTime.now().difference(list.last.lastModifiedSync()) < const Duration(hours: 24);
    if (!recent) {
      await backup(prefix: 'auto');
      list = autos();
    }
    for (final f in list.take(list.length > 14 ? list.length - 14 : 0)) {
      await f.delete();
    }
  }

  /// Replaces the live database with [source], atomically: the backup is first
  /// rebuilt into a temporary file (VACUUM INTO, so WAL content is included), checked,
  /// and only then moved over the live file. Admin only.
  /// Throws StateError('restore_failed') when the file is not a usable backup.
  static Future<void> restore(String source) async {
    Guard.require(const <String>[]);
    final src = source.trim().replaceAll('"', '');
    if (src.isEmpty ||
        !File(src).existsSync() ||
        p.equals(p.canonicalize(src), p.canonicalize(path))) {
      throw StateError('restore_failed');
    }
    final tmp = '$path.restore.tmp';
    if (File(tmp).existsSync()) File(tmp).deleteSync();
    Database? s;
    try {
      s = await databaseFactory.openDatabase(src,
          options: OpenDatabaseOptions(readOnly: true, singleInstance: false));
      final ver =
          ((await s.rawQuery('PRAGMA user_version')).first.values.first as num).toInt();
      final tables = await s.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('patient','user','setting','ward')");
      if (ver < 1 || ver > _version || tables.length < 4) throw StateError('restore_failed');
      await s.execute("VACUUM INTO '${tmp.replaceAll("'", "''")}'");
    } on DatabaseException {
      throw StateError('restore_failed');
    } finally {
      await s?.close();
    }
    try {
      await _verifyFile(tmp, 'restore_failed');
    } catch (_) {
      if (File(tmp).existsSync()) File(tmp).deleteSync();
      rethrow;
    }
    await backup(prefix: 'before_restore');
    await db.close();
    try {
      for (final ext in ['-wal', '-shm']) {
        final side = File('$path$ext');
        if (side.existsSync()) side.deleteSync();
      }
      await File(tmp).rename(path);
    } finally {
      await open(); // reopens (and upgrades an older backup if needed)
    }
  }

  // ------------------------------------------------------- integrity helpers
  /// medical.stock must equal the sum of its lots; differences are logged and repaired.
  static Future<void> reconcileStock() async {
    try {
      const sumSql = '(SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = medical.id)';
      final bad = await db.rawQuery(
          'SELECT id, stock, $sumSql AS s FROM medical WHERE ABS(stock - $sumSql) > 0.000001');
      for (final r in bad) {
        AppLog.warn('stock.reconcile', 'medical ${r['id']}: stock ${r['stock']} -> ${r['s']}');
      }
      if (bad.isNotEmpty) {
        await db.rawUpdate('UPDATE medical SET stock = $sumSql WHERE ABS(stock - $sumSql) > 0.000001');
      }
    } catch (e, st) {
      AppLog.error('stock.reconcile', e, st);
    }
  }

  /// Gap-free invoice numbers per year ("F-2026-000123"), drawn inside the caller's transaction.
  static Future<String> nextInvoiceNo(DatabaseExecutor tx, String date) async {
    final year = (date.length >= 4 ? int.tryParse(date.substring(0, 4)) : null) ?? DateTime.now().year;
    await tx.rawInsert(
        "INSERT OR IGNORE INTO numbering (kind, year, last) VALUES ('invoice', ?, 0)", [year]);
    await tx.rawUpdate(
        "UPDATE numbering SET last = last + 1 WHERE kind = 'invoice' AND year = ?", [year]);
    final r = await tx.rawQuery(
        "SELECT last FROM numbering WHERE kind = 'invoice' AND year = ?", [year]);
    final n = (r.first['last'] as num).toInt();
    return 'F-$year-${n.toString().padLeft(6, '0')}';
  }

  // ------------------------------------------------------------ create/upgrade
  static Future<void> _create(Database d, int version) async {
    const ddl = <String>[
      'CREATE TABLE setting (k TEXT PRIMARY KEY, v TEXT)',
      '''CREATE TABLE user (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL,
        full_name TEXT NOT NULL,
        role TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1)''',
      '''CREATE TABLE patient (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        first_name TEXT NOT NULL,
        last_name TEXT NOT NULL,
        birth_date TEXT,
        sex TEXT NOT NULL,
        phone TEXT,
        address TEXT,
        wilaya TEXT,
        blood_group TEXT,
        notes TEXT,
        created_at TEXT DEFAULT CURRENT_TIMESTAMP,
        insurance_no TEXT,
        allergies TEXT,
        chronic TEXT)''',
      '''CREATE TABLE ward (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        beds INTEGER NOT NULL DEFAULT 0,
        ward_type TEXT)''',
      '''CREATE TABLE opd (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        complaint TEXT,
        diagnosis TEXT,
        treatment TEXT,
        doctor TEXT)''',
      '''CREATE TABLE admission (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        ward_id INTEGER NOT NULL REFERENCES ward(id),
        admit_date TEXT NOT NULL,
        discharge_date TEXT,
        diagnosis TEXT,
        status TEXT NOT NULL DEFAULT 'admitted',
        notes TEXT)''',
      '''CREATE TABLE exam (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        price REAL NOT NULL DEFAULT 0,
        reference_range TEXT)''',
      '''CREATE TABLE lab (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        exam_id INTEGER NOT NULL REFERENCES exam(id),
        date TEXT NOT NULL,
        result TEXT,
        status TEXT NOT NULL DEFAULT 'pending')''',
      '''CREATE TABLE medical (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        unit TEXT,
        stock REAL NOT NULL DEFAULT 0,
        min_stock REAL NOT NULL DEFAULT 0,
        price REAL NOT NULL DEFAULT 0)''',
      '''CREATE TABLE movement (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        date TEXT NOT NULL,
        type TEXT NOT NULL,
        quantity REAL NOT NULL,
        notes TEXT,
        lot_no TEXT,
        expiry TEXT,
        batch_id INTEGER)''',
      '''CREATE TABLE bill (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        description TEXT NOT NULL,
        amount REAL NOT NULL,
        paid INTEGER NOT NULL DEFAULT 0,
        paid_amount REAL NOT NULL DEFAULT 0)''',
      'CREATE INDEX idx_patient_name ON patient(last_name, first_name)',
      'CREATE INDEX idx_opd_date ON opd(date)',
      'CREATE INDEX idx_adm_status ON admission(status, ward_id)',
      'CREATE INDEX idx_bill_paid ON bill(paid)',
    ];
    final b = d.batch();
    for (final s in ddl) {
      b.execute(s);
    }
    for (final s in _v3Tables) {
      b.execute(s);
    }
    for (final s in _v5Tables) {
      b.execute(s);
    }
    for (final s in _v6Tables) {
      b.execute(s);
    }
    for (final s in _v7Tables) {
      b.execute(s);
    }
    for (final s in _v8Alter) {
      b.execute(s);
    }
    b.insert('user', {
      'username': 'admin',
      'password_hash': hashPassword('admin123'),
      'full_name': 'Administrateur',
      'role': 'admin',
      'active': 1,
      'must_change': 1, // the default account must choose its own password at first sign-in
    });
    _seedBase(b);
    _seedExtra(b);
    // Starting stock of the seeded medicines becomes one lot each.
    b.execute("INSERT INTO batch (medical_id, lot_no, expiry, qty) "
        "SELECT id, 'INITIAL', NULL, stock FROM medical WHERE stock > 0");
    b.execute(_patientUniqueIdx);
    for (final s in _v8Triggers()) {
      b.execute(s);
    }
    await b.commit(noResult: true);
  }

  static Future<void> _upgrade(Database d, int from, int to) async {
    if (from < 2) {
      await d.execute('ALTER TABLE patient ADD COLUMN insurance_no TEXT');
      final b = d.batch();
      _seedExtra(b);
      await b.commit(noResult: true);
    }
    if (from < 3) {
      await d.execute('ALTER TABLE patient ADD COLUMN allergies TEXT');
      await d.execute('ALTER TABLE patient ADD COLUMN chronic TEXT');
      for (final s in _v3Tables) {
        await d.execute(s);
      }
    }
    if (from < 4) {
      await d.execute('ALTER TABLE bill ADD COLUMN paid_amount REAL NOT NULL DEFAULT 0');
      await d.execute('UPDATE bill SET paid_amount = amount WHERE paid = 1');
    }
    if (from < 5) {
      await d.execute('ALTER TABLE movement ADD COLUMN lot_no TEXT');
      await d.execute('ALTER TABLE movement ADD COLUMN expiry TEXT');
      await d.execute('ALTER TABLE movement ADD COLUMN batch_id INTEGER');
      for (final s in _v5Tables) {
        await d.execute(s);
      }
      // Existing stock becomes one lot per medicine (no expiry known).
      await d.execute("INSERT INTO batch (medical_id, lot_no, expiry, qty) "
          "SELECT id, 'INITIAL', NULL, stock FROM medical WHERE stock > 0");
    }
    if (from < 6) {
      for (final s in _v6Tables) {
        await d.execute(s);
      }
    }
    if (from < 7) {
      for (final s in _v7Tables) {
        await d.execute(s);
      }
      // Payments already recorded become cash payments dated like their invoice.
      await d.execute("INSERT INTO payment (bill_id, date, amount, method, username, created_at) "
          "SELECT id, date, paid_amount, 'cash', NULL, NULL FROM bill WHERE paid_amount > 0");
    }
    if (from < 8) await _migrateV8(d);
  }

  static const String _patientUniqueIdx =
      'CREATE UNIQUE INDEX uq_patient_identity ON patient(last_name_norm, first_name_norm, birth_date) '
      'WHERE birth_date IS NOT NULL AND last_name_norm IS NOT NULL';

  /// Version 8 (hardening): account lockout, normalised patient names, legal invoice
  /// numbers, invoice cancellation, audit hash chain, extra indexes.
  static const List<String> _v8Alter = [
    'ALTER TABLE user ADD COLUMN must_change INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE user ADD COLUMN failed_attempts INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE user ADD COLUMN locked_until TEXT',
    'ALTER TABLE patient ADD COLUMN last_name_norm TEXT',
    'ALTER TABLE patient ADD COLUMN first_name_norm TEXT',
    'ALTER TABLE bill ADD COLUMN inv_no TEXT',
    'ALTER TABLE bill ADD COLUMN cancelled INTEGER NOT NULL DEFAULT 0',
    'ALTER TABLE bill ADD COLUMN cancel_reason TEXT',
    'ALTER TABLE audit ADD COLUMN old_json TEXT',
    'ALTER TABLE audit ADD COLUMN new_json TEXT',
    'ALTER TABLE audit ADD COLUMN prev_hash TEXT',
    'ALTER TABLE audit ADD COLUMN hash TEXT',
    'CREATE TABLE numbering (kind TEXT NOT NULL, year INTEGER NOT NULL, last INTEGER NOT NULL DEFAULT 0, PRIMARY KEY (kind, year))',
    'CREATE UNIQUE INDEX uq_bill_invno ON bill(inv_no) WHERE inv_no IS NOT NULL',
    'CREATE INDEX IF NOT EXISTS idx_lab_patient ON lab(patient_id, date)',
    'CREATE INDEX IF NOT EXISTS idx_adm_patient ON admission(patient_id)',
    'CREATE INDEX IF NOT EXISTS idx_opd_patient ON opd(patient_id, date)',
    'CREATE INDEX IF NOT EXISTS idx_appt_patient ON appointment(patient_id)',
    'CREATE INDEX IF NOT EXISTS idx_ticket_patient ON ticket(patient_id)',
    'CREATE INDEX IF NOT EXISTS idx_bill_patient ON bill(patient_id)',
    'CREATE INDEX IF NOT EXISTS idx_rx_med ON rx_item(medical_id)',
    'CREATE INDEX IF NOT EXISTS idx_move_med ON movement(medical_id, date)',
    'CREATE INDEX IF NOT EXISTS idx_audit_entity ON audit(entity, record_id)',
    'CREATE INDEX IF NOT EXISTS idx_audit_ts ON audit(ts)',
  ];

  /// Rules that must hold whatever code (or SQL tool) writes to the database.
  /// Errors are raised as "ohdz:<translation key>" (see dbErrorKey).
  static List<String> _v8Triggers() {
    String abort(String key) => "BEGIN SELECT RAISE(ABORT, 'ohdz:$key'); END";
    const paidOf = '(SELECT COALESCE(SUM(amount), 0) FROM payment WHERE bill_id = ';
    final t = <String>[
      // ---- payments: never on a cancelled invoice, never above the invoice, never below zero
      'CREATE TRIGGER trg_payment_cancelled BEFORE INSERT ON payment '
          'WHEN (SELECT cancelled FROM bill WHERE id = NEW.bill_id) = 1 ${abort('bill_cancelled')}',
      'CREATE TRIGGER trg_payment_over BEFORE INSERT ON payment '
          'WHEN $paidOf NEW.bill_id) + NEW.amount > (SELECT amount FROM bill WHERE id = NEW.bill_id) + 0.005 '
          '${abort('overpaid')}',
      'CREATE TRIGGER trg_payment_neg BEFORE INSERT ON payment '
          'WHEN $paidOf NEW.bill_id) + NEW.amount < -0.005 ${abort('invalid_number')}',
      // ---- bill.paid_amount / paid are derived from the payments
      'CREATE TRIGGER trg_payment_ai AFTER INSERT ON payment BEGIN '
          'UPDATE bill SET paid_amount = ROUND($paidOf NEW.bill_id), 2) WHERE id = NEW.bill_id; '
          'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = NEW.bill_id; END',
      'CREATE TRIGGER trg_payment_au AFTER UPDATE ON payment BEGIN '
          'UPDATE bill SET paid_amount = ROUND($paidOf OLD.bill_id), 2) WHERE id = OLD.bill_id; '
          'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = OLD.bill_id; '
          'UPDATE bill SET paid_amount = ROUND($paidOf NEW.bill_id), 2) WHERE id = NEW.bill_id; '
          'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = NEW.bill_id; END',
      'CREATE TRIGGER trg_payment_ad AFTER DELETE ON payment BEGIN '
          'UPDATE bill SET paid_amount = ROUND($paidOf OLD.bill_id), 2) WHERE id = OLD.bill_id; '
          'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = OLD.bill_id; END',
      // ---- invoices: locked after the first payment, cancelled instead of deleted
      'CREATE TRIGGER trg_bill_lock BEFORE UPDATE OF amount ON bill '
          'WHEN NEW.amount <> OLD.amount AND (SELECT COUNT(*) FROM payment WHERE bill_id = OLD.id) > 0 '
          '${abort('bill_locked')}',
      'CREATE TRIGGER trg_bill_cancel BEFORE UPDATE OF cancelled ON bill '
          'WHEN NEW.cancelled = 1 AND OLD.cancelled = 0 AND OLD.paid_amount > 0.005 '
          '${abort('cancel_refund_first')}',
      'CREATE TRIGGER trg_bill_nodelete BEFORE DELETE ON bill WHEN OLD.inv_no IS NOT NULL ${abort('bill_no_delete')}',
      'CREATE TRIGGER trg_bill_amount_i BEFORE INSERT ON bill WHEN NEW.amount < 0 ${abort('invalid_number')}',
      'CREATE TRIGGER trg_bill_amount_u BEFORE UPDATE OF amount ON bill WHEN NEW.amount < 0 ${abort('invalid_number')}',
      'CREATE TRIGGER trg_item_i BEFORE INSERT ON bill_item WHEN NEW.qty <= 0 OR NEW.unit_price < 0 ${abort('invalid_number')}',
      // ---- stock: quantities are positive, lots never go negative, medical.stock follows the lots
      'CREATE TRIGGER trg_move_i BEFORE INSERT ON movement WHEN NEW.quantity <= 0 ${abort('invalid_number')}',
      'CREATE TRIGGER trg_move_u BEFORE UPDATE OF quantity ON movement WHEN NEW.quantity <= 0 ${abort('invalid_number')}',
      'CREATE TRIGGER trg_rx_i BEFORE INSERT ON rx_item WHEN NEW.quantity <= 0 ${abort('invalid_number')}',
      'CREATE TRIGGER trg_batch_i BEFORE INSERT ON batch WHEN NEW.qty < -0.000001 ${abort('insufficient_stock')}',
      'CREATE TRIGGER trg_batch_u BEFORE UPDATE OF qty ON batch WHEN NEW.qty < -0.000001 ${abort('insufficient_stock')}',
      'CREATE TRIGGER trg_batch_stock_ai AFTER INSERT ON batch BEGIN '
          'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = NEW.medical_id) WHERE id = NEW.medical_id; END',
      'CREATE TRIGGER trg_batch_stock_au AFTER UPDATE OF qty, medical_id ON batch BEGIN '
          'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = NEW.medical_id) WHERE id = NEW.medical_id; '
          'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = OLD.medical_id) WHERE id = OLD.medical_id; END',
      'CREATE TRIGGER trg_batch_stock_ad AFTER DELETE ON batch BEGIN '
          'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = OLD.medical_id) WHERE id = OLD.medical_id; END',
    ];
    // ---- dates are always yyyy-MM-dd
    const dateCols = {
      'bill': 'date', 'payment': 'date', 'appointment': 'date', 'opd': 'date', 'lab': 'date',
      'vital': 'date', 'movement': 'date', 'ticket': 'date', 'admission': 'admit_date',
    };
    const glob = "'[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'";
    dateCols.forEach((table, col) {
      t.add('CREATE TRIGGER trg_${table}_date_i BEFORE INSERT ON $table '
          'WHEN NEW.$col IS NOT NULL AND NEW.$col NOT GLOB $glob ${abort('invalid_date')}');
      t.add('CREATE TRIGGER trg_${table}_date_u BEFORE UPDATE OF $col ON $table '
          'WHEN NEW.$col IS NOT NULL AND NEW.$col NOT GLOB $glob ${abort('invalid_date')}');
    });
    return t;
  }

  static Future<void> _migrateV8(Database d) async {
    for (final s in _v8Alter) {
      await d.execute(s);
    }
    // 1. normalised names (duplicate detection)
    final pats = await d.query('patient', columns: ['id', 'last_name', 'first_name']);
    final nb = d.batch();
    for (final r in pats) {
      nb.update(
          'patient',
          {
            'last_name_norm': normName('${r['last_name']}'),
            'first_name_norm': normName('${r['first_name']}'),
          },
          where: 'id = ?',
          whereArgs: [r['id']]);
    }
    await nb.commit(noResult: true);
    // 2. legal invoice numbers for the existing invoices (date order, per year)
    final bills = await d.query('bill', columns: ['id', 'date'], orderBy: 'date, id');
    final counters = <int, int>{};
    final bb = d.batch();
    for (final r in bills) {
      final ds = '${r['date']}';
      final year = (ds.length >= 4 ? int.tryParse(ds.substring(0, 4)) : null) ?? DateTime.now().year;
      final n = (counters[year] ?? 0) + 1;
      counters[year] = n;
      bb.update('bill', {'inv_no': 'F-$year-${n.toString().padLeft(6, '0')}'},
          where: 'id = ?', whereArgs: [r['id']]);
    }
    counters.forEach((y, n) => bb.insert('numbering', {'kind': 'invoice', 'year': y, 'last': n}));
    await bb.commit(noResult: true);
    // 3. the payment history is the single source of truth for what was paid
    await d.execute(
        "INSERT INTO payment (bill_id, date, amount, method, username, created_at) "
        "SELECT b.id, b.date, b.paid_amount, 'cash', NULL, NULL FROM bill b "
        "WHERE b.paid_amount > 0 AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.bill_id = b.id)");
    await d.execute(
        'UPDATE bill SET paid_amount = ROUND((SELECT COALESCE(SUM(amount), 0) FROM payment WHERE bill_id = bill.id), 2)');
    await d.execute(
        'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END');
    // 4. an account still using the default password must change it
    final adm = await d.query('user', where: 'username = ?', whereArgs: ['admin']);
    if (adm.isNotEmpty && '${adm.first['password_hash']}' == legacyHash('admin123')) {
      await d.update('user', {'must_change': 1}, where: 'id = ?', whereArgs: [adm.first['id']]);
    }
    // 5. unique identity index when the existing data allows it
    final dup = await d.rawQuery(
        'SELECT 1 FROM patient WHERE birth_date IS NOT NULL '
        'GROUP BY last_name_norm, first_name_norm, birth_date HAVING COUNT(*) > 1 LIMIT 1');
    if (dup.isEmpty) {
      await d.execute(_patientUniqueIdx);
    } else {
      AppLog.warn('migration', 'duplicate patients exist: unique identity index not created');
      await d.execute(
          'CREATE INDEX IF NOT EXISTS idx_patient_identity ON patient(last_name_norm, first_name_norm, birth_date)');
    }
    // 6. database-level rules
    for (final s in _v8Triggers()) {
      await d.execute(s);
    }
  }

  /// Version 7: structured prescriptions and payment history (cash desk).
  static const List<String> _v7Tables = [
    '''CREATE TABLE rx_item (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        opd_id INTEGER NOT NULL REFERENCES opd(id),
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        quantity REAL NOT NULL,
        dosage TEXT,
        dispensed INTEGER NOT NULL DEFAULT 0,
        movement_id INTEGER)''',
    '''CREATE TABLE payment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bill_id INTEGER NOT NULL REFERENCES bill(id),
        date TEXT NOT NULL,
        amount REAL NOT NULL,
        method TEXT NOT NULL DEFAULT 'cash',
        username TEXT,
        created_at TEXT)''',
    'CREATE INDEX idx_rx_opd ON rx_item(opd_id)',
    'CREATE INDEX idx_payment_date ON payment(date)',
    'CREATE INDEX idx_payment_bill ON payment(bill_id)',
  ];

  /// Version 6: waiting-room tickets.
  static const List<String> _v6Tables = [
    '''CREATE TABLE ticket (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        number INTEGER NOT NULL,
        reason TEXT,
        urgent INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'waiting',
        created_at TEXT,
        called_at TEXT,
        done_at TEXT)''',
    'CREATE INDEX idx_ticket_date ON ticket(date, status)',
  ];

  /// Version 5: stock lots with expiry dates, lot allocations of outgoing movements,
  /// invoice lines.
  static const List<String> _v5Tables = [
    '''CREATE TABLE batch (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        lot_no TEXT NOT NULL,
        expiry TEXT,
        qty REAL NOT NULL DEFAULT 0)''',
    '''CREATE TABLE movement_alloc (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        movement_id INTEGER NOT NULL,
        batch_id INTEGER NOT NULL,
        qty REAL NOT NULL)''',
    '''CREATE TABLE bill_item (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bill_id INTEGER NOT NULL REFERENCES bill(id),
        description TEXT NOT NULL,
        qty REAL NOT NULL DEFAULT 1,
        unit_price REAL NOT NULL DEFAULT 0)''',
    'CREATE INDEX idx_batch_med ON batch(medical_id, expiry)',
    'CREATE INDEX idx_alloc_mov ON movement_alloc(movement_id)',
    'CREATE INDEX idx_item_bill ON bill_item(bill_id)',
  ];

  /// Version 3: appointments, vital signs, activity log.
  /// (Version 4 adds bill.paid_amount for partial payments, see _upgrade.)
  static const List<String> _v3Tables = [
    '''CREATE TABLE appointment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        time TEXT,
        doctor TEXT,
        reason TEXT,
        status TEXT NOT NULL DEFAULT 'scheduled')''',
    '''CREATE TABLE vital (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        temperature REAL,
        systolic REAL,
        diastolic REAL,
        pulse REAL,
        spo2 REAL,
        weight REAL,
        height REAL,
        bmi REAL)''',
    '''CREATE TABLE audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ts TEXT NOT NULL,
        username TEXT,
        action TEXT,
        entity TEXT,
        record_id INTEGER,
        detail TEXT)''',
    'CREATE INDEX idx_appt_date ON appointment(date)',
    'CREATE INDEX idx_vital_patient ON vital(patient_id, date)',
  ];

  // ------------------------------------------------------------------- audit
  /// Failures to write the audit trail since start (shown in Settings > About).
  static int auditFailures = 0;
  static final Set<String> _viewed = {};
  static void clearViewed() => _viewed.clear();

  static String _auditHash(String prev, String ts, String user, String action, String entity,
          int? id, String detail, String? oldJson, String? newJson) =>
      sha256
          .convert(utf8.encode(
              [prev, ts, user, action, entity, '${id ?? ''}', detail, oldJson ?? '', newJson ?? '']
                  .join('\x1F')))
          .toString();

  static Future<void> _audit(DatabaseExecutor ex, String username, String action, String entity,
      int? recordId, String detail, String? oldJson, String? newJson) async {
    final ts = nowUtc();
    final last = await ex.rawQuery('SELECT hash FROM audit ORDER BY id DESC LIMIT 1');
    final prev = last.isEmpty ? '' : '${last.first['hash'] ?? ''}';
    await ex.insert('audit', {
      'ts': ts,
      'username': username,
      'action': action,
      'entity': entity,
      'record_id': recordId,
      'detail': detail,
      'old_json': oldJson,
      'new_json': newJson,
      'prev_hash': prev,
      'hash': _auditHash(prev, ts, username, action, entity, recordId, detail, oldJson, newJson),
    });
  }

  /// Audit entry outside a transaction. A failure is logged and counted, never silent.
  static Future<void> logAudit(String username, String action, String entity, int? recordId,
      [String detail = '']) async {
    try {
      await _audit(db, username, action, entity, recordId, detail, null, null);
    } catch (e, st) {
      auditFailures++;
      AppLog.error('audit', e, st);
    }
  }

  /// Audit entry written in the SAME transaction as the change (all or nothing),
  /// with the record before / after as JSON.
  static Future<void> logAuditTx(DatabaseExecutor tx, String username, String action,
      String entity, int? recordId,
      {String detail = '', String? oldJson, String? newJson}) =>
      _audit(tx, username, action, entity, recordId, detail, oldJson, newJson);

  /// "view" entries once per session and record.
  static Future<void> logAuditOnce(String username, String action, String entity, int id) async {
    if (!_viewed.add('$action:$entity:$id')) return;
    await logAudit(username, action, entity, id);
  }

  /// Returns null when the hash chain is intact, otherwise the id of the first broken entry.
  static Future<int?> verifyAuditChain() async {
    final rows = await db.query('audit', where: 'hash IS NOT NULL', orderBy: 'id');
    var prev = '';
    for (final r in rows) {
      final stored = '${r['prev_hash'] ?? ''}';
      final h = _auditHash(stored, '${r['ts']}', '${r['username'] ?? ''}', '${r['action'] ?? ''}',
          '${r['entity'] ?? ''}', (r['record_id'] as num?)?.toInt(), '${r['detail'] ?? ''}',
          r['old_json'] as String?, r['new_json'] as String?);
      if (stored != prev || h != '${r['hash']}') return (r['id'] as num).toInt();
      prev = h;
    }
    return null;
  }

  static void _ins(Batch b, String table, Map<String, Object?> row) =>
      b.insert(table, row, conflictAlgorithm: ConflictAlgorithm.ignore);

  /// Starter data of the first version (placeholder prices and stock: edit them).
  static void _seedBase(Batch b) {
    const wards = [
      ['Médecine interne', 30, 'medicine'],
      ['Chirurgie générale', 24, 'surgery'],
      ['Pédiatrie', 20, 'pediatrics'],
      ['Maternité', 18, 'maternity'],
      ['Urgences', 12, 'emergency'],
      ['Réanimation', 8, 'icu'],
    ];
    for (final w in wards) {
      _ins(b, 'ward', {'name': w[0], 'beds': w[1], 'ward_type': w[2]});
    }
    const exams = [
      ['FNS (Numération formule sanguine)', 600.0, ''],
      ['Glycémie à jeun', 150.0, '0.70 - 1.10 g/L'],
      ['Urée sanguine', 200.0, '0.15 - 0.45 g/L'],
      ['Créatinine', 200.0, '6 - 13 mg/L'],
      ['CRP', 500.0, '< 6 mg/L'],
      ['Groupage ABO / Rhésus', 400.0, ''],
      ['Bilan lipidique', 900.0, ''],
      ['TSH', 1200.0, '0.4 - 4.0 mUI/L'],
    ];
    for (final e in exams) {
      _ins(b, 'exam', {'name': e[0], 'price': e[1], 'reference_range': e[2]});
    }
    const meds = [
      ['MED-001', 'Paracétamol 500 mg', 'comprimé', 500.0, 100.0, 5.0],
      ['MED-002', 'Amoxicilline 1 g', 'comprimé', 300.0, 80.0, 25.0],
      ['MED-003', 'Oméprazole 20 mg', 'gélule', 200.0, 60.0, 15.0],
      ['MED-004', 'Metformine 850 mg', 'comprimé', 400.0, 100.0, 10.0],
      ['MED-005', 'Sérum salé 0.9 % 500 ml', 'poche', 150.0, 50.0, 120.0],
    ];
    for (final m in meds) {
      _ins(b, 'medical', {
        'code': m[0], 'name': m[1], 'unit': m[2],
        'stock': m[3], 'min_stock': m[4], 'price': m[5],
      });
    }
  }

  /// Extended catalogues (version 2). Inserted with IGNORE so re-running is safe.
  /// Prices are 0 and stock is 0 on purpose: fill in your own tariffs/stock.
  /// Reference ranges are usual adult values; check them against your lab's norms.
  static void _seedExtra(Batch b) {
    const wards = [
      ['Cardiologie', 20, 'medicine'],
      ['Orthopédie-traumatologie', 24, 'surgery'],
      ['Néonatologie', 10, 'pediatrics'],
      ['Gynécologie-obstétrique', 20, 'maternity'],
      ['Pneumo-phtisiologie', 16, 'medicine'],
      ['Maladies infectieuses', 16, 'medicine'],
    ];
    for (final w in wards) {
      _ins(b, 'ward', {'name': w[0], 'beds': w[1], 'ward_type': w[2]});
    }

    const exams = [
      // Hématologie
      ['Hémoglobine', 'H : 13 - 17 / F : 12 - 16 g/dL'],
      ['Globules blancs (GB)', '4 000 - 10 000 /mm³'],
      ['Plaquettes', '150 000 - 400 000 /mm³'],
      ['Hématocrite', 'H : 40 - 52 / F : 36 - 46 %'],
      ['Vitesse de sédimentation (VS)', ''],
      ['Réticulocytes', ''],
      ['Taux de prothrombine (TP) / INR', 'INR : 0.8 - 1.2'],
      ['TCA', ''],
      ['Fibrinogène', '2 - 4 g/L'],
      ['Ferritine', ''],
      ['Fer sérique', ''],
      // Biochimie
      ['HbA1c', '< 5.7 %'],
      ['Cholestérol total', '< 2.00 g/L'],
      ['HDL cholestérol', '> 0.40 g/L'],
      ['LDL cholestérol', '< 1.60 g/L'],
      ['Triglycérides', '< 1.50 g/L'],
      ['Acide urique', 'H : 35 - 70 / F : 25 - 60 mg/L'],
      ['ASAT (TGO)', '< 40 UI/L'],
      ['ALAT (TGP)', '< 40 UI/L'],
      ['Phosphatases alcalines', '40 - 130 UI/L'],
      ['Gamma-GT', ''],
      ['Bilirubine totale', '< 12 mg/L'],
      ['Protéines totales', '60 - 80 g/L'],
      ['Albumine', '35 - 50 g/L'],
      ['Sodium (Na+)', '135 - 145 mmol/L'],
      ['Potassium (K+)', '3.5 - 5.0 mmol/L'],
      ['Calcium', '88 - 105 mg/L'],
      ['Chlore (Cl-)', '98 - 107 mmol/L'],
      ['Amylase', ''],
      ['CPK', ''],
      ['LDH', ''],
      ['Troponine', ''],
      // Hormonologie
      ['T4 libre (FT4)', ''],
      ['T3 libre (FT3)', ''],
      ['Prolactine', ''],
      ['FSH', ''],
      ['LH', ''],
      ['β-HCG (test de grossesse)', ''],
      ['PSA total', ''],
      ['Vitamine D (25-OH)', ''],
      ['Vitamine B12', ''],
      // Sérologie
      ['Antigène HBs (hépatite B)', ''],
      ['Anticorps anti-VHC (hépatite C)', ''],
      ['Sérologie VIH', ''],
      ['TPHA / VDRL (syphilis)', ''],
      ['Sérologie toxoplasmose', ''],
      ['Sérologie rubéole', ''],
      ['Sérologie de la brucellose (Wright / Rose Bengale)', ''],
      ["Sérologie de l'hydatidose", ''],
      ['Widal et Félix', ''],
      // Urines, selles, microbiologie
      ["Examen d'urine (bandelette)", ''],
      ['ECBU', ''],
      ['Protéinurie des 24 h', '< 150 mg/24 h'],
      ['Examen parasitologique des selles', ''],
      ['Coproculture', ''],
      ['Goutte épaisse / frottis (paludisme)', ''],
      ['Hémoculture', ''],
    ];
    for (final e in exams) {
      _ins(b, 'exam', {'name': e[0], 'price': 0.0, 'reference_range': e[1]});
    }

    const meds = [
      ['MED-006', 'Ibuprofène 400 mg', 'comprimé'],
      ['MED-007', 'Diclofénac 50 mg', 'comprimé'],
      ['MED-008', 'Diclofénac 75 mg/3 ml', 'ampoule'],
      ['MED-009', 'Tramadol 50 mg', 'gélule'],
      ['MED-010', 'Acide acétylsalicylique 100 mg', 'sachet'],
      ['MED-011', 'Paracétamol 120 mg/5 ml sirop', 'flacon'],
      ['MED-012', 'Amoxicilline + acide clavulanique 1 g', 'comprimé'],
      ['MED-013', 'Azithromycine 500 mg', 'comprimé'],
      ['MED-014', 'Ciprofloxacine 500 mg', 'comprimé'],
      ['MED-015', 'Ceftriaxone 1 g injectable', 'flacon'],
      ['MED-016', 'Métronidazole 500 mg', 'comprimé'],
      ['MED-017', 'Sulfaméthoxazole/Triméthoprime 400/80 mg', 'comprimé'],
      ['MED-018', 'Gentamicine 80 mg/2 ml', 'ampoule'],
      ['MED-019', 'Céfixime 200 mg', 'comprimé'],
      ['MED-020', 'Doxycycline 100 mg', 'gélule'],
      ['MED-021', 'Métoclopramide 10 mg', 'comprimé'],
      ['MED-022', 'Dompéridone 10 mg', 'comprimé'],
      ['MED-023', 'Lopéramide 2 mg', 'gélule'],
      ['MED-024', 'Sels de réhydratation orale (SRO)', 'sachet'],
      ['MED-025', 'Lactulose sirop', 'flacon'],
      ['MED-026', 'Amlodipine 5 mg', 'comprimé'],
      ['MED-027', 'Énalapril 20 mg', 'comprimé'],
      ['MED-028', 'Bisoprolol 5 mg', 'comprimé'],
      ['MED-029', 'Furosémide 40 mg', 'comprimé'],
      ['MED-030', 'Furosémide 20 mg/2 ml', 'ampoule'],
      ['MED-031', 'Atorvastatine 20 mg', 'comprimé'],
      ['MED-032', 'Clopidogrel 75 mg', 'comprimé'],
      ['MED-033', 'Énoxaparine 4000 UI/0.4 ml', 'seringue'],
      ['MED-034', 'Glibenclamide 5 mg', 'comprimé'],
      ['MED-035', 'Gliclazide 30 mg', 'comprimé'],
      ['MED-036', 'Insuline humaine rapide 100 UI/ml', 'flacon'],
      ['MED-037', 'Insuline humaine NPH 100 UI/ml', 'flacon'],
      ['MED-038', 'Salbutamol 100 µg aérosol-doseur', 'flacon'],
      ['MED-039', 'Prednisolone 20 mg', 'comprimé'],
      ['MED-040', 'Prednisone 5 mg', 'comprimé'],
      ['MED-041', 'Bétaméthasone 4 mg/1 ml', 'ampoule'],
      ['MED-042', 'Loratadine 10 mg', 'comprimé'],
      ['MED-043', 'Cétirizine 10 mg', 'comprimé'],
      ['MED-044', 'Ambroxol sirop', 'flacon'],
      ['MED-045', 'Carbamazépine 200 mg', 'comprimé'],
      ['MED-046', 'Lévothyroxine 100 µg', 'comprimé'],
      ['MED-047', 'Sulfate ferreux 200 mg', 'comprimé'],
      ['MED-048', 'Acide folique 5 mg', 'comprimé'],
      ['MED-049', 'Cholécalciférol (vitamine D3) 200 000 UI', 'ampoule'],
      ['MED-050', 'Oxytocine 5 UI/1 ml', 'ampoule'],
      ['MED-051', 'Sérum glucosé 5 % 500 ml', 'poche'],
      ['MED-052', 'Ringer lactate 500 ml', 'poche'],
      ['MED-053', 'Lidocaïne 2 %', 'flacon'],
      ['MED-054', 'Povidone iodée 10 %', 'flacon'],
      ['MED-055', 'Albendazole 400 mg', 'comprimé'],
      ['MED-056', 'Fluconazole 150 mg', 'gélule'],
      ['MED-057', 'Aciclovir 200 mg', 'comprimé'],
      ['MED-058', 'Mébendazole 100 mg', 'comprimé'],
    ];
    for (final m in meds) {
      _ins(b, 'medical', {
        'code': m[0], 'name': m[1], 'unit': m[2],
        'stock': 0.0, 'min_stock': 0.0, 'price': 0.0,
      });
    }
  }
}
