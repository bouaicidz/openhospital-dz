#!/usr/bin/env python3
"""Mirrors Db._migrateV8 (db.dart, v3.0.0+30) on a v7 fixture and asserts the result.

This is the reference run used to write test/migration_v7_to_v8_test.dart:
same SQL, same order, same expectations. Run:  python3 tool/check_migration.py
"""
import os
import re
import shutil
import sqlite3
import sys

ALTS = [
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
]

PATIENT_IDX = (
    'CREATE UNIQUE INDEX uq_patient_identity ON patient(last_name_norm, first_name_norm, birth_date) '
    'WHERE birth_date IS NOT NULL AND last_name_norm IS NOT NULL'
)

ACC = {'à':'a','â':'a','ä':'a','á':'a','ã':'a','ç':'c','é':'e','è':'e','ê':'e','ë':'e',
       'í':'i','ì':'i','î':'i','ï':'i','ñ':'n','ó':'o','ò':'o','ô':'o','ö':'o','õ':'o',
       'ú':'u','ù':'u','û':'u','ü':'u','ý':'y','ÿ':'y','œ':'oe','æ':'ae'}


def norm_name(s):
    t = (s or '').lower()
    t = re.sub(r'[\u064B-\u065F\u0670\u0640]', '', t)
    t = re.sub(r'[\u0622\u0623\u0625\u0671]', '\u0627', t).replace('\u0649', '\u064A')
    for k, v in ACC.items():
        t = t.replace(k, v)
    t = re.sub(r'[^\w\s]', ' ', t, flags=re.UNICODE)
    t = re.sub(r'\s+', ' ', t).strip()
    return t


def triggers():
    def abort(k):
        return f"BEGIN SELECT RAISE(ABORT, 'ohdz:{k}'); END"
    paid_of = '(SELECT COALESCE(SUM(amount), 0) FROM payment WHERE bill_id = '
    t = [
        'CREATE TRIGGER trg_payment_cancelled BEFORE INSERT ON payment '
        f'WHEN (SELECT cancelled FROM bill WHERE id = NEW.bill_id) = 1 {abort("bill_cancelled")}',
        'CREATE TRIGGER trg_payment_over BEFORE INSERT ON payment '
        f'WHEN {paid_of} NEW.bill_id) + NEW.amount > (SELECT amount FROM bill WHERE id = NEW.bill_id) + 0.005 '
        f'{abort("overpaid")}',
        'CREATE TRIGGER trg_payment_neg BEFORE INSERT ON payment '
        f'WHEN {paid_of} NEW.bill_id) + NEW.amount < -0.005 {abort("invalid_number")}',
        'CREATE TRIGGER trg_payment_ai AFTER INSERT ON payment BEGIN '
        f'UPDATE bill SET paid_amount = ROUND({paid_of} NEW.bill_id), 2) WHERE id = NEW.bill_id; '
        'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = NEW.bill_id; END',
        'CREATE TRIGGER trg_payment_au AFTER UPDATE ON payment BEGIN '
        f'UPDATE bill SET paid_amount = ROUND({paid_of} OLD.bill_id), 2) WHERE id = OLD.bill_id; '
        'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = OLD.bill_id; '
        f'UPDATE bill SET paid_amount = ROUND({paid_of} NEW.bill_id), 2) WHERE id = NEW.bill_id; '
        'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = NEW.bill_id; END',
        'CREATE TRIGGER trg_payment_ad AFTER DELETE ON payment BEGIN '
        f'UPDATE bill SET paid_amount = ROUND({paid_of} OLD.bill_id), 2) WHERE id = OLD.bill_id; '
        'UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END WHERE id = OLD.bill_id; END',
        'CREATE TRIGGER trg_bill_lock BEFORE UPDATE OF amount ON bill '
        'WHEN NEW.amount <> OLD.amount AND (SELECT COUNT(*) FROM payment WHERE bill_id = OLD.id) > 0 '
        f'{abort("bill_locked")}',
        'CREATE TRIGGER trg_bill_cancel BEFORE UPDATE OF cancelled ON bill '
        'WHEN NEW.cancelled = 1 AND OLD.cancelled = 0 AND OLD.paid_amount > 0.005 '
        f'{abort("cancel_refund_first")}',
        f'CREATE TRIGGER trg_bill_nodelete BEFORE DELETE ON bill WHEN OLD.inv_no IS NOT NULL {abort("bill_no_delete")}',
        f'CREATE TRIGGER trg_bill_amount_i BEFORE INSERT ON bill WHEN NEW.amount < 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_bill_amount_u BEFORE UPDATE OF amount ON bill WHEN NEW.amount < 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_item_i BEFORE INSERT ON bill_item WHEN NEW.qty <= 0 OR NEW.unit_price < 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_move_i BEFORE INSERT ON movement WHEN NEW.quantity <= 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_move_u BEFORE UPDATE OF quantity ON movement WHEN NEW.quantity <= 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_rx_i BEFORE INSERT ON rx_item WHEN NEW.quantity <= 0 {abort("invalid_number")}',
        f'CREATE TRIGGER trg_batch_i BEFORE INSERT ON batch WHEN NEW.qty < -0.000001 {abort("insufficient_stock")}',
        f'CREATE TRIGGER trg_batch_u BEFORE UPDATE OF qty ON batch WHEN NEW.qty < -0.000001 {abort("insufficient_stock")}',
        'CREATE TRIGGER trg_batch_stock_ai AFTER INSERT ON batch BEGIN '
        'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = NEW.medical_id) WHERE id = NEW.medical_id; END',
        'CREATE TRIGGER trg_batch_stock_au AFTER UPDATE OF qty, medical_id ON batch BEGIN '
        'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = NEW.medical_id) WHERE id = NEW.medical_id; '
        'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = OLD.medical_id) WHERE id = OLD.medical_id; END',
        'CREATE TRIGGER trg_batch_stock_ad AFTER DELETE ON batch BEGIN '
        'UPDATE medical SET stock = (SELECT COALESCE(SUM(qty), 0) FROM batch WHERE medical_id = OLD.medical_id) WHERE id = OLD.medical_id; END',
    ]
    glob = "'[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'"
    for table, col in [('bill','date'),('payment','date'),('appointment','date'),('opd','date'),
                       ('lab','date'),('vital','date'),('movement','date'),('ticket','date'),
                       ('admission','admit_date')]:
        t.append(f'CREATE TRIGGER trg_{table}_date_i BEFORE INSERT ON {table} '
                 f'WHEN NEW.{col} IS NOT NULL AND NEW.{col} NOT GLOB {glob} {abort("invalid_date")}')
        t.append(f'CREATE TRIGGER trg_{table}_date_u BEFORE UPDATE OF {col} ON {table} '
                 f'WHEN NEW.{col} IS NOT NULL AND NEW.{col} NOT GLOB {glob} {abort("invalid_date")}')
    return t


def migrate(db, dup_exists_expected=None):
    cur = db.cursor()
    for sql in ALTS:
        cur.execute(sql)
    # 1. normalised names
    rows = cur.execute('SELECT id, last_name, first_name FROM patient').fetchall()
    for pid, ln, fn in rows:
        cur.execute('UPDATE patient SET last_name_norm = ?, first_name_norm = ? WHERE id = ?',
                    (norm_name(ln), norm_name(fn), pid))
    # 2. legal invoice numbers, by date then id, per year
    bills = cur.execute('SELECT id, date FROM bill ORDER BY date, id').fetchall()
    counters = {}
    for bid, d in bills:
        y = int(d[:4])
        counters[y] = counters.get(y, 0) + 1
        cur.execute('UPDATE bill SET inv_no = ? WHERE id = ?',
                    (f'F-{y}-{counters[y]:06d}', bid))
    for y, n in counters.items():
        cur.execute('INSERT INTO numbering(kind, year, last) VALUES (?,?,?)', ('invoice', y, n))
    # 3. payments are the source of truth
    cur.execute("""INSERT INTO payment (bill_id, date, amount, method, username, created_at)
                   SELECT b.id, b.date, b.paid_amount, 'cash', NULL, NULL FROM bill b
                   WHERE b.paid_amount > 0 AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.bill_id = b.id)""")
    cur.execute('UPDATE bill SET paid_amount = ROUND((SELECT COALESCE(SUM(amount), 0) FROM payment WHERE bill_id = bill.id), 2)')
    cur.execute('UPDATE bill SET paid = CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END')
    # 5. unique identity index only when the data allows it
    dup = cur.execute("""SELECT 1 FROM patient WHERE birth_date IS NOT NULL
                         GROUP BY last_name_norm, first_name_norm, birth_date
                         HAVING COUNT(*) > 1 LIMIT 1""").fetchall()
    if not dup:
        cur.execute(PATIENT_IDX)
    else:
        cur.execute('CREATE INDEX IF NOT EXISTS idx_patient_identity ON patient(last_name_norm, first_name_norm, birth_date)')
    # 6. database rules
    for sql in triggers():
        cur.execute(sql)
    db.execute('PRAGMA user_version = 8')
    db.commit()
    return 'unique index' if not dup else 'fallback index (duplicates present)'


def fails(db, sql, args=(), want=None):
    try:
        db.execute(sql, args)
        db.rollback()
        return False, 'accepted (should have been refused)'
    except sqlite3.IntegrityError as e:
        db.rollback()
        msg = str(e)
        if want and want not in msg:
            return False, f'refused but wrong reason: {msg}'
        return True, msg


def run(fixture, work):
    shutil.copyfile(fixture, work)
    db = sqlite3.connect(work)
    db.execute('PRAGMA foreign_keys = ON')
    before = {t: db.execute(f'SELECT COUNT(*) FROM {t}').fetchone()[0]
              for t in ['patient', 'bill', 'payment', 'bill_item', 'lab', 'movement', 'batch', 'audit', 'user']}
    # bills that carry a paid amount but no payment row are backfilled by the migration
    expected_backfill = db.execute(
        'SELECT COUNT(*) FROM bill b WHERE b.paid_amount > 0 '
        'AND NOT EXISTS (SELECT 1 FROM payment p WHERE p.bill_id = b.id)').fetchone()[0]
    mode = migrate(db)
    cur = db.cursor()
    checks, bad = [], []

    def ok(name, cond, detail=''):
        checks.append((name, cond, detail))
        if not cond:
            bad.append(name)

    ok('user_version = 8', cur.execute('PRAGMA user_version').fetchone()[0] == 8)
    cols = {r[1] for r in cur.execute('PRAGMA table_info(bill)')}
    ok('bill has inv_no/cancelled/cancel_reason', {'inv_no', 'cancelled', 'cancel_reason'} <= cols)
    ucols = {r[1] for r in cur.execute('PRAGMA table_info(user)')}
    ok('user has must_change/attempts/locked_until', {'must_change', 'failed_attempts', 'locked_until'} <= ucols)

    for t in before:
        after = cur.execute(f'SELECT COUNT(*) FROM {t}').fetchone()[0]
        want = before[t] + (expected_backfill if t == 'payment' else 0)
        ok(f'no row lost: {t}', after == want, f'{before[t]} -> {after} (expected {want})')
    ok('no bill received a duplicate backfill',
       cur.execute('SELECT COUNT(*) FROM (SELECT bill_id FROM payment GROUP BY bill_id HAVING COUNT(*) > 1)').fetchone()[0] == 0,
       'bills 3 and 5 get one row each, bill 1 keeps its own single row')
    ok('backfill count matches the bills that needed it',
       cur.execute('SELECT COUNT(*) FROM payment').fetchone()[0] == before['payment'] + expected_backfill)

    # invoice numbers: pattern, unique, per-year sequence in date order
    nums = cur.execute('SELECT id, date, inv_no FROM bill ORDER BY date, id').fetchall()
    per_year = {}
    seq_ok = True
    for bid, d, no in nums:
        y = d[:4]
        per_year[y] = per_year.get(y, 0) + 1
        if no != f'F-{y}-{per_year[y]:06d}':
            seq_ok = False
    ok('inv_no follows F-YYYY-NNNNNN per year in date order', seq_ok, str(nums))
    ok('inv_no unique', cur.execute('SELECT COUNT(*) FROM (SELECT inv_no FROM bill GROUP BY inv_no HAVING COUNT(*)>1)').fetchone()[0] == 0)
    numbered = dict(cur.execute('SELECT year, last FROM numbering').fetchall())
    ok('numbering.last matches the bill count per year',
       all(numbered[int(y)] == n for y, n in per_year.items()), str(numbered))

    # payments == paid_amount, no duplicate backfill
    ok('paid_amount equals SUM(payment) for every bill',
       cur.execute('SELECT COUNT(*) FROM bill WHERE ABS(paid_amount - (SELECT COALESCE(SUM(amount),0) FROM payment WHERE bill_id = bill.id)) > 0.005').fetchone()[0] == 0)
    ok('paid flag recomputed',
       cur.execute("SELECT COUNT(*) FROM bill WHERE paid <> CASE WHEN amount > 0 AND paid_amount >= amount - 0.005 THEN 1 ELSE 0 END").fetchone()[0] == 0)
    ok('bill that already had a payment was not backfilled twice',
       cur.execute('SELECT COUNT(*) FROM payment WHERE bill_id = 1').fetchone()[0] == 1)

    # names
    ok('every patient has normalised names',
       cur.execute('SELECT COUNT(*) FROM patient WHERE last_name_norm IS NULL OR first_name_norm IS NULL').fetchone()[0] == 0)
    norm = cur.execute('SELECT last_name_norm FROM patient WHERE id = 2').fetchone()[0]
    ok('Arabic name normalised without diacritics', norm == 'زروقي', norm)

    # triggers
    for name, sql, args, want in [
        ('overpayment refused', 'INSERT INTO payment(bill_id,date,amount) VALUES (4,?,?)', ('2026-12-11', 12001.0), 'ohdz:overpaid'),
        ('negative bill refused', "INSERT INTO bill(patient_id,date,description,amount) VALUES (1,'2026-12-11','x',-5)", (), 'ohdz:invalid_number'),
        ('bill_item qty<=0 refused', "INSERT INTO bill_item(bill_id,description,qty,unit_price) VALUES (5,'x',0,10)", (), 'ohdz:invalid_number'),
        ('bad date refused', "INSERT INTO opd(patient_id,date) VALUES (1,'21/05/1990')", (), 'ohdz:invalid_date'),
        ('issued bill cannot be deleted', 'DELETE FROM bill WHERE id = 5', (), 'ohdz:bill_no_delete'),
        ('amount locked after a payment', 'UPDATE bill SET amount = 999 WHERE id = 1', (), 'ohdz:bill_locked'),
        ('cancel refused while money is recorded', 'UPDATE bill SET cancelled = 1 WHERE id = 2', (), 'ohdz:cancel_refund_first'),
        ('negative lot refused', "INSERT INTO batch(medical_id,lot_no,qty) VALUES (1,'X',-1)", (), 'ohdz:insufficient_stock'),
        ('negative movement refused', "INSERT INTO movement(medical_id,date,type,quantity) VALUES (1,'2026-12-11','out',-2)", (), 'ohdz:invalid_number'),
        ('payment on a cancelled bill refused', 'INSERT INTO payment(bill_id,date,amount) VALUES (4,?,?)', ('2026-12-11', 10.0), 'ohdz:bill_cancelled'),
    ]:
        if 'cancelled bill' in name:
            cur.execute("UPDATE bill SET cancelled = 1, cancel_reason = 'erreur de saisie' WHERE id = 4")
        good, msg = fails(db, sql, args, want)
        ok(name, good, msg)

    # derived stock
    cur.execute("INSERT INTO batch(medical_id,lot_no,expiry,qty) VALUES (2,'L9','2029-01-01',10)")
    stock = cur.execute('SELECT stock FROM medical WHERE id = 2').fetchone()[0]
    ok('medical.stock follows the lots', stock == 310.0, str(stock))
    db.rollback()

    # duplicate detection: a second file for the same person is refused when the index exists
    dup_sql = "INSERT INTO patient(first_name,last_name,birth_date,sex,last_name_norm,first_name_norm) VALUES ('Abdelkader','Benali','1985-03-14','M','benali','abdelkader')"
    idx = [r[0] for r in cur.execute("SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='patient'")]
    if 'uq_patient_identity' in idx:
        good, msg = fails(db, dup_sql)
        ok('same name + birth date refused by the unique index', good, msg)
    else:
        ok('fallback index when duplicates exist (no unique index)', 'idx_patient_identity' in idx)

    print(f'\n=== {os.path.basename(fixture)} -> {mode} ===')
    for name, cond, detail in checks:
        print(('  PASS  ' if cond else '  FAIL  ') + name + (f'   [{detail}]' if detail and not cond else ''))
    print(f'  {len(checks) - len(bad)}/{len(checks)} checks passed')
    db.close()
    return len(bad)


if __name__ == '__main__':
    work_dir = '/tmp/opencode/mig/.work'
    os.makedirs(work_dir, exist_ok=True)
    total = 0
    total += run('test/fixtures/v7.db', os.path.join(work_dir, 'clean.db'))
    total += run('test/fixtures/v7_duplicates.db', os.path.join(work_dir, 'dup.db'))
    print()
    sys.exit(1 if total else 0)
