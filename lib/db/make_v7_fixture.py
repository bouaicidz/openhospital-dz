#!/usr/bin/env python3
"""Builds schema-v7 databases for the migration test.

Usage:
    python3 tool/make_v7_fixture.py test/fixtures
Produces test/fixtures/v7.db and test/fixtures/v7_duplicates.db
"""
import os
import sqlite3
import sys

SCHEMA_V7 = [
    "CREATE TABLE setting (k TEXT PRIMARY KEY, v TEXT)",
    """CREATE TABLE user (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        username TEXT NOT NULL UNIQUE,
        password_hash TEXT NOT NULL,
        full_name TEXT NOT NULL,
        role TEXT NOT NULL,
        active INTEGER NOT NULL DEFAULT 1)""",
    """CREATE TABLE patient (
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
        chronic TEXT)""",
    """CREATE TABLE ward (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        beds INTEGER NOT NULL DEFAULT 0,
        ward_type TEXT)""",
    """CREATE TABLE opd (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        complaint TEXT,
        diagnosis TEXT,
        treatment TEXT,
        doctor TEXT)""",
    """CREATE TABLE admission (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        ward_id INTEGER NOT NULL REFERENCES ward(id),
        admit_date TEXT NOT NULL,
        discharge_date TEXT,
        diagnosis TEXT,
        status TEXT NOT NULL DEFAULT 'admitted',
        notes TEXT)""",
    """CREATE TABLE exam (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        price REAL NOT NULL DEFAULT 0,
        reference_range TEXT)""",
    """CREATE TABLE lab (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        exam_id INTEGER NOT NULL REFERENCES exam(id),
        date TEXT NOT NULL,
        result TEXT,
        status TEXT NOT NULL DEFAULT 'pending')""",
    """CREATE TABLE medical (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        code TEXT NOT NULL UNIQUE,
        name TEXT NOT NULL,
        unit TEXT,
        stock REAL NOT NULL DEFAULT 0,
        min_stock REAL NOT NULL DEFAULT 0,
        price REAL NOT NULL DEFAULT 0)""",
    """CREATE TABLE movement (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        date TEXT NOT NULL,
        type TEXT NOT NULL,
        quantity REAL NOT NULL,
        notes TEXT,
        lot_no TEXT,
        expiry TEXT,
        batch_id INTEGER)""",
    """CREATE TABLE bill (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        description TEXT NOT NULL,
        amount REAL NOT NULL,
        paid INTEGER NOT NULL DEFAULT 0,
        paid_amount REAL NOT NULL DEFAULT 0)""",
    "CREATE INDEX idx_patient_name ON patient(last_name, first_name)",
    "CREATE INDEX idx_opd_date ON opd(date)",
    "CREATE INDEX idx_adm_status ON admission(status, ward_id)",
    "CREATE INDEX idx_bill_paid ON bill(paid)",
    # v3
    """CREATE TABLE appointment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        time TEXT,
        doctor TEXT,
        reason TEXT,
        status TEXT NOT NULL DEFAULT 'scheduled')""",
    """CREATE TABLE vital (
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
        bmi REAL)""",
    """CREATE TABLE audit (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        ts TEXT NOT NULL,
        username TEXT,
        action TEXT,
        entity TEXT,
        record_id INTEGER,
        detail TEXT)""",
    "CREATE INDEX idx_appt_date ON appointment(date)",
    "CREATE INDEX idx_vital_patient ON vital(patient_id, date)",
    # v5
    """CREATE TABLE batch (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        lot_no TEXT NOT NULL,
        expiry TEXT,
        qty REAL NOT NULL DEFAULT 0)""",
    """CREATE TABLE movement_alloc (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        movement_id INTEGER NOT NULL,
        batch_id INTEGER NOT NULL,
        qty REAL NOT NULL)""",
    """CREATE TABLE bill_item (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bill_id INTEGER NOT NULL REFERENCES bill(id),
        description TEXT NOT NULL,
        qty REAL NOT NULL DEFAULT 1,
        unit_price REAL NOT NULL DEFAULT 0)""",
    "CREATE INDEX idx_batch_med ON batch(medical_id, expiry)",
    "CREATE INDEX idx_alloc_mov ON movement_alloc(movement_id)",
    "CREATE INDEX idx_item_bill ON bill_item(bill_id)",
    # v6
    """CREATE TABLE ticket (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        patient_id INTEGER NOT NULL REFERENCES patient(id),
        date TEXT NOT NULL,
        number INTEGER NOT NULL,
        reason TEXT,
        urgent INTEGER NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'waiting',
        created_at TEXT,
        called_at TEXT,
        done_at TEXT)""",
    "CREATE INDEX idx_ticket_date ON ticket(date, status)",
    # v7
    """CREATE TABLE rx_item (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        opd_id INTEGER NOT NULL REFERENCES opd(id),
        medical_id INTEGER NOT NULL REFERENCES medical(id),
        quantity REAL NOT NULL,
        dosage TEXT,
        dispensed INTEGER NOT NULL DEFAULT 0,
        movement_id INTEGER)""",
    """CREATE TABLE payment (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        bill_id INTEGER NOT NULL REFERENCES bill(id),
        date TEXT NOT NULL,
        amount REAL NOT NULL,
        method TEXT NOT NULL DEFAULT 'cash',
        username TEXT,
        created_at TEXT)""",
    "CREATE INDEX idx_rx_opd ON rx_item(opd_id)",
    "CREATE INDEX idx_payment_date ON payment(date)",
    "CREATE INDEX idx_payment_bill ON payment(bill_id)",
]

LEGACY_HASH = "8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0b0e8f0e"


def seed(c: sqlite3.Cursor, duplicates: bool) -> None:
    c.execute("INSERT INTO setting(k, v) VALUES ('lang','ar'), ('accent','0')")
    c.execute(
        "INSERT INTO user(username,password_hash,full_name,role,active) VALUES "
        "('admin',?,'Administrateur','admin',1),"
        "('dr.rezigue',?,'Dr Rézigue','doctor',1),"
        "('accueil',?,'Accueil','receptionist',1)",
        (LEGACY_HASH, LEGACY_HASH, LEGACY_HASH),
    )
    c.execute("INSERT INTO ward(name,beds,ward_type) VALUES ('Médecine interne',30,'medicine'),('Urgences',12,'emergency')")
    c.execute("INSERT INTO exam(name,price,reference_range) VALUES ('Glycémie à jeun',150,'0.70 - 1.10 g/L'),('FNS',600,'')")
    c.execute(
        "INSERT INTO medical(code,name,unit,stock,min_stock,price) VALUES "
        "('MED-001','Paracétamol 500 mg','comprimé',440,100,5),"
        "('MED-002','Amoxicilline 1 g','comprimé',300,80,25)"
    )
    # patients: accents and spacing are normalised by the migration
    patients = [
        ("Abdelkader", "Benali", "1985-03-14", "M", "0550 11 22 33"),
        ("فاطمة", "زروقي", "1990-07-21", "F", "0661 44 55 66"),
        ("Yacine", "Boudiaf", "1972-11-02", "M", "0770 77 88 99"),
        ("Nadia", "Haddad", "2001-01-30", "F", "0555 12 34 56"),
    ]
    for fn, ln, bd, sx, ph in patients:
        c.execute(
            "INSERT INTO patient(first_name,last_name,birth_date,sex,phone,insurance_no,allergies) "
            "VALUES (?,?,?,?,?,'CNAS-112233','pénicilline')",
            (fn, ln, bd, sx, ph),
        )
    if duplicates:
        # Same person captured twice by two receptionists: same name and birth date.
        c.execute(
            "INSERT INTO patient(first_name,last_name,birth_date,sex,phone) VALUES "
            "('Abdelkader','BENALI ','1985-03-14','M','0550 11 22 33')"
        )
    # a patient with no birth date must not block the unique index
    c.execute("INSERT INTO patient(first_name,last_name,birth_date,sex) VALUES ('Bébé','Nouveau',NULL,'M')")

    c.execute("INSERT INTO appointment(patient_id,date,time,doctor,status) VALUES (1,'2026-12-02','09:30','Dr Rézigue','done')")
    c.execute("INSERT INTO opd(patient_id,date,complaint,diagnosis,treatment,doctor) VALUES (1,'2026-12-02','Fièvre','Angine','Amoxicilline','Dr Rézigue')")
    c.execute("INSERT INTO lab(patient_id,exam_id,date,result,status) VALUES (1,1,'2026-12-02','1.4','done')")
    c.execute("INSERT INTO vital(patient_id,date,temperature,systolic,diastolic,pulse) VALUES (1,'2026-12-02',38.4,120,80,88)")
    c.execute("INSERT INTO admission(patient_id,ward_id,admit_date,status) VALUES (3,1,'2026-11-28','admitted')")
    c.execute("INSERT INTO ticket(patient_id,date,number,status) VALUES (1,'2026-12-02',1,'done')")
    c.execute("INSERT INTO rx_item(opd_id,medical_id,quantity,dosage) VALUES (1,2,21,'1 g x2/j 7j')")
    # stock lots sum to medical.stock
    c.execute("INSERT INTO batch(medical_id,lot_no,expiry,qty) VALUES (1,'L1','2027-05-01',400),(1,'L2','2028-01-01',40),(2,'L3','2027-09-01',300)")
    c.execute("INSERT INTO movement(medical_id,date,type,quantity,lot_no) VALUES (1,'2026-11-01','in',400,'L1'),(1,'2026-11-20','out',10,'L1')")
    c.execute("INSERT INTO movement_alloc(movement_id,batch_id,qty) VALUES (2,1,10)")
    # bills: 2025 and 2026, paid / partially paid / unpaid, one already has payment rows
    bills = [
        (1, "2025-12-20", "Consultation", 1500.0, 1, 1500.0),
        (2, "2026-01-11", "Consultation + FNS", 2350.0, 0, 1350.0),
        (3, "2026-02-03", "Consultation", 1500.0, 0, 500.0),
        (1, "2026-03-15", "Admission 3 jours", 12000.0, 0, 0.0),
        (4, "2026-03-16", "Consultation + Glycémie", 1650.0, 1, 1650.0),
    ]
    for pid, d, desc, amount, paid, paid_amount in bills:
        c.execute(
            "INSERT INTO bill(patient_id,date,description,amount,paid,paid_amount) VALUES (?,?,?,?,?,?)",
            (pid, d, desc, amount, paid, paid_amount),
        )
        c.execute("INSERT INTO bill_item(bill_id,description,qty,unit_price) VALUES (?,?,1,?)", (pid, desc, amount))
    # bill 1 already has its payment recorded (v7 cash desk)
    c.execute("INSERT INTO payment(bill_id,date,amount,method,username) VALUES (1,'2025-12-20',1500,'cash','accueil')")
    c.execute("INSERT INTO payment(bill_id,date,amount,method,username) VALUES (2,'2026-01-11',1350,'cash','accueil')")
    # legacy audit rows (no hash columns yet)
    c.execute("INSERT INTO audit(ts,username,action,entity,record_id,detail) VALUES ('2026-03-15 09:12:00','admin','insert','patient',1,'')")
    c.execute("INSERT INTO audit(ts,username,action,entity,record_id,detail) VALUES ('2026-03-16 10:02:00','accueil','login','user',3,'')")


def build(path: str, duplicates: bool) -> None:
    if os.path.exists(path):
        os.remove(path)
    db = sqlite3.connect(path)
    db.execute("PRAGMA foreign_keys = ON")
    for sql in SCHEMA_V7:
        db.execute(sql)
    seed(db.cursor(), duplicates)
    db.execute("PRAGMA user_version = 7")
    db.commit()
    db.close()
    print(f"wrote {path}")


if __name__ == "__main__":
    out = sys.argv[1] if len(sys.argv) > 1 else "test/fixtures"
    os.makedirs(out, exist_ok=True)
    build(os.path.join(out, "v7.db"), duplicates=False)
    build(os.path.join(out, "v7_duplicates.db"), duplicates=True)
