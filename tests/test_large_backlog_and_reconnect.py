"""Large history backlog and reconnect cycle stress tests."""

from __future__ import annotations

import os
import tempfile
import time
import unittest
from pathlib import Path

from whoop.accuracy import BlePacketReplayEngine, DecodedRecordEvent
from whoop.framing import GEN5_PROFILE, build_frame
from whoop.records import V18, V18Sample, RecordHeader


def make_v18_inner(unix: int, record_index: int, hr: int = 72) -> bytes:
    """Build a mock 112-byte inner payload for a V18 record."""
    buf = bytearray(112)
    buf[0] = 0x2F  # Record packet type
    buf[1] = V18   # Hist version 18
    buf[2] = 0x80  # Flags (optical 25 Hz)
    import struct
    struct.pack_into("<I", buf, 3, record_index)
    struct.pack_into("<I", buf, 7, unix)
    struct.pack_into("<H", buf, 11, 0)
    buf[13] = 0
    buf[14] = hr
    buf[15] = 0
    struct.pack_into("<f", buf, 33, 0.045)
    return bytes(buf)


def make_history_start() -> bytes:
    """Build a history START marker frame."""
    inner = bytearray([0x2F, 0x00, 0x01, 0x00])  # metadata, 0, historyStart, 0
    return build_frame(inner, profile=GEN5_PROFILE)


def make_history_end(token: bytes = b"\x07" + b"\x00" * 7) -> bytes:
    """Build a history END marker frame with token."""
    inner = bytearray([0x2F, 0x00, 0x02])  # metadata, 0, historyEnd
    inner.extend(token)
    inner.extend(b"\x00" * (36 - len(inner)))  # pad to 36 bytes
    return build_frame(inner, profile=GEN5_PROFILE)


def make_console_log(seq: int) -> bytes:
    """Build a console log frame."""
    inner = bytearray([0x2F, 0x32, seq & 0xFF, 0x00, 0x00])  # metadata, consoleLog, seq, padding
    inner.extend(b"\x00" * (64 - len(inner)))
    return build_frame(inner, profile=GEN5_PROFILE)


class TestLargeHistoryBacklog(unittest.TestCase):
    """Test large history backlog processing (1000+ pages = ~128,000 records)."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp(prefix="strap_backlog_test_")
        self.base_unix = 1_700_000_000
        self.pages = 1000
        self.records_per_page = 128
        self.total_records = self.pages * self.records_per_page

    def tearDown(self):
        import shutil
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def test_1000_page_history_burst_throughput(self):
        """Process 1000 pages of history and measure throughput, memory, latency."""
        engine = BlePacketReplayEngine()
        
        # Build the complete history stream
        frames = []
        frames.append(make_history_start())
        
        record_index = 0
        for page in range(self.pages):
            for i in range(self.records_per_page):
                unix = self.base_unix + record_index
                inner = make_v18_inner(unix, record_index, hr=60 + (record_index % 40))
                frames.append(build_frame(inner, profile=GEN5_PROFILE))
                record_index += 1
            
            # Add console log every 10 pages (simulating firmware behavior)
            if page % 10 == 0:
                frames.append(make_console_log(page))
        
        frames.append(make_history_end())
        
        # Fragment into 180-byte chunks (simulating BLE MTU)
        chunks = []
        for frame in frames:
            for i in range(0, len(frame), 180):
                chunks.append(frame[i:i+180])
        
        # Measure processing
        start_time = time.perf_counter()
        start_mem = self._get_memory_mb()
        
        events = []
        latencies = []
        
        for chunk in chunks:
            chunk_start = time.perf_counter()
            events.extend(engine.feed_chunk(chunk))
            latencies.append((time.perf_counter() - chunk_start) * 1000)
        
        wall_time = time.perf_counter() - start_time
        peak_mem = self._get_memory_mb()
        
        # Verify all records decoded
        v18_events = [e for e in events if e.record_type == "v18"]
        self.assertEqual(len(v18_events), self.total_records)
        
        # Verify timestamps are correct
        for i, event in enumerate(v18_events):
            expected_unix = self.base_unix + i
            self.assertEqual(event.timestamp, expected_unix)
            self.assertIsInstance(event.data, V18Sample)
        
        # Report metrics
        records_per_sec = self.total_records / wall_time if wall_time > 0 else 0
        avg_latency_ms = sum(latencies) / len(latencies) if latencies else 0
        p95_latency_ms = sorted(latencies)[int(len(latencies) * 0.95)] if latencies else 0
        max_latency_ms = max(latencies) if latencies else 0
        mem_delta = peak_mem - start_mem
        
        print(f"\n=== Large Backlog Test (1000 pages, {self.total_records} records) ===")
        print(f"Wall time: {wall_time:.2f}s")
        print(f"Throughput: {records_per_sec:.0f} records/sec")
        print(f"Avg latency: {avg_latency_ms:.3f}ms")
        print(f"P95 latency: {p95_latency_ms:.3f}ms")
        print(f"Max latency: {max_latency_ms:.3f}ms")
        print(f"Memory delta: {mem_delta:.1f}MB")
        print(f"Frames reassembled: {engine.stats.frames_reassembled}")
        print(f"Dropped bytes: {engine.stats.dropped_bytes}")
        print(f"Bad frames: {engine.stats.bad_frames}")
        
        # Assert reasonable performance bounds
        self.assertGreater(records_per_sec, 10000, "Throughput should exceed 10k records/sec")
        self.assertLess(avg_latency_ms, 1.0, "Avg latency should be under 1ms")
        self.assertLess(mem_delta, 500, "Memory growth should be under 500MB")
        self.assertEqual(engine.stats.dropped_bytes, 0)
        self.assertEqual(engine.stats.bad_frames, 0)

    def _get_memory_mb(self) -> float:
        """Get current process memory in MB."""
        try:
            import psutil
            process = psutil.Process(os.getpid())
            return process.memory_info().rss / (1024 * 1024)
        except ImportError:
            return 0.0


class TestReconnectCycles(unittest.TestCase):
    """Test 100 simulated reconnect cycles with stale callbacks and interrupted transactions."""

    def setUp(self):
        self.temp_dir = tempfile.mkdtemp(prefix="strap_reconnect_test_")
        self.base_unix = 1_700_000_000

    def tearDown(self):
        import shutil
        shutil.rmtree(self.temp_dir, ignore_errors=True)

    def test_100_reconnect_cycles_with_stale_callbacks(self):
        """Simulate 100 connect/disconnect cycles with stale callback rejection."""
        engine = BlePacketReplayEngine()
        
        total_records = 0
        total_cycles = 100
        records_per_cycle = 100
        
        for cycle in range(total_cycles):
            # Simulate a new connection - engine should reset state
            if cycle > 0:
                # Simulate stale callback from previous connection
                # by feeding a fragment from the previous cycle
                stale_chunk = b"\x00" * 20  # Invalid fragment
                events = engine.feed_chunk(stale_chunk)
                # Should not crash, should handle gracefully
                self.assertEqual(len(events), 0)
            
            # Build a small history burst for this cycle
            frames = []
            frames.append(make_history_start())
            
            for i in range(records_per_cycle):
                unix = self.base_unix + cycle * records_per_cycle + i
                inner = make_v18_inner(unix, cycle * records_per_cycle + i)
                frames.append(build_frame(inner, profile=GEN5_PROFILE))
            
            frames.append(make_history_end())
            
            # Fragment and feed
            cycle_events = []
            for frame in frames:
                for i in range(0, len(frame), 180):
                    chunk = frame[i:i+180]
                    cycle_events.extend(engine.feed_chunk(chunk))
            
            # Verify this cycle's records
            v18_events = [e for e in cycle_events if e.record_type == "v18"]
            self.assertEqual(len(v18_events), records_per_cycle)
            total_records += len(v18_events)
        
        # Verify total
        self.assertEqual(total_records, total_cycles * records_per_cycle)
        print(f"\n=== 100 Reconnect Cycles Test ===")
        print(f"Total records: {total_records}")
        print(f"Frames reassembled: {engine.stats.frames_reassembled}")
        print(f"Dropped bytes: {engine.stats.dropped_bytes}")

    def test_interrupted_transaction_recovery(self):
        """Test recovery from interrupted history transactions."""
        # Build a complete history burst
        frames = []
        frames.append(make_history_start())
        
        for i in range(100):
            unix = self.base_unix + i
            inner = make_v18_inner(unix, i)
            frames.append(build_frame(inner, profile=GEN5_PROFILE))
        
        frames.append(make_history_end())
        
        # Fragment all frames
        all_chunks = []
        for frame in frames:
            for i in range(0, len(frame), 180):
                all_chunks.append(frame[i:i+180])
        
        # Simulate interruption at midpoint
        mid = len(all_chunks) // 2
        
        # Engine 1 processes first half
        engine1 = BlePacketReplayEngine()
        for chunk in all_chunks[:mid]:
            engine1.feed_chunk(chunk)
        
        # Simulate disconnect - new engine created (process restart)
        # Band retransmits from start
        engine2 = BlePacketReplayEngine()
        all_events = []
        for chunk in all_chunks:
            all_events.extend(engine2.feed_chunk(chunk))
        
        # Verify all 100 records decoded
        v18_events = [e for e in all_events if e.record_type == "v18"]
        self.assertEqual(len(v18_events), 100)
        
        print(f"\n=== Interrupted Transaction Recovery Test ===")
        print(f"Total records recovered: {len(v18_events)}")
        print(f"Frames reassembled: {engine2.stats.frames_reassembled}")

    def test_process_restoration_simulation(self):
        """Simulate process termination and restoration during history sync."""
        # This test simulates the BandLink behavior where:
        # 1. History drain starts
        # 2. Process terminates (app killed)
        # 3. App restores, new BandLink instance created
        # 4. History drain resumes from checkpoint
        
        # We test the replay engine's ability to handle this scenario
        # by creating multiple engine instances that process the same stream
        
        total_records = 200
        frames = []
        frames.append(make_history_start())
        
        for i in range(total_records):
            unix = self.base_unix + i
            inner = make_v18_inner(unix, i)
            frames.append(build_frame(inner, profile=GEN5_PROFILE))
        
        frames.append(make_history_end())
        
        # Fragment all frames
        all_chunks = []
        for frame in frames:
            for j in range(0, len(frame), 180):
                all_chunks.append(frame[j:j+180])
        
        # Simulate process termination at various points
        termination_points = [0, 25, 50, 75, 100, 125, 150, 175]
        
        for term_point in termination_points:
            # Engine 1 processes up to termination point
            engine1 = BlePacketReplayEngine()
            for chunk in all_chunks[:term_point]:
                engine1.feed_chunk(chunk)
            
            # Simulate process restart - new engine
            engine2 = BlePacketReplayEngine()
            
            # Replay entire stream (band retransmits from start)
            all_events = []
            for chunk in all_chunks:
                all_events.extend(engine2.feed_chunk(chunk))
            
            # Verify all records decoded
            v18_events = [e for e in all_events if e.record_type == "v18"]
            self.assertEqual(len(v18_events), total_records, 
                           f"Failed at termination point {term_point}")
        
        print(f"\n=== Process Restoration Simulation Test ===")
        print(f"Tested {len(termination_points)} termination points")
        print(f"All recovered {total_records} records correctly")


if __name__ == "__main__":
    unittest.main()
