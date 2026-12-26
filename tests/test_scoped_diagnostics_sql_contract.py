"""Portable execution of the actual SQLite projection statements used by
ScopedDiagnostics.swift.

This exercises the source query, boundary and fresh-page contract with synthetic
records. Native Swift tests separately exercise controls, structured parsing,
cancellation and ZIP publication; this is not a native execution claim.
"""
from contextlib import closing
from pathlib import Path
import re
import sqlite3
import tempfile
import unittest


SWIFT = (Path(__file__).resolve().parents[1] / "ios/Strap/Analysis/ScopedDiagnostics.swift").read_text()


def actual_projection_contract():
    body = re.search(r"static let timestampColumns:.*?= \[(.*?)\n    \]", SWIFT, re.S).group(1)
    tables = re.findall(r'\("([a-z_]+)", "([a-z_]+)"\)', body)
    sql = re.search(r'try execute\("(CREATE TABLE main\..*?FROM retained\..*?WHERE .*?)"\)', SWIFT).group(1)
    if not tables:
        raise AssertionError("Scoped projection table contract missing")
    return tables, sql


class TestScopedDiagnosticSQLContract(unittest.TestCase):
    def test_actual_query_copies_only_half_open_rows_and_never_opaque_pages(self):
        tables, query = actual_projection_contract()
        self.assertIn(("history_sample", "unix"), tables)
        self.assertIn(("revision_evidence", "epoch"), tables)
        self.assertNotIn(("history_meta", "unix"), tables)
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "original history.sqlite"
            target = Path(tmp) / "projected.sqlite"
            with closing(sqlite3.connect(source)) as src, src:
                src.execute("PRAGMA journal_mode=WAL")
                src.execute("PRAGMA wal_autocheckpoint=0")
                for table, stamp in tables:
                    src.execute(f"CREATE TABLE {table}({stamp} INTEGER, payload BLOB)")
                    src.executemany(f"INSERT INTO {table} VALUES (?,?)", [
                        (99, b"UNRELATED_BEFORE"),
                        (100, b"FIRST_IN_SCOPE"),
                        (199, b"LAST_IN_SCOPE"),
                        (200, b"UNRELATED_AFTER"),
                    ])
                src.execute("CREATE TABLE history_meta(key TEXT, value TEXT)")
                src.execute("INSERT INTO history_meta VALUES ('x','UNRELATED_OPAQUE_CACHE')")
                src.commit()
                with closing(sqlite3.connect(target, uri=True)) as dst, dst:
                    dst.execute("ATTACH DATABASE ? AS retained", (source.as_uri() + "?mode=ro",))
                    dst.execute("BEGIN")
                    dst.execute("SELECT name FROM retained.sqlite_master WHERE type='table'").fetchall()
                    for table, stamp in tables:
                        statement = query.replace(r"\(table)", table).replace(r"\(timestamp)", stamp)
                        dst.execute(statement, (100, 200))
                        self.assertEqual(dst.execute(f"SELECT * FROM {table}").fetchall(),
                                         [(100, b"FIRST_IN_SCOPE"), (199, b"LAST_IN_SCOPE")])
                    self.assertIsNone(dst.execute("SELECT name FROM sqlite_master WHERE name='history_meta'").fetchone())
                    dst.commit()
                    self.assertEqual(dst.execute("PRAGMA integrity_check").fetchone(), ("ok",))
                    with self.assertRaises(sqlite3.OperationalError):
                        dst.execute("DELETE FROM retained.history_sample")
                with self.assertRaises(sqlite3.ProgrammingError):
                    dst.execute("SELECT 1")
                self.assertEqual(src.execute("SELECT COUNT(*) FROM history_sample").fetchone(), (4,))
                raw = target.read_bytes()
                for marker in (b"UNRELATED_BEFORE", b"UNRELATED_AFTER", b"UNRELATED_OPAQUE_CACHE"):
                    self.assertNotIn(marker, raw)
            with self.assertRaises(sqlite3.ProgrammingError):
                src.execute("SELECT 1")

    def test_empty_projection_keeps_schema_and_does_not_invent_rows(self):
        _, query = actual_projection_contract()
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "source.sqlite"
            target = Path(tmp) / "target.sqlite"
            with closing(sqlite3.connect(source)) as db, db:
                db.execute("CREATE TABLE history_sample(unix INTEGER PRIMARY KEY, payload BLOB)")
                db.execute("INSERT INTO history_sample VALUES(1, x'01')")
            with self.assertRaises(sqlite3.ProgrammingError):
                db.execute("SELECT 1")
            with closing(sqlite3.connect(target, uri=True)) as db, db:
                db.execute("ATTACH DATABASE ? AS retained", (source.as_uri() + "?mode=ro",))
                db.execute(query.replace(r"\(table)", "history_sample").replace(r"\(timestamp)", "unix"), (100, 200))
                self.assertEqual(db.execute("SELECT COUNT(*), MIN(unix), MAX(unix) FROM history_sample").fetchone(),
                                 (0, None, None))
                self.assertEqual(db.execute("SELECT COUNT(*) FROM retained.history_sample").fetchone(), (1,))
            with self.assertRaises(sqlite3.ProgrammingError):
                db.execute("SELECT 1")
