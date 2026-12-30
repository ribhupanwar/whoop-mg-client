"""RE V3 integration, clean-room R26 morphology, IPA parity, and protocol tests."""

from __future__ import annotations

import json
import math
import pathlib
import sqlite3
import struct
import unittest

from whoop.constants import Command, CommandResult
from whoop.data_range import DATA_RANGE_BODY_LEN, decode_data_range_response
from whoop.packets import decode_command_response, decode_type40
from whoop.research_r26_morphology import (
    DEFAULT_MAX_TEMPLATE_MSE,
    MORPHOLOGY_POINTS,
    MorphologyHysteresisGate,
    assess_window_morphology,
    estimate_autocorr_pulse_bpm,
    peak_normalize_beat,
    resample_secant_detrended_beat,
)

IPA_FIXTURES = (
    pathlib.Path(__file__).resolve().parent.parent
    / "tools"
    / "research"
    / "re_v3_ipa_parity_fixtures.json"
)


def _f32(x: float) -> float:
    return struct.unpack("<f", struct.pack("<f", x))[0]


def _pack_ex_9ch_row(
    v0: list[float], v1: list[float], v2: list[float]
) -> list[float]:
    """Reference clean-room parity helper for WHOOP 5.83.0 0x106ac0428..0x106ac0564."""
    v0f = [_f32(x) for x in v0]
    v1f = [_f32(x) for x in v1]
    v2f = [_f32(x) for x in v2]
    n0 = _f32(math.sqrt(sum(_f32(a * a) for a in v0f)))
    n2 = _f32(math.sqrt(sum(_f32(a * a) for a in v2f)))
    dot01 = _f32(sum(_f32(a * b) for a, b in zip(v0f, v1f)))
    return [v0f[0], v0f[1], v0f[2], v2f[0], v2f[1], v2f[2], n0, n2, dot01]


def _resolve_bounded_jitter_gap(
    conn: sqlite3.Connection,
    device: str,
    seq: int,
    lower_unix: int,
    lower_subsec: int,
    upper_unix: int,
    upper_subsec: int,
) -> bytes | None:
    """Python parity mirror of HistoryDatabase.commitBurst boundedLookup branch."""
    if not (upper_unix > lower_unix and upper_unix - lower_unix <= 4_096):
        return None
    rows = conn.execute(
        "SELECT unix, subsec_q15, inner FROM history_sequence_evidence "
        "WHERE device = ? AND sequence = ? AND unix > ? AND unix < ?",
        (device, seq, lower_unix, upper_unix),
    ).fetchall()
    lower = (lower_unix, lower_subsec)
    upper = (upper_unix, upper_subsec)
    matches = {
        inner
        for u, s, inner in rows
        if lower < (u, s) < upper
    }
    return next(iter(matches)) if len(matches) == 1 else None


class TestReV3R26Morphology(unittest.TestCase):
    def test_secant_detrend_and_zero_sum_quirk_fixed(self) -> None:
        flat = [100.0] * 25
        beat = resample_secant_detrended_beat(flat, 0, 24, MORPHOLOGY_POINTS)
        self.assertIsNotNone(beat)
        assert beat is not None
        self.assertEqual(len(beat), 25)
        self.assertTrue(all(v == 0.0 for v in beat))
        # Firmware 0x691ba..0x691d6 returned 1 here; clean-room strictly rejects!
        self.assertIsNone(peak_normalize_beat(beat))
        self.assertIsNone(peak_normalize_beat([-1.0, -2.0, -0.5]))
        self.assertIsNone(peak_normalize_beat([0.0, float("nan"), 1.0]))

    def test_clean_pulse_accepted_and_noise_or_motion_rejected(self) -> None:
        # 8 seconds @ 25 Hz of clean ~60 bpm (25-sample period) PPG-like wave
        clean = [
            1000.0 - 250.0 * math.sin(2.0 * math.pi * i / 25.0) + 0.5 * i
            for i in range(200)
        ]
        res = assess_window_morphology(clean, accel_g=0.01, check_rails=False)
        self.assertTrue(res.accepted)
        self.assertEqual(res.reason, "accepted")
        self.assertIsNotNone(res.median_template_mse)
        assert res.median_template_mse is not None
        self.assertLessEqual(res.median_template_mse, DEFAULT_MAX_TEMPLATE_MSE)

        # Motion gate (> 0.03 g)
        mres = assess_window_morphology(clean, accel_g=0.05, check_rails=False)
        self.assertFalse(mres.accepted)
        self.assertEqual(mres.reason, "motion_gate")

        # Strongly distorted morphology (alternating shape) fails template MSE
        distorted = [
            1000.0 - (250.0 * math.sin(2.0 * math.pi * i / 25.0) if (i // 25) % 2 == 0 else 250.0 * math.cos(2.0 * math.pi * i / 25.0) ** 3)
            for i in range(200)
        ]
        dres = assess_window_morphology(distorted, accel_g=0.01, check_rails=False)
        self.assertFalse(dres.accepted)
        self.assertEqual(dres.reason, "template_mse_high")

        # Autocorr pulse recovery on clean 60 bpm detrended wave (with linear drift)
        bpm, corr = estimate_autocorr_pulse_bpm(clean)
        self.assertIsNotNone(bpm)
        assert bpm is not None
        self.assertAlmostEqual(bpm, 60.0, delta=0.5)
        self.assertGreater(corr, 0.9)

    def test_nonfinite_morphology_configuration_fails_closed(self) -> None:
        clean = [1000.0 + 100.0 * math.cos(2.0 * math.pi * i / 25.0) for i in range(200)]
        baseline = assess_window_morphology(clean)
        self.assertTrue(baseline.accepted)
        self.assertEqual(
            assess_window_morphology(clean, max_template_mse=DEFAULT_MAX_TEMPLATE_MSE,
                                     max_beat_span_cv=None, max_beat_amp_cv=None),
            baseline,
        )
        for name in ("max_template_mse", "motion_gate_g", "max_beat_span_cv", "max_beat_amp_cv"):
            for value in (float("nan"), float("inf"), -float("inf"), -1.0):
                with self.subTest(name=name, value=value):
                    result = assess_window_morphology(clean, **{name: value})
                    self.assertFalse(result.accepted)
                    self.assertEqual(result.reason, "invalid_configuration")

    def test_hysteresis_20_40_gate(self) -> None:
        gate = MorphologyHysteresisGate(enter_count=20, latch_count=40)
        outputs = [gate.update(True) for _ in range(19)]
        self.assertFalse(any(outputs))
        self.assertTrue(gate.update(True))  # 20th pass enters
        self.assertFalse(gate.update(False))  # single fail drops before latch=40
        for _ in range(39):
            gate.update(True)
        self.assertTrue(gate.update(True))  # 40th latches
        self.assertTrue(gate.update(False))  # hold absorbs fail


class TestReV3IpaParityFixtures(unittest.TestCase):
    def test_9ch_and_11ch_clean_room_parity(self) -> None:
        data = json.loads(IPA_FIXTURES.read_text(encoding="utf-8"))
        for row in data["ex_9ch_pack_contract"]["sample_rows"]:
            got = _pack_ex_9ch_row(row["v0"], row["v1"], row["v2"])
            exp = [_f32(x) for x in row["expected_row_9"]]
            for a, b in zip(got, exp):
                self.assertAlmostEqual(a, b, places=6)

        norm = data["rep_11ch_norm_contract"]["sample_row"]
        got_norm = [
            _f32((_f32(x) - _f32(m)) / _f32(s))
            for x, m, s in zip(norm["x"], norm["mean"], norm["std"])
        ]
        for a, b in zip(got_norm, norm["expected"]):
            self.assertAlmostEqual(a, b, places=6)


class TestReV3ProtocolSchemasAndBurstMirror(unittest.TestCase):
    def test_data_range_all_zero_failure_and_capacity_invariant(self) -> None:
        zero_body = bytes([1]) + bytes(DATA_RANGE_BODY_LEN - 1)
        dr = decode_data_range_response(zero_body)
        assert dr is not None
        self.assertTrue(dr.is_valid_revision)
        self.assertTrue(dr.is_all_zero_failure)
        self.assertFalse(dr.is_empty)
        self.assertFalse(dr.has_valid_ring_geometry)
        self.assertFalse(dr.has_zero_backlog)
        self.assertIsNone(dr.validated_pages_behind)
        self.assertFalse(dr.has_consistent_free_records)

        # Matches real MG wire shape: total=131072, wr-tr=12, used=180, free=1965900
        body = struct.pack(
            "<B8I8I",
            1, 98944, 98914, 98926, 98914, 25, 131072, 180, 1965900,
            1797000000, 0, 1797001000, 0, 1797001000, 0, 1797002000, 0,
        )
        ok_dr = decode_data_range_response(body)
        assert ok_dr is not None
        self.assertTrue(ok_dr.is_valid_revision)
        self.assertFalse(ok_dr.is_all_zero_failure)
        self.assertEqual(ok_dr.expected_free_records, 1965900)
        self.assertTrue(ok_dr.has_consistent_free_records)

        resp = decode_command_response(
            bytes([0x24, 1, Command.GET_DATA_RANGE, 1, CommandResult.SUCCESS]) + body
        )
        assert resp is not None
        self.assertTrue(resp.decoded["revision_supported"])
        self.assertFalse(resp.decoded["is_all_zero_failure"])

    def test_0x54_and_0x97_and_type40_direct_ms(self) -> None:
        for b0, b3, exp_sup, exp_on in [
            (1, 1, True, True),
            (1, 0, True, False),
            (1, 2, True, None),
            (2, 1, False, None),
        ]:
            inner = bytes([0x24, 1, Command.GET_BODY_LOCATION_AND_STATUS, 1, CommandResult.SUCCESS, b0, 0, 255, b3])
            resp = decode_command_response(inner)
            assert resp is not None
            self.assertEqual(resp.decoded["revision_supported"], exp_sup)
            self.assertEqual(resp.decoded["on_body"], exp_on)
            self.assertEqual(resp.decoded["location_raw"], b3)

        body97 = bytearray(28)
        body97[0] = 1
        body97[1] = 1
        body97[8:12] = b"PACK"
        struct.pack_into("<H", body97, 24, 402)
        body97[26] = 12
        body97[27] = 1
        resp97 = decode_command_response(
            bytes([0x24, 2, Command.GET_BATTERY_PACK_INFO, 2, CommandResult.SUCCESS]) + bytes(body97)
        )
        assert resp97 is not None
        self.assertEqual(resp97.decoded["charge_raw"], 402)

        # Direct ms verified across 8,690/8,691 MG rev-2 Type-40/R18 overlaps
        t40 = bytes.fromhex("28029e39fb6acc6c5702b202a802000000000100")
        reading = decode_type40(t40)
        assert reading is not None
        self.assertEqual(reading.rr_ms, (690, 680))

    def test_bounded_subsec_jitter_gap_resolution_mirror(self) -> None:
        conn = sqlite3.connect(":memory:")
        conn.execute(
            "CREATE TABLE history_sequence_evidence "
            "(device TEXT, sequence INTEGER, unix INTEGER, subsec_q15 INTEGER, inner BLOB)"
        )
        # Reproduces the exact stuck SQLite pattern (4259 -> 4587 Q15 jitter)
        conn.execute(
            "INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?, ?)",
            ("band-a", 3300935, 1797917353, 4587, b"good"),
        )
        self.assertEqual(
            _resolve_bounded_jitter_gap(conn, "band-a", 3300935, 1797917318, 4259, 1797917358, 4587),
            b"good",
        )
        # Out-of-window timestamp rejected
        self.assertIsNone(
            _resolve_bounded_jitter_gap(conn, "band-a", 3300935, 1797917354, 4259, 1797917358, 4587)
        )
        # Ambiguous duplicate payload inside same window rejected
        conn.execute(
            "INSERT INTO history_sequence_evidence VALUES (?, ?, ?, ?, ?)",
            ("band-a", 3300935, 1797917354, 4259, b"conflict"),
        )
        self.assertIsNone(
            _resolve_bounded_jitter_gap(conn, "band-a", 3300935, 1797917318, 4259, 1797917358, 4587)
        )


if __name__ == "__main__":
    unittest.main()
