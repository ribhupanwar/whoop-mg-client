"""Tests for the research-only V26 optical pulse estimator.

These lock the Python port to the Swift ``V26PulseEvidence`` behaviour and prove
the estimator recovers a known synthetic pulse rate while rejecting the same
motion / discontinuity / out-of-range cases the Swift guard rejects. The
estimator is a shadow candidate only and never feeds a score.
"""

import math
import unittest

from whoop.records import (
    V26,
    V26_SAMPLE_COUNT,
    RecordHeader,
    V26Waveform,
    decode_v26,
)
from whoop.research_v26_pulse import (
    V26PulseCandidate,
    V26PulseEvidence,
    pulse_candidates,
)

# Real v26 optical waveform from tests/test_records.py (one of 40 contiguous
# seconds, firmware 50.43.2.0). Used to prove the real decode path feeds the
# estimator without error.
REAL_V26 = bytes.fromhex(
    "2f1a800f5ce501c396f16aae670100719205008e006d0094009c009100efff12"
    "ffeefecafe22ffa1fffeff2800aaff99ffbaffe0ffb5ff28001e0023004a006b"
    "0080000085de3b500a000100"
)

BASELINE = 365000
AMPLITUDE = 1200


def _header(unix: int, record_index: int, subsec_q15: int = 26542) -> RecordHeader:
    return RecordHeader(
        version=V26, flags=0x80, record_index=record_index, unix=unix, subsec_q15=subsec_q15
    )


def _sine_samples(start_index: int, count: int, period_samples: float) -> list[int]:
    out = []
    for k in range(count):
        phase = 2.0 * math.pi * (start_index + k) / period_samples
        out.append(int(round(BASELINE + AMPLITUDE * math.sin(phase))))
    return out


def _records(bpm: float, count: int = 8, *, start_unix: int = 1_794_217_600,
             start_index: int = 0) -> list[V26Waveform]:
    """Build `count` contiguous 25-sample records of a clean sine at `bpm`."""
    period = 60.0 * 25.0 / bpm  # samples per beat at 25 Hz
    records = []
    for r in range(count):
        samples = _sine_samples(start_index + r * V26_SAMPLE_COUNT, V26_SAMPLE_COUNT, period)
        records.append(
            V26Waveform(
                header=_header(start_unix + r, 1000 + r),
                samples=samples,
                saturated=False,
                dynamic_accel_g=0.0,
                channel_state=2640,
                morphology_pass=1,
            )
        )
    return records


class V26PulseEvidenceTests(unittest.TestCase):
    def test_recovers_a_clean_60_bpm_signal(self):
        candidates = pulse_candidates(_records(60.0))
        self.assertTrue(candidates, "expected at least one accepted candidate")
        # 60 bpm -> 1 Hz -> period 25 samples -> lag 25 -> chosen 19.
        self.assertAlmostEqual(candidates[-1].bpm, 60.0, delta=1.5)
        self.assertGreaterEqual(candidates[-1].correlation, 0.7)

    def test_recovers_a_clean_90_bpm_signal(self):
        candidates = pulse_candidates(_records(90.0))
        self.assertTrue(candidates)
        self.assertAlmostEqual(candidates[-1].bpm, 90.0, delta=2.0)

    def test_candidate_requires_a_full_eight_second_window(self):
        evidence = V26PulseEvidence()
        for record in _records(60.0, count=7):
            evidence.ingest(record)
        self.assertIsNone(evidence.candidate)
        evidence.ingest(_records(60.0, count=8)[-1])
        self.assertIsNotNone(evidence.candidate)

    def test_raw_burst_wrap_and_channel_state_each_reset_optical_window(self):
        for field, before, after in (("burst_seq", 65535, 0), ("channel_state", 1, 2)):
            with self.subTest(field=field):
                evidence = V26PulseEvidence()
                for i, record in enumerate(_records(60.0, count=16)):
                    setattr(record, field, before if i < 8 else after)
                    evidence.ingest(record)
                    if i in (7, 15):
                        self.assertIsNotNone(evidence.candidate)
                        self.assertAlmostEqual(evidence.candidate.bpm, 60.0, delta=1.5)
                    else:
                        self.assertIsNone(evidence.candidate)

    def test_non_morphology_record_resets_the_window(self):
        records = _records(60.0)
        records[3].morphology_pass = 0
        # The morphology-0 record breaks the run, so no full clean window forms.
        self.assertEqual(pulse_candidates(records), [])

    def test_discontinuity_resets_and_does_not_carry_a_stale_candidate(self):
        records = _records(60.0)
        # Break contiguity: a record five indices ahead of its predecessor.
        records[4].header.record_index = records[3].header.record_index + 5
        self.assertEqual(pulse_candidates(records), [])

    def test_out_of_range_code_is_rejected(self):
        records = _records(60.0)
        records[2].samples[0] = 524287  # ADC rail
        self.assertEqual(pulse_candidates(records), [])

    def test_saturated_record_is_rejected(self):
        records = _records(60.0)
        records[2].saturated = True
        self.assertEqual(pulse_candidates(records), [])

    def test_fifty_hz_record_is_rejected(self):
        records = _records(60.0)
        records[2].header.flags = 0x00  # 50 Hz
        self.assertEqual(pulse_candidates(records), [])

    def test_real_fixture_decodes_and_is_ingested_without_error(self):
        wave = decode_v26(REAL_V26)
        self.assertIsNotNone(wave)
        evidence = V26PulseEvidence()
        evidence.ingest(wave)  # single record: too short, but must not raise
        self.assertIsNone(evidence.candidate)
        self.assertEqual(evidence._waveform, [float(v) for v in wave.samples])

    def test_out_of_order_record_is_ignored(self):
        evidence = V26PulseEvidence()
        records = _records(60.0)
        evidence.ingest(records[0])
        evidence.ingest(records[0])  # duplicate / older unix
        self.assertEqual(len(evidence._waveform), V26_SAMPLE_COUNT)

    def test_candidate_is_frozen_dataclass(self):
        candidate = V26PulseCandidate(unix=1, bpm=60.0, correlation=0.9)
        with self.assertRaises(Exception):
            candidate.bpm = 70.0  # type: ignore[misc]


if __name__ == "__main__":
    unittest.main()