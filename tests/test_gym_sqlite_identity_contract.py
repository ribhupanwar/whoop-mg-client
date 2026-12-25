"""Actual SQLite witness of the native overflow identity persistence failure.

Use the production table/insert SQL, and model the old C -1 text bind's
documented truncation at the first NUL. The new text key encoding is a
portable reference; native tests exercise the actual Swift implementation.
"""
import base64
import re
import sqlite3
import unittest
from pathlib import Path


class GymSQLiteIdentityContract(unittest.TestCase):
    def setUp(self):
        source = (Path(__file__).resolve().parents[1] /
                  "ios/Strap/Band/HistoryDatabase.swift").read_text(encoding="utf-8")
        self.schema = re.search(
            r'try execute\("(CREATE TABLE IF NOT EXISTS shadow_gym_set_overflow [^"\n]+)"\)',
            source,
        ).group(1)
        self.insert = re.search(
            r'let insOverflow = try prepare\("(INSERT INTO shadow_gym_set_overflow [^"\n]+)"\)',
            source,
        ).group(1)
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.execute(self.schema)

    @staticmethod
    def key(session, set_id):
        return "id:v1:" + base64.b64encode(session.encode()).decode() + ":" + base64.b64encode(set_id.encode()).decode()

    def row(self, session, set_id, identity_key, value):
        return ("device", 1000, "bench_press", identity_key, value.encode(), session, set_id, 1, "r21")

    def test_old_nul_key_collision_and_nul_free_insert_retains_distinct_ids(self):
        old_insert = self.insert.replace("INSERT INTO", "INSERT OR REPLACE INTO", 1)
        for sid in ("set-a", "set-b"):
            truncated_key = ("sess" + "\0" + sid).split("\0", 1)[0]
            self.db.execute(old_insert, self.row("sess", sid, truncated_key, sid))
        self.assertEqual(self.db.execute("SELECT set_id FROM shadow_gym_set_overflow").fetchall(), [("set-b",)])
        self.db.execute("DELETE FROM shadow_gym_set_overflow")
        pairs = [("sess", "set-a"), ("sess", "set-b"), ("a\0b", "c"), ("a", "b\0c"),
                 ("a:b", "c"), ("a", "b:c")]
        keys = [self.key(*pair) for pair in pairs]
        self.assertEqual(len(set(keys)), len(pairs))
        for (session, sid), key in zip(pairs, keys):
            self.assertNotIn("\0", key)
            self.db.execute(self.insert, self.row(session, sid, key, sid))
        self.assertEqual(self.db.execute("SELECT COUNT(*) FROM shadow_gym_set_overflow").fetchone()[0], len(pairs))
        for session, sid in pairs:
            result = self.db.execute("SELECT set_id FROM shadow_gym_set_overflow WHERE session_id=? AND set_id=?", (session, sid)).fetchall()
            self.assertEqual(result, [(sid,)])

    def test_actual_python_writer_cross_reader_legacy_nul_and_atomicity(self):
        from whoop.gym_exercise_intelligence import (
            ExerciseKind, ExerciseSetSegment, persist_shadow_gym_sets,
            query_shadow_gym_sets,
        )
        def make(session, sid, start, reps, revision=1):
            return ExerciseSetSegment(start_unix=start, end_unix=start + 12,
                exercise=ExerciseKind.BENCH_PRESS, rep_count=reps, confidence=0.9,
                source="r21_primary_100hz", set_id=sid, session_id=session, revision=revision,
                provenance="r21_primary_100hz")

        with sqlite3.connect(":memory:") as conn:
            primary = make("00", "z", 1000.0, 5)
            a = make("a", "b\0c", 1000.1, 6)
            b = make("a\0b", "c", 1000.2, 7)
            persist_shadow_gym_sets(conn, "device", [primary, a, b])
            self.assertEqual({x.rep_count for x in query_shadow_gym_sets(conn, "device")}, {5, 6, 7})
            # Simulate remaining legacy Swift overflow rows with both truncated
            # metadata and a full embedded-NUL text slot; preserve JSON bytes.
            conn.execute("UPDATE shadow_gym_set_overflow SET identity_key=?, set_id=? WHERE identity_key=?",
                         ("a", "b", self.key(a.session_id, a.set_id)))
            conn.execute("UPDATE shadow_gym_set_overflow SET identity_key=?, session_id=? WHERE identity_key=?",
                         ("a\0legacy", "a", self.key(b.session_id, b.set_id)))
            conn.commit()
            self.assertEqual(len(query_shadow_gym_sets(conn, "device")), 3)
            moved = make("a", "b\0c", 3000, 8, 2)
            persist_shadow_gym_sets(conn, "device", [moved], authoritative=True)
            persist_shadow_gym_sets(conn, "device", [a], authoritative=True)
            retained = query_shadow_gym_sets(conn, "device")
            self.assertEqual({x.rep_count for x in retained}, {5, 7, 8})
            self.assertEqual([(x.start_unix, x.revision) for x in retained if x.set_id == a.set_id], [(3000, 2)])
            original = [conn.execute(f"SELECT * FROM {table} ORDER BY source,start_unix,exercise").fetchall()
                        for table in ("shadow_gym_set", "shadow_gym_set_overflow")]
            conn.execute("CREATE TRIGGER abort_overflow BEFORE INSERT ON shadow_gym_set_overflow BEGIN SELECT RAISE(ABORT,'synthetic'); END")
            with self.assertRaises(sqlite3.IntegrityError):
                persist_shadow_gym_sets(conn, "device", [make("new","set",1000.15,9)])
            after = [conn.execute(f"SELECT * FROM {table} ORDER BY source,start_unix,exercise").fetchall()
                     for table in ("shadow_gym_set", "shadow_gym_set_overflow")]
            self.assertEqual(after, original)

    def test_plain_insert_collision_rolls_back_scoped_delete(self):
        pairs = [("s", "a"), ("s", "b")]
        for session, sid in pairs:
            self.db.execute(self.insert, self.row(session, sid, self.key(session, sid), sid))
        self.db.commit()
        original = self.db.execute("SELECT * FROM shadow_gym_set_overflow ORDER BY identity_key").fetchall()
        with self.assertRaises(sqlite3.IntegrityError):
            with self.db:
                self.db.execute("DELETE FROM shadow_gym_set_overflow WHERE source=? AND start_unix=?", ("device", 1000))
                row = self.row("s", "a", self.key("s", "a"), "new")
                self.db.execute(self.insert, row)
                self.db.execute(self.insert, row)
        self.assertEqual(self.db.execute("SELECT * FROM shadow_gym_set_overflow ORDER BY identity_key").fetchall(), original)


if __name__ == "__main__":
    unittest.main()
