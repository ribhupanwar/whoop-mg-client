"""RE V4 tests: hardened boundedLookup mirror, R26 morphology CV gates, 50.41.1.0 contracts."""

from __future__ import annotations

import math
import sqlite3
import struct
import unittest

from whoop.research_r26_morphology import assess_window_morphology


def _make_v18_blob(seq: int, unix: int, subsec_q15: int, hr: int = 70) -> bytes:
    b = bytearray(112)
    b[0] = 0x2F
    b[1] = 18
    b[2] = 0x80
    struct.pack_into("<I", b, 3, seq & 0xFFFFFFFF)
    struct.pack_into("<I", b, 7, unix & 0xFFFFFFFF)
    struct.pack_into("<H", b, 11, subsec_q15 & 0xFFFF)
    b[14] = hr
    return bytes(b)


def _hardened_bounded_lookup(
    conn: sqlite3.Connection,
    device: str,
    seq: int,
    lower_unix: int,
    lower_subsec: int,
    upper_unix: int,
    upper_subsec: int,
    stored_by_unix: dict[int, bytes],
) -> bytes | None:
    """Exact Python mirror of hardened HistoryDatabase.commitBurst boundedLookup."""
    if not (upper_unix > lower_unix and upper_unix - lower_unix <= 4_096):
        return None
    rows = conn.execute(
        "SELECT inner FROM history_sequence_evidence "
        "WHERE device = ? AND sequence = ? AND unix >= ? AND unix <= ?",
        (device, seq, lower_unix, upper_unix),
    ).fetchall()
    lower = (lower_unix, lower_subsec)
    upper = (upper_unix, upper_subsec)
    bounded_identities = 0
    saw_in_window = False
    matches: set[bytes] = set()
    for (payload,) in rows:
        if len(payload) != 112 or payload[0] != 0x2F or payload[1] != 18:
            continue
        rec_seq = struct.unpack_from("<I", payload, 3)[0]
        rec_unix = struct.unpack_from("<I", payload, 7)[0]
        rec_sub = struct.unpack_from("<H", payload, 11)[0]
        if not (lower < (rec_unix, rec_sub) < upper):
            continue
        saw_in_window = True
        bounded_identities += 1
        if rec_seq == seq and stored_by_unix.get(rec_unix) == payload:
            matches.add(payload)
    if saw_in_window and bounded_identities != 1:
        return None
    return next(iter(matches)) if len(matches) == 1 else None


def _pack_optical_status_58038(
    ch: int, b20: int, b24: int, b1c: int, f21c: int, f21e: int, f21d: int, f21f: int
) -> int:
    """Exact bit-packing verified in maverick-50.41.1.0.bin 0x58038..0x5808a."""
    out = (ch & 0x3)
    out |= ((b20 << 4) & 0x30)
    out |= ((b24 << 6) & 0xC0)
    out |= ((b1c << 8) & 0xF00)
    out |= ((f21c & 1) << 12)
    out |= ((f21e & 1) << 13)
    out |= ((f21d & 1) << 14)
    out |= ((f21f & 1) << 15)
    return out & 0xFFFF


class TestReV4HardenedBoundedLookup(unittest.TestCase):
    def _new_db(self) -> sqlite3.Connection:
        conn = sqlite3.connect(":memory:")
        conn.execute(
            "CREATE TABLE history_sequence_evidence "
            "(device TEXT, sequence INTEGER, unix INTEGER, inner BLOB, "
            "PRIMARY KEY(device, sequence, unix, inner))"
        )
        return conn

    def test_boundary_second_subsec_jitter_and_conflict_rejection(self) -> None:
        conn = self._new_db()
        # Same integer second as lower_unix, strictly greater subsec_q15 -> resolved!
        p_ok = _make_v18_blob(3300915, 1797917318, 4400, hr=95)
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 3300915, 1797917318, p_ok))
        got = _hardened_bounded_lookup(
            conn, "band-a", 3300915, 1797917318, 4259, 1797917358, 4587, {1797917318: p_ok}
        )
        self.assertEqual(got, p_ok)

        # Second in-window row with mismatched history_sample MUST still block completion
        p_bad = _make_v18_blob(3300915, 1797917325, 4259, hr=0)
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 3300915, 1797917325, p_bad))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn, "band-a", 3300915, 1797917318, 4259, 1797917358, 4587, {1797917318: p_ok}
            )
        )

    def test_corrupted_pk_record_index_rejected(self) -> None:
        conn = self._new_db()
        p_wrong_seq = _make_v18_blob(999, 1797917333, 4259, hr=95)
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 3300915, 1797917333, p_wrong_seq))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn, "band-a", 3300915, 1797917318, 4259, 1797917358, 4587, {1797917333: p_wrong_seq}
            )
        )

    def test_identical_payload_multiple_timestamps_and_interrupted_tx(self) -> None:
        conn = self._new_db()
        p1 = _make_v18_blob(100, 1797000010, 0, hr=60)
        p2 = _make_v18_blob(100, 1797000020, 0, hr=60)
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 100, 1797000010, p1))
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 100, 1797000020, p2))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn, "band-a", 100, 1797000000, 0, 1797000030, 0, {1797000010: p1, 1797000020: p2}
            )
        )
        # Missing record
        self.assertIsNone(
            _hardened_bounded_lookup(conn, "band-a", 101, 1797000000, 0, 1797000030, 0, {})
        )
        # Rollback preserves committed prior state
        conn.commit()
        conn.execute("BEGIN")
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 102, 1797000015, _make_v18_blob(102, 1797000015, 0)))
        conn.rollback()
        self.assertEqual(conn.execute("SELECT COUNT(*) FROM history_sequence_evidence WHERE sequence=102").fetchone()[0], 0)


class TestReV4R26MorphologyV2AndFirmwareContracts(unittest.TestCase):
    def test_amp_and_span_cv_reject_erratic_amplitude_beats(self) -> None:
        clean = [1000.0 - 250.0 * math.sin(2.0 * math.pi * i / 25.0) for i in range(200)]
        ok = assess_window_morphology(
            clean, accel_g=0.01, max_template_mse=0.03, max_beat_span_cv=0.42, max_beat_amp_cv=0.72, check_rails=False
        )
        self.assertTrue(ok.accepted)
        self.assertIsNotNone(ok.beat_span_cv)
        self.assertIsNotNone(ok.beat_amp_cv)

        # Same shape per beat, wildly varying amplitude -> rejected by amp CV!
        amps = [800.0, 800.0, 40.0, 40.0, 40.0, 40.0, 40.0, 40.0]
        erratic = [
            1000.0 - amps[i // 25] * math.sin(2.0 * math.pi * i / 25.0)
            for i in range(200)
        ]
        bad = assess_window_morphology(
            erratic, accel_g=0.01, max_template_mse=0.03, max_beat_span_cv=0.42, max_beat_amp_cv=0.72, check_rails=False
        )
        self.assertFalse(bad.accepted)
        self.assertEqual(bad.reason, "beat_amp_cv_high")

        # Same shape per beat, wildly varying beat intervals -> rejected by span CV!
        spans = [14, 14, 14, 14, 38, 38, 38, 38]
        span_var = [
            1000.0 - 250.0 * math.sin(2.0 * math.pi * j / s)
            for s in spans
            for j in range(s)
        ]
        bad_span = assess_window_morphology(
            span_var, accel_g=0.01, max_template_mse=0.03, max_beat_span_cv=0.42, max_beat_amp_cv=0.72, check_rails=False
        )
        self.assertFalse(bad_span.accepted)
        self.assertEqual(bad_span.reason, "beat_span_cv_high")

    def test_firmware_58038_optical_status_word_bit_packing(self) -> None:
        # Channel 2, led_current=12 (0x0c), sat bit f21e=1 (bit 13 = 0x2000) -> 0x2C02
        self.assertEqual(_pack_optical_status_58038(2, 0, 0, 0x0C, 0, 1, 0, 0), 0x2C02)
        # Channel 0, b20=1 (bit 4), b24=2 (bit 7), led=11 (0x0b) -> 0x0B90
        self.assertEqual(_pack_optical_status_58038(0, 1, 2, 0x0B, 0, 0, 0, 0), 0x0B90)

    def test_firmware_100ae914_clamp_bounds_30_to_210_bpm(self) -> None:
        def clamp_100ae914(val: float) -> float:
            return min(210.0, max(30.0, val))

        self.assertEqual(clamp_100ae914(12.5), 30.0)
        self.assertEqual(clamp_100ae914(72.0), 72.0)
        self.assertEqual(clamp_100ae914(245.0), 210.0)


if __name__ == "__main__":
    unittest.main()
