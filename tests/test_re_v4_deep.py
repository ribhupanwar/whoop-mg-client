"""RE V4 tests: hardened boundedLookup mirror, R26 morphology CV gates, 50.41.1.0 contracts."""

from __future__ import annotations

import json
import math
import pathlib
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
        "SELECT unix, inner FROM history_sequence_evidence "
        "WHERE device = ? AND sequence = ? AND unix >= ? AND unix <= ?",
        (device, seq, lower_unix, upper_unix),
    ).fetchall()
    lower = (lower_unix, lower_subsec)
    upper = (upper_unix, upper_subsec)
    bounded_identities = 0
    saw_in_window = False
    matches: set[bytes] = set()
    for row_unix, payload in rows:
        if len(payload) < 13 or payload[0] != 0x2F:
            saw_in_window = True
            bounded_identities += 1
            continue
        ver = payload[1]
        rec_seq = struct.unpack_from("<I", payload, 3)[0]
        rec_unix = struct.unpack_from("<I", payload, 7)[0]
        rec_sub = struct.unpack_from("<H", payload, 11)[0]
        if ver != 18 or rec_unix != row_unix:
            if (lower < (rec_unix, rec_sub) < upper) or (lower_unix < row_unix < upper_unix):
                saw_in_window = True
                bounded_identities += 1
            continue
        if not (lower < (rec_unix, rec_sub) < upper):
            continue
        saw_in_window = True
        bounded_identities += 1
        if len(payload) == 112 and rec_seq == seq and stored_by_unix.get(rec_unix) == payload:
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

    def test_corrupt_mixed_rev_and_stale_checkpoint_fail_closed(self) -> None:
        conn = self._new_db()
        p_ok = _make_v18_blob(200, 1797917320, 4400, hr=72)
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 200, 1797917320, p_ok))
        # Corrupt row inside [lowerUnix, upperUnix] must fail closed
        conn.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 200, 1797917320, b"\xDE\xAD\xBE\xEF"))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn, "band-a", 200, 1797917318, 4259, 1797917358, 4587, {1797917320: p_ok}
            )
        )
        # Non-V18 row inside window must fail closed
        conn2 = self._new_db()
        p_r26 = bytearray(_make_v18_blob(201, 1797917320, 4400, hr=72))
        p_r26[1] = 26
        p_ok2 = _make_v18_blob(201, 1797917320, 4400, hr=72)
        conn2.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 201, 1797917320, p_ok2))
        conn2.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 201, 1797917320, bytes(p_r26)))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn2, "band-a", 201, 1797917318, 4259, 1797917358, 4587, {1797917320: p_ok2}
            )
        )
        # Mismatched SQL unix column vs decoded header.unix inside window fails closed
        conn3 = self._new_db()
        conn3.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 202, 1797917325, _make_v18_blob(202, 1797917320, 4400, hr=72)))
        self.assertIsNone(
            _hardened_bounded_lookup(
                conn3, "band-a", 202, 1797917318, 4259, 1797917358, 4587, {1797917320: _make_v18_blob(202, 1797917320, 4400, hr=72)}
            )
        )
        # Mirror requireAdvance checkpoint guard (PR #693 consolidation)
        conn.execute("CREATE TABLE cp (id INTEGER PRIMARY KEY, seq INTEGER, token TEXT)")
        conn.execute("INSERT INTO cp VALUES (1, 5, 'tok-5')")
        cur = conn.execute(
            "INSERT INTO cp VALUES (1, ?, ?) ON CONFLICT(id) DO UPDATE SET seq = excluded.seq, token = excluded.token "
            "WHERE excluded.seq > cp.seq OR (? = 0 AND excluded.seq = cp.seq)",
            (5, "tok-stale", 1),
        )
        self.assertEqual(cur.rowcount, 0)
        self.assertEqual(conn.execute("SELECT token FROM cp WHERE id = 1").fetchone()[0], "tok-5")

        # Mirror PR #693 mixedRevisionEvidenceUnix lookup: unique passes, 2 rows fail closed
        def mixed_lookup(c: sqlite3.Connection, device: str, seq: int, target_u: int, lo_s: int, hi_s: int, stored: dict[int, bytes]) -> bytes | None:
            rows = c.execute(
                "SELECT inner FROM history_sequence_evidence WHERE device = ? AND sequence = ? AND unix = ?",
                (device, seq, target_u),
            ).fetchall()
            identities = 0
            found: set[bytes] = set()
            for (payload,) in rows:
                identities += 1
                if len(payload) == 112 and payload[0] == 0x2F and payload[1] == 18:
                    r_seq = struct.unpack_from("<I", payload, 3)[0]
                    r_u = struct.unpack_from("<I", payload, 7)[0]
                    r_s = struct.unpack_from("<H", payload, 11)[0]
                    if r_seq == seq and r_u == target_u and r_s in (lo_s, hi_s) and stored.get(r_u) == payload:
                        found.add(payload)
            if identities != 1:
                return None
            return next(iter(found)) if len(found) == 1 else None

        cm = self._new_db()
        mp1 = _make_v18_blob(300, 1797917321, 4259, hr=64)
        mp2 = _make_v18_blob(300, 1797917321, 4587, hr=65)
        cm.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 300, 1797917321, mp1))
        self.assertEqual(mixed_lookup(cm, "band-a", 300, 1797917321, 4259, 4587, {1797917321: mp1}), mp1)
        cm.execute("INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?)", ("band-a", 300, 1797917321, mp2))
        self.assertIsNone(mixed_lookup(cm, "band-a", 300, 1797917321, 4259, 4587, {1797917321: mp1}))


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

    def test_firmware_605c0_spo2_mutual_exclusion_fallback_and_sentinels(self) -> None:
        def spo2_605c0(ratio_r: float, sat_or_fault: bool, motion_g: float, zero_ac: bool) -> tuple[int, int]:
            # Mirrors maverick-50.41.1.0.bin 0x60752..0x60864
            b1 = 0x04 if sat_or_fault else 0
            b0 = 0x08 if motion_g > 0.03 else 0
            if b1 != 0:
                b0 = 0  # 0x60800..0x60794: 0x04 supersedes 0x08
                return 0, b1
            if zero_ac:
                return 98, b0  # 0x60814..0x6085a: fallback 98% (0x62), status 0 if still
            raw = int(max(0.0, min(255.0, 110.6 - 18.9 * ratio_r)))
            if raw <= 69:
                return 1, b0
            if 101 <= raw <= 103:
                return 2, b0
            if raw >= 104:
                return 3, b0
            return raw, b0

        self.assertEqual(spo2_605c0(0.67, True, 0.2, False), (0, 0x04))
        self.assertEqual(spo2_605c0(0.67, False, 0.0, True), (98, 0))
        self.assertEqual(spo2_605c0(0.666, False, 0.01, False), (98, 0))
        self.assertEqual(spo2_605c0(2.5, False, 0.01, False), (1, 0))
        self.assertEqual(spo2_605c0(0.45, False, 0.01, False), (2, 0))
        self.assertEqual(spo2_605c0(0.1, False, 0.01, False), (3, 0))

    def test_ipa_presets_and_preproc_fixture_geometry(self) -> None:
        fixture_path = (
            pathlib.Path(__file__).resolve().parent.parent
            / "tools"
            / "research"
            / "re_v4_ipa_presets_and_preproc_fixtures.json"
        )
        fx = json.loads(fixture_path.read_text(encoding="utf-8"))
        pc = fx["preproc_config_defaults"]
        self.assertEqual(pc["repHz"], 50)
        self.assertEqual(pc["repWindowSamples"] / pc["repHz"], 6.0)
        self.assertEqual(pc["repStrideSamples"] / pc["repHz"], 0.2)
        self.assertEqual(pc["clsWindowSamples"] / pc["repHz"], 2.0)
        self.assertEqual(pc["clsHopSamples"] / pc["repHz"], 0.5)
        self.assertEqual(fx["model_input_shapes"]["ActivityClassifierCoreML"], [1, 100, 9])
        self.assertEqual(fx["model_input_shapes"]["RepDetectorKernel"], [1, 300, 11])

        by_name = {p["name"]: p for p in fx["sensor_frame_presets"]}
        self.assertEqual(len(by_name), 8)
        for p in by_name.values():
            self.assertEqual(p["accelMap"], [0, 1, 2])
            self.assertEqual(p["gyroMap"], [0, 1, 2])
            self.assertTrue(all(v in (-1, 1) for v in p["accelSigns"]))
            self.assertTrue(all(v in (-1, 1) for v in p["gyroSigns"]))

        # 180-deg forearm rotation: left_top_w -> left_bottom_w flips Y and Z
        ltw = by_name["whoop_left_top_w"]
        lbw = by_name["whoop_left_bottom_w"]
        self.assertEqual(lbw["accelSigns"], [ltw["accelSigns"][0], -ltw["accelSigns"][1], -ltw["accelSigns"][2]])
        self.assertEqual(lbw["gyroSigns"], [ltw["gyroSigns"][0], -ltw["gyroSigns"][1], -ltw["gyroSigns"][2]])
        # Exact sagittal YZ mirror (x -> -x): polar accel flips X; axial gyro flips Y & Z
        for side_top, side_r in (("whoop_left_top_w", "whoop_right_top_w"), ("whoop_left_bottom_w", "whoop_right_bottom_w")):
            lw, rw = by_name[side_top], by_name[side_r]
            self.assertEqual(rw["accelSigns"], [-lw["accelSigns"][0], lw["accelSigns"][1], lw["accelSigns"][2]])
            self.assertEqual(rw["gyroSigns"], [lw["gyroSigns"][0], -lw["gyroSigns"][1], -lw["gyroSigns"][2]])
        # Same for right_top_w -> right_bottom_w 180-deg forearm rotation
        rtw, rbw = by_name["whoop_right_top_w"], by_name["whoop_right_bottom_w"]
        self.assertEqual(rbw["accelSigns"], [rtw["accelSigns"][0], -rtw["accelSigns"][1], -rtw["accelSigns"][2]])
        self.assertEqual(rbw["gyroSigns"], [rtw["gyroSigns"][0], -rtw["gyroSigns"][1], -rtw["gyroSigns"][2]])


if __name__ == "__main__":
    unittest.main()
