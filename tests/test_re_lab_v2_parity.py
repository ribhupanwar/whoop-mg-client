"""Research-only synthetic cross-project parity and firmware reference-contract tests.

Pins demonstrated missing contracts between external protocol references
(whoop-rs@5cd06bc2, OpenStrap/protocol@49bc6535, wearable5.0@dd60744e) and
unmodified STRAP production decoders, plus reference-firmware (50.41.1.0)
control-flow invariants verified offline with Capstone.

No production decoders, physiological algorithms, or proprietary model weights
are modified or included.
"""

from __future__ import annotations

import json
import math
import pathlib
import struct
import unittest

from whoop.data_range import DATA_RANGE_BODY_LEN, decode_data_range_response
from whoop.packets import decode_command_response, decode_type40
from whoop.records import V18_INNER_LEN, decode_spo2_candidate, decode_v18

FIXTURES_PATH = (
    pathlib.Path(__file__).resolve().parent.parent
    / "tools"
    / "research"
    / "re_lab_v2_parity_fixtures.json"
)


def _sim_spo2_50_41_1_0(
    *,
    other_flags: bool,
    motion_s17: float,
    hold_counter_in: int,
    zero_term: bool,
    extra_flag_mask: int = 0,
    estimated_pct: int = 96,
) -> tuple[int, int]:
    """Reference-firmware control-flow model for 50.41.1.0 0x60752..0x6085c."""
    slot0 = 0
    slot1 = 0
    hold = hold_counter_in
    if other_flags:
        slot1 = 0x04
        if motion_s17 > 0.03:
            slot0 = 0x08
        # 0x60800..0x60804 -> 0x6078e..0x60794: slot1 != 0 clears slot0 and resets hold=4
        hold = 4
        slot0 = 0
    else:
        if motion_s17 > 0.03:
            slot0 = 0x08
        if hold != 0:
            hold -= 1
            slot1 = 0x04
            slot0 = 0
    raw = 0x62 if zero_term else estimated_pct
    flag_or = slot0 | slot1 | extra_flag_mask
    if flag_or != 0:
        return flag_or, hold
    return raw, hold


def _detrend_25pt_50_41_1_0(buf: list[int], r6: int, r7: int) -> list[int]:
    """Endpoint-detrended 25-point resampling from 50.41.1.0 0x69260..0x6936c."""
    r7 = min(max(r7, 0), 99)
    r6 = min(max(r6, 0), 99)
    if r7 > 0 and buf[r7 - 1] > buf[r7]:
        r7 -= 1
    if r6 > 0 and buf[r6 - 1] > buf[r6]:
        r6 -= 1
    if r6 >= r7:
        return []
    out: list[int] = []
    span = float(r7 - r6)
    base = float(buf[r6])
    secant = float(buf[r7] - buf[r6])
    for i in range(25):
        pos = span * float(i) / 24.0
        lo = r6 + math.floor(pos)
        hi = r6 + math.ceil(pos)
        w_hi = math.ceil(pos) - pos
        interp = float(buf[hi]) * w_hi + float(buf[lo]) * (1.0 - w_hi)
        v_raw = round(interp - base)
        v_sec = round(secant * float(i) / 24.0)
        out.append(v_sec - v_raw)
    return out


def _mse_gate_50_41_1_0(vec25: list[int], recon25: list[float]) -> int:
    """Peak-normalization and MSE < 0.0005 gate from 50.41.1.0 0x69130..0x691e0."""
    mx = max([0, *vec25])
    if mx == 0:
        return 1  # 0x691ba..0x691d6 quirk: integer sum == 0 returns 1
    norm = [float(v) / float(mx) for v in vec25]
    mse = sum((a - b) ** 2 for a, b in zip(norm, recon25)) / 25.0
    return 1 if mse < 0.0005 else 0


class ReLabV2ParityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.data = json.loads(FIXTURES_PATH.read_text(encoding="utf-8"))

    def test_0x54_body_location_vs_on_body_mismatch(self) -> None:
        fx = self.data["fixtures"]["get_body_location_and_status_0x54_whoop5"]
        for case in fx["cases"]:
            inner = bytes.fromhex(case["inner_hex"])
            resp = decode_command_response(inner)
            self.assertIsNotNone(resp, case["name"])
            assert resp is not None
            # RE V3 preserves location_raw for backwards compatibility while adding
            # explicit revision_supported and boolean-gated on_body fields.
            self.assertEqual(resp.decoded["location_raw"], case["strap_current_location_raw"])
            if case["name"] == "on_body_true":
                self.assertEqual(resp.body, bytes([1, 0, 255, 1]))
                self.assertTrue(resp.decoded["revision_supported"])
                self.assertIs(resp.decoded["on_body"], True)
            elif case["name"] == "on_body_false":
                self.assertEqual(resp.body, bytes([1, 0, 255, 0]))
                self.assertTrue(resp.decoded["revision_supported"])
                self.assertIs(resp.decoded["on_body"], False)
            else:
                self.assertIsNone(resp.decoded["on_body"])

    def test_0x22_data_range_all_zero_failure_and_revision_gap(self) -> None:
        fx = self.data["fixtures"]["get_data_range_0x22_failure_and_revision"]
        zero_body = bytes([fx["all_zero_failure_body_rev"]]) + bytes(DATA_RANGE_BODY_LEN - 1)
        dr_zero = decode_data_range_response(zero_body)
        self.assertIsNotNone(dr_zero)
        assert dr_zero is not None
        self.assertTrue(dr_zero.is_all_zero_failure)
        self.assertFalse(dr_zero.has_valid_ring_geometry)
        self.assertFalse(dr_zero.is_empty)
        self.assertFalse(dr_zero.has_zero_backlog)
        self.assertIsNone(dr_zero.validated_pages_behind)
        self.assertEqual(dr_zero.total_pages, 0)
        self.assertEqual(dr_zero.free_records, 0)

        # Pins missing body[0] == 1 guard in decode_data_range_response.
        bad_rev_body = bytes([fx["unexpected_rev_body_rev"]]) + bytes(DATA_RANGE_BODY_LEN - 1)
        dr_bad_rev = decode_data_range_response(bad_rev_body)
        self.assertIsNotNone(dr_bad_rev)
        assert dr_bad_rev is not None
        self.assertEqual(dr_bad_rev.revision, 2)

    def test_type40_rr_unit_conflict_pinned(self) -> None:
        fx = self.data["fixtures"]["type40_rr_unit_conflict"]
        inner = bytes.fromhex(fx["inner_hex"])
        reading = decode_type40(inner)
        self.assertIsNotNone(reading)
        assert reading is not None
        self.assertEqual(reading.hr_bpm, fx["hr_bpm"])
        # STRAP reads RR as direct ms and skips raw==0 via 200..3000 range gate.
        self.assertEqual(list(reading.rr_ms), fx["strap_rr_ms_direct"])
        # whoop-rs converts the same raw word as 1/1024 s ticks (~2.34% lower).
        ticks_ms = round(fx["raw_rr0"] * 1000 / 1024)
        self.assertEqual([ticks_ms], fx["whoop_rs_rr_ms_from_ticks"])
        self.assertNotEqual(list(reading.rr_ms), fx["whoop_rs_rr_ms_from_ticks"])

    def test_0x97_battery_pack_info_offset24_gap_pinned(self) -> None:
        fx = self.data["fixtures"]["get_battery_pack_info_0x97_offset24"]
        body = bytearray(28)
        body[0] = 1
        body[1] = 1
        body[8:12] = b"PACK"
        struct.pack_into("<H", body, 24, fx["charge_raw_u16le"])
        body[26] = fx["pack_type_raw"]
        body[27] = fx["status_raw"]
        inner = bytes([0x24, 0x01, 0x97, 0x01, 0x01]) + bytes(body)
        resp = decode_command_response(inner)
        self.assertIsNotNone(resp)
        assert resp is not None
        self.assertEqual(resp.decoded["pack_type_raw"], fx["pack_type_raw"])
        self.assertEqual(resp.decoded["status_raw"], fx["status_raw"])
        self.assertEqual(resp.decoded["charge_raw"], fx["charge_raw_u16le"])

    def test_v18_invalid_hr_preserves_record_and_spo2_98_status(self) -> None:
        inner = bytearray(V18_INNER_LEN)
        inner[0] = 0x2F
        inner[1] = 18
        struct.pack_into("<I", inner, 7, 1_797_000_000)
        inner[14] = 250  # invalid HR -> dropped to 0, rest preserved
        inner[15] = 1
        struct.pack_into("<h", inner, 16, 820)
        struct.pack_into("<h", inner, 65, 3410)
        inner[74] = 98
        sample = decode_v18(bytes(inner))
        self.assertIsNotNone(sample)
        assert sample is not None
        self.assertEqual(sample.heart_rate, 0)
        self.assertEqual(sample.rr_intervals_ms, [820])
        self.assertEqual(sample.skin_temp_c, 34.10)
        self.assertEqual(decode_spo2_candidate(98), (98, "pct"))
        self.assertTrue(sample.spo2_reference_98_ambiguous)

    def test_spo2_50_41_1_0_flag_hold_mutual_exclusion_and_98_escape(self) -> None:
        fx = self.data["fixtures"]["spo2_r18_flag_hold_and_98_fallback"]
        for case in fx["cases"]:
            raw_out, hold_out = _sim_spo2_50_41_1_0(
                other_flags=case["other_flags"],
                motion_s17=case["motion_s17"],
                hold_counter_in=case["hold_counter_in"],
                zero_term=case["zero_term"],
                extra_flag_mask=case.get("extra_flag_mask", 0),
            )
            self.assertEqual(raw_out, case["expected_raw_override"], case["name"])
            self.assertEqual(hold_out, case["expected_hold_counter_out"], case["name"])
            # Structural invariant: 0x04 and 0x08 can never be simultaneously set.
            self.assertNotEqual(raw_out & 0x0C, 0x0C, case["name"])

    def test_r26_morphology_detrend_and_mse_gate_contracts(self) -> None:
        # Linear ramp has identically zero secant-detrended beat -> nonpositive quirk returns 1.
        ramp = [100 + 10 * i for i in range(100)]
        det_ramp = _detrend_25pt_50_41_1_0(ramp, 10, 34)
        self.assertEqual(len(det_ramp), 25)
        self.assertTrue(all(v == 0 for v in det_ramp))
        self.assertEqual(_mse_gate_50_41_1_0(det_ramp, [0.0] * 25), 1)

        # Curved beat checks MSE boundary strictly around 0.0005.
        vec = [round(1000 * math.sin(math.pi * i / 24.0)) for i in range(25)]
        norm = [v / max(vec) for v in vec]
        delta_pass = math.sqrt(0.0004)
        delta_fail = math.sqrt(0.0006)
        self.assertEqual(_mse_gate_50_41_1_0(vec, [x + delta_pass for x in norm]), 1)
        self.assertEqual(_mse_gate_50_41_1_0(vec, [x + delta_fail for x in norm]), 0)


if __name__ == "__main__":
    unittest.main()
