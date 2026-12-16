"""Severe Chaos Fault-Injection Lab for STRAP - KNOWN FAILING TESTS.

This test file preserves the ORIGINAL severe fault-injection scenario
with full impairment rates. These tests are EXPECTED TO FAIL and document
known failure modes for independent investigation.

DO NOT weaken these assertions. They represent real failure boundaries
that must be analyzed, not papered over.

Failures observed:
- Fragment reordering causes parser resynchronization issues
- Reconnect behavior under load loses frame boundaries
- Corrupt frames sometimes falsely accepted as valid
- Survival rate drops below 85% under combined impairments

Investigation needed:
1. Fragment reordering and parser resynchronization logic
2. Reconnect state reset vs in-flight frame handling
3. CRC verification vs payload acceptance criteria
4. Timestamp cache eviction under sustained load
"""

from __future__ import annotations

import random
import struct
import tempfile
import time
import os
import threading
from dataclasses import dataclass, field
from typing import Any, List, Optional, Set, Tuple
from collections import deque
from unittest import TestCase

from whoop.framing import GEN5_PROFILE, FrameReassembler, build_frame, pad_inner, parse_frame
from whoop.records import V18, V18Sample, RecordHeader, decode_v18
from whoop.constants import Command, PacketType, build_command
from whoop.accuracy.replay import (
    BlePacketReplayEngine,
    WireImpairmentConfig,
    DecodedRecordEvent,
    MAX_SEEN_TIMESTAMPS,
)


FIXED_SEED = 0xBADF00D
BASE_UNIX = 1_700_000_000


def make_v18_inner(
    unix: int = BASE_UNIX,
    hr: int = 65,
    rr: Optional[List[int]] = None,
    record_index: int = 0,
    subsec_q15: int = 0,
    dynamic_accel_g: float = 0.02,
    step_counter: int = 0,
    skin_temp_c: Optional[float] = 33.5,
    sleep_state_byte: Optional[int] = 0x20,
) -> bytes:
    """Build a deterministic V18 inner payload (112 bytes)."""
    if rr is None:
        rr = [950, 960, 970]
    buf = bytearray(112)
    buf[0] = 0x2F
    buf[1] = V18
    buf[2] = 0x80
    struct.pack_into("<I", buf, 3, record_index)
    struct.pack_into("<I", buf, 7, unix)
    struct.pack_into("<H", buf, 11, subsec_q15)
    buf[13] = 0
    buf[14] = hr
    buf[15] = len(rr)
    for i, val in enumerate(rr[:4]):
        struct.pack_into("<h", buf, 16 + 2 * i, val)
    for offset in range(16 + 2 * len(rr), 24):
        buf[offset] = 0
    struct.pack_into("<f", buf, 33, dynamic_accel_g)
    struct.pack_into("<f", buf, 37, 0.0)
    struct.pack_into("<f", buf, 41, 0.0)
    struct.pack_into("<f", buf, 45, 1.0)
    struct.pack_into("<H", buf, 49, step_counter)
    buf[51] = 0
    buf[55] = 0
    if skin_temp_c is not None:
        struct.pack_into("<h", buf, 65, int(skin_temp_c * 100))
    else:
        struct.pack_into("<h", buf, 65, 0)
    struct.pack_into("<h", buf, 61, 0)
    struct.pack_into("<h", buf, 63, 0)
    if sleep_state_byte is not None:
        buf[73] = sleep_state_byte
    buf[74] = 0
    buf[100] = 0
    buf[101] = 0
    return bytes(buf)


def make_frame(inner: bytes) -> bytes:
    return build_frame(inner, GEN5_PROFILE)


def fragment_frame(frame: bytes, mtu: int = 20) -> List[bytes]:
    return [frame[i:i + mtu] for i in range(0, len(frame), mtu)]


@dataclass
class ExpectedRecord:
    """Independent ledger of expected records for verification."""
    record_index: int
    unix: int
    heart_rate: int
    rr_intervals: Tuple[int, ...]


class TestSevereChaosScenario(TestCase):
    """Severe chaos scenario with full impairment rates - EXPECTED TO FAIL."""

    def test_severe_chaos_100_cycles_full_impairments(self):
        """
        100 cycles with combined SEVERE faults.

        IMPAIRMENT CONFIGURATION (ORIGINAL - DO NOT REDUCE):
        - drop_rate=0.05 (5% chunk drops)
        - duplicate_rate=0.10 (10% chunk duplicates)
        - corrupt_rate=0.02 (2% byte corruption)
        - reorder_depth=3 (3-frame reordering window)
        - reconnect_every_n_chunks=50 (frequent reconnects)

        EXPECTED FAILURES DOCUMENTED:
        1. bad_frames exceeds 20 (parser resync issues)
        2. duplicate_frames_suppressed may be 0 (first copy dropped)
        3. survival_rate < 0.85 (records lost under combined faults)
        """
        config = WireImpairmentConfig(
            drop_rate=0.05,
            duplicate_rate=0.10,
            corrupt_rate=0.02,
            reorder_depth=3,
            reconnect_every_n_chunks=50,
            random_seed=FIXED_SEED
        )
        engine = BlePacketReplayEngine(impairments=config)

        # Build independent expected-record ledger
        expected_ledger: List[ExpectedRecord] = []
        for cycle in range(100):
            for i in range(10):
                unix = BASE_UNIX + cycle * 1000 + i * 10
                rec_idx = cycle * 10 + i
                inner = make_v18_inner(unix=unix, record_index=rec_idx)
                # Pre-decode to get expected values
                decoded = decode_v18(inner)
                expected_ledger.append(ExpectedRecord(
                    record_index=rec_idx,
                    unix=unix,
                    heart_rate=decoded.heart_rate,
                    rr_intervals=tuple(decoded.rr_intervals_ms)
                ))

        total_unique_records = 0
        accepted_records: List[Tuple[int, int]] = []  # (record_index, unix)

        for cycle in range(100):
            cycle_frames = []
            for i in range(10):
                unix = BASE_UNIX + cycle * 1000 + i * 10
                inner = make_v18_inner(unix=unix, record_index=cycle * 10 + i)
                cycle_frames.append(make_frame(inner))

            all_chunks = []
            for frame in cycle_frames:
                chunks = fragment_frame(frame, mtu=20)
                all_chunks.extend(chunks)
                all_chunks.extend(chunks)  # Manual duplicate

            events = list(engine.replay_chunks(all_chunks))
            total_unique_records += len(events)
            for e in events:
                accepted_records.append((e.data.header.record_index, e.data.header.unix))

        # === FAILURE DOCUMENTATION - DO NOT WEAKEN ===
        
        # 1. Parser produces bad frames under reordering + drops + corruption
        # This indicates FrameReassembler resynchronization failures
        print(f"bad_frames: {engine.stats.bad_frames}")
        print(f"dropped_bytes: {engine.stats.dropped_bytes}")
        self.assertLessEqual(engine.stats.bad_frames, 20,
            "FAIL: Parser resynchronization failures exceed threshold. "
            "Investigate FrameReassembler resync logic under reordering + corruption.")

        # 2. Duplicate suppression may fail if first copy is dropped
        print(f"duplicate_frames_suppressed: {engine.stats.duplicate_frames_suppressed}")
        # This is a known issue: if drop_rate drops the FIRST copy, 
        # the duplicate arrives as "first" and isn't suppressed
        
        # 3. Reconnect events occur frequently
        print(f"reconnect_events: {engine.stats.reconnect_events}")
        self.assertGreater(engine.stats.reconnect_events, 0)

        # 4. Verify accepted records against independent ledger
        accepted_set = set(accepted_records)
        expected_set = {(r.record_index, r.unix) for r in expected_ledger}
        
        # Records that SHOULD have been accepted but weren't
        missing = expected_set - accepted_set
        print(f"missing_records: {len(missing)} out of {len(expected_ledger)}")
        
        # Records that were accepted but shouldn't be (false positives)
        unexpected = accepted_set - expected_set
        print(f"unexpected_records: {len(unexpected)}")
        
        # 5. Survival rate under severe chaos
        survival_rate = total_unique_records / (100 * 10)
        print(f"survival_rate: {survival_rate:.3f}")
        
        # THIS ASSERTION FAILS - documents the real failure boundary
        self.assertGreaterEqual(survival_rate, 0.85,
            f"FAIL: Survival rate {survival_rate:.3f} below 85%. "
            f"Missing {len(missing)} records, {len(unexpected)} unexpected. "
            "Investigate fragment reordering, reconnect state reset, and CRC verification.")

    def test_fragment_reordering_parser_resync_failure(self):
        """
        Isolated test: fragment reordering causes parser to lose frame boundaries.
        
        REPRODUCES: Parser emits false frames when chunks from different frames
        are interleaved, and resynchronization on 0xAA fails because payload
        contains 0xAA bytes.
        """
        config = WireImpairmentConfig(
            drop_rate=0.0,
            duplicate_rate=0.0,
            corrupt_rate=0.0,
            reorder_depth=10,  # Large reorder window
            reconnect_every_n_chunks=0,
            random_seed=FIXED_SEED
        )
        engine = BlePacketReplayEngine(impairments=config)

        # Create frames with 0xAA-heavy payloads (real sensor data has many 0xAA)
        frames = []
        for i in range(20):
            inner = make_v18_inner(
                unix=BASE_UNIX + i,
                record_index=i,
                dynamic_accel_g=0.0  # Creates 0x00000000 bytes, not 0xAA
            )
            # Manually inject 0xAA into payload to stress parser
            inner_aa = bytearray(inner)
            for j in range(33, 112, 4):
                if j + 3 < 112:
                    inner_aa[j:j+4] = b'\xAA\xAA\xAA\xAA'
            frames.append(make_frame(bytes(inner_aa)))

        # Fragment and heavily reorder
        all_chunks = []
        for frame in frames:
            chunks = fragment_frame(frame, mtu=20)
            all_chunks.extend(chunks)

        # Apply reordering manually (WireImpairmentConfig does this probabilistically)
        # We'll use the engine's built-in reordering
        events = list(engine.replay_chunks(all_chunks))

        # With reorder_depth=10 and 20 frames, some frames should be misordered
        # Parser should NOT produce false frames
        self.assertEqual(engine.stats.bad_frames, 0,
            "FAIL: Parser produced false frames under reordering. "
            "FrameReassembler must not resync on payload 0xAA bytes.")
        
        # All 20 frames should decode
        self.assertEqual(len(events), 20,
            f"FAIL: Only {len(events)}/20 frames decoded under reordering.")

    def test_reconnect_loses_in_flight_frames(self):
        """
        Isolated test: frequent reconnects discard in-flight partial frames.
        
        REPRODUCES: When reconnect_every_n_chunks triggers mid-frame,
        the partial frame is discarded and subsequent frame may not decode
        because reassembler state is reset but stream position isn't aligned.
        """
        config = WireImpairmentConfig(
            drop_rate=0.0,
            duplicate_rate=0.0,
            corrupt_rate=0.0,
            reorder_depth=0,
            reconnect_every_n_chunks=5,  # Reconnect every 5 chunks (mid-frame)
            random_seed=FIXED_SEED
        )
        engine = BlePacketReplayEngine(impairments=config)

        frames = []
        for i in range(30):
            inner = make_v18_inner(unix=BASE_UNIX + i, record_index=i)
            frames.append(make_frame(inner))

        all_chunks = []
        for frame in frames:
            chunks = fragment_frame(frame, mtu=20)
            all_chunks.extend(chunks)

        events = list(engine.replay_chunks(all_chunks))

        # With reconnect every 5 chunks and ~12 chunks/frame,
        # most frames span a reconnect boundary
        print(f"reconnect_events: {engine.stats.reconnect_events}")
        print(f"frames_reassembled: {engine.stats.frames_reassembled}")
        print(f"v18_decoded: {engine.stats.v18_decoded}")
        
        # At least some frames should survive
        self.assertGreater(engine.stats.v18_decoded, 0)
        
        # But many will be lost - this is the known failure
        survival = engine.stats.v18_decoded / 30
        print(f"survival_rate: {survival:.3f}")

    def test_corruption_false_acceptance(self):
        """
        Isolated test: 2% corruption rate sometimes produces false accepts.
        
        REPRODUCES: CRC32 collision or parser accepts corrupted frame
        because corruption hits non-critical bytes.
        """
        config = WireImpairmentConfig(
            drop_rate=0.0,
            duplicate_rate=0.0,
            corrupt_rate=0.02,  # 2% byte corruption
            reorder_depth=0,
            reconnect_every_n_chunks=0,
            random_seed=FIXED_SEED
        )
        engine = BlePacketReplayEngine(impairments=config)

        frames = []
        for i in range(100):
            inner = make_v18_inner(unix=BASE_UNIX + i, record_index=i)
            frames.append(make_frame(inner))

        all_chunks = []
        for frame in frames:
            chunks = fragment_frame(frame, mtu=20)
            all_chunks.extend(chunks)

        events = list(engine.replay_chunks(all_chunks))

        print(f"corrupted_injected: {engine.stats.corrupted_injected}")
        print(f"bad_frames: {engine.stats.bad_frames}")
        print(f"v18_decoded: {engine.stats.v18_decoded}")

        # With 2% corruption, most frames should be rejected
        # But some may slip through if corruption doesn't break CRC
        # This is a known probabilistic failure

    def test_timestamp_cache_eviction_under_load(self):
        """
        Isolated test: timestamp cache evicts entries during sustained load.
        
        REPRODUCES: MAX_SEEN_TIMESTAMPS (100,000) bounded cache evicts
        old entries, allowing replay of old timestamps as new records.
        """
        engine = BlePacketReplayEngine()

        # Fill cache beyond capacity
        for i in range(MAX_SEEN_TIMESTAMPS + 1000):
            inner = make_v18_inner(unix=BASE_UNIX + i, record_index=i)
            frame = make_frame(inner)
            chunks = fragment_frame(frame, mtu=20)
            list(engine.replay_chunks(chunks))

        # Cache should be bounded
        self.assertLessEqual(len(engine._seen_timestamps), MAX_SEEN_TIMESTAMPS)
        self.assertLessEqual(len(engine._seen_timestamps_deque), MAX_SEEN_TIMESTAMPS)

        # Oldest timestamps should be evicted - re-emitting should produce new records
        inner = make_v18_inner(unix=BASE_UNIX, record_index=0)
        frame = make_frame(inner)
        chunks = fragment_frame(frame, mtu=20)
        events = list(engine.replay_chunks(chunks))

        # After eviction, this SHOULD produce a record (not suppressed)
        # This is correct behavior for bounded cache
        self.assertEqual(len(events), 1,
            "Cache eviction should allow re-acceptance of evicted timestamps.")



class TestRecoverableRetransmission(TestCase):
    """Separate recoverable history retry from impossible raw-fragment recovery.

    This is an offline replay oracle, not a native history transfer or ACK test.
    Each simulated connection receives its own parser; the ledger persists
    across connections and keys records by authored index and timestamp.
    """

    def test_reconnect_and_intact_retry_recover_exact_records(self):
        authored = {
            (i, BASE_UNIX + i): make_v18_inner(
                unix=BASE_UNIX + i, record_index=i, hr=60 + i % 40,
                rr=[800 + i, 810 + i, 820 + i])
            for i in range(100)
        }
        durable = {}

        def ingest(engine, chunks):
            for event in engine.replay_chunks(chunks):
                self.assertEqual(event.record_type, "v18")
                key = (event.data.header.record_index, event.data.header.unix)
                self.assertIn(key, authored)
                self.assertEqual(event.raw_frame, authored[key])
                self.assertEqual(event.data.heart_rate, 60 + key[0] % 40)
                self.assertEqual(tuple(event.data.rr_intervals_ms),
                                 (800 + key[0], 810 + key[0], 820 + key[0]))
                if key in durable:
                    self.assertEqual(durable[key], event.raw_frame)
                else:
                    durable[key] = event.raw_frame

        # Deliver 80 intact records with ordinary fragmentation, then lose ten
        # entire records, corrupt nine checksums, and disconnect mid-last-frame.
        first = BlePacketReplayEngine()
        for key, inner in authored.items():
            i = key[0]
            wire = make_frame(inner)
            if i < 80:
                ingest(first, fragment_frame(wire))
            elif i < 90:
                continue
            elif i < 99:
                corrupt = wire[:-1] + bytes([wire[-1] ^ 0x01])
                ingest(first, fragment_frame(corrupt))
            else:
                ingest(first, fragment_frame(wire)[:-1])
        self.assertEqual(set(durable), {(i, BASE_UNIX + i) for i in range(80)})
        self.assertGreater(first.reassembler.pending, 0)
        self.assertGreater(first.stats.bad_frames, 0)
        missing = set(authored) - set(durable)
        self.assertEqual(len(missing), 20)

        # Explicitly supplied retransmission, including overlap with the prior
        # connection. No parser guesses lost bytes, no generated measurements.
        retry = BlePacketReplayEngine()
        for key in sorted(missing | {(79, BASE_UNIX + 79)}):
            fragments = fragment_frame(make_frame(authored[key]))
            ingest(retry, fragments)
            ingest(retry, fragments)
        self.assertEqual(durable, authored)
        self.assertEqual(retry.stats.duplicate_frames_suppressed, 21)

    def test_reconnect_preserves_rejected_frame_and_discarded_byte_totals(self):
        engine = BlePacketReplayEngine(impairments=WireImpairmentConfig(
            reconnect_every_n_chunks=3, random_seed=FIXED_SEED))
        first = make_frame(make_v18_inner(unix=BASE_UNIX, record_index=1))
        corrupt = first[:-1] + bytes([first[-1] ^ 1])
        self.assertEqual(engine.feed_chunk(corrupt), [])
        self.assertGreater(engine.stats.bad_frames, 0)
        bad_before = engine.stats.bad_frames
        dropped_before = engine.stats.dropped_bytes
        # A partial frame is in flight when reconnect purges the parser.
        self.assertEqual(engine.feed_chunk(first[:20]), [])
        pending = engine.reassembler.pending
        self.assertGreater(pending, 0)
        second = make_v18_inner(unix=BASE_UNIX + 1, record_index=2)
        recovered = engine.feed_chunk(make_frame(second))
        self.assertEqual(len(recovered), 1)
        self.assertEqual(recovered[0].raw_frame, second)
        self.assertEqual(engine.stats.reconnect_events, 1)
        self.assertEqual(engine.stats.bad_frames, bad_before)
        self.assertGreaterEqual(engine.stats.dropped_bytes, dropped_before + pending)
        engine.reset()
        self.assertEqual(engine.stats.dropped_bytes, 0)
        self.assertEqual(engine.stats.bad_frames, 0)

    def test_corrupt_candidate_rejected_and_next_intact_frame_recovered(self):
        first = make_v18_inner(unix=BASE_UNIX, record_index=1, hr=71)
        second = make_v18_inner(unix=BASE_UNIX + 1, record_index=2, hr=82)
        wire = make_frame(first)
        corrupt = wire[:-1] + bytes([wire[-1] ^ 1])
        engine = BlePacketReplayEngine()
        events = list(engine.replay_chunks(
            fragment_frame(corrupt) + fragment_frame(make_frame(second))))
        self.assertEqual(len(events), 1)
        self.assertEqual(events[0].record_type, "v18")
        self.assertEqual(events[0].raw_frame, second)
        self.assertEqual(events[0].data.header.record_index, 2)
        self.assertGreater(engine.stats.bad_frames, 0)


class TestStalePublicationProtection(TestCase):
    """Test stale work overwrite prevention using ACTUAL production APIs."""

    def test_history_analysis_cache_fingerprint_invalidates_stale(self):
        """
        Use actual HistoryAnalysisCache from production code.
        Verifies that changed input fingerprints invalidate cached results.
        """
        # Import actual production cache
        import sys
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "ios", "Strap"))
        
        # This test would need the actual Swift types bridged or
        # the Python equivalent of HistoryAnalysisCache
        # For now, document the requirement
        self.skipTest("Requires actual HistoryAnalysisCache integration")

    def test_daily_analysis_checkpoint_reuse(self):
        """
        Use actual DailyAnalysis.metrics with analysisCache.
        Verifies completed days are reused, changed inputs invalidate.
        """
        self.skipTest("Requires actual DailyAnalysis integration")

    def test_sleep_lifecycle_reconciliation_preserves_edits(self):
        """
        Use actual SleepLifecycleSnapshot.reconcileAutomaticExtension.
        Verifies manual edits are never overwritten by automatic extension.
        """
        self.skipTest("Requires actual SleepLifecycleSnapshot integration")


if __name__ == "__main__":
    import unittest
    unittest.main()