#!/usr/bin/env python3
"""Replay generated Gen5 wire data through raw fsync and SQLite FULL commits.

The benchmark uses local files and synthetic data. It measures the shared
capture format and SQLite schema on the host, without claiming iPhone BLE or
firmware timings. The peak inputs are configurable for other diagnostic logs.
"""

from __future__ import annotations

import argparse
from contextlib import closing
import json
import os
import queue
import resource
import sqlite3
import statistics
import struct
import tempfile
import threading
import time
from pathlib import Path

from whoop import compact_capture as compact
from whoop.framing import FrameReassembler, GEN5_PROFILE, build_frame
from whoop.records import decode_v18
from tools.capture_reader import iter_inner_frames

CHANNEL = "fd4b0005-cce1-4033-93ce-002d5875f58a"
SECONDS_ORIGIN = 1_700_000_000
BURST = 60
PAYLOAD_TEMPLATE = {
    "header": {"flags": 128, "recordIndex": 1, "subsecQ15": 0, "unix": SECONDS_ORIGIN, "version": 18},
    "heartRate": 65, "rrIntervalsMS": [910, 920, 930], "dynamicAccelG": 0.01,
    "gravityXG": 0.12, "gravityYG": -0.23, "gravityZG": 0.97, "stepCounter": 3200,
    "skinTempC": 32.8, "sleepState": 2, "hrQualityFlags": 5, "signalQualityLogVariance": 6.1,
    "auxiliaryV18": {"wear": [1, 2, 3, 4], "channels": [4, 3, 2, 1], "state": 1},
}
SEED_PAYLOAD = json.dumps(PAYLOAD_TEMPLATE, separators=(",", ":"), sort_keys=True).encode()
INSERT = "INSERT INTO history_sample (unix,payload) VALUES (?,?) ON CONFLICT(unix) DO NOTHING"


def connect(path: Path) -> sqlite3.Connection:
    db = sqlite3.connect(path, isolation_level=None)
    db.execute("PRAGMA journal_mode=WAL").fetchone()
    db.execute("PRAGMA synchronous=FULL")
    assert db.execute("PRAGMA synchronous").fetchone() == (2,)
    db.execute("PRAGMA wal_autocheckpoint=1000")
    db.execute("PRAGMA journal_size_limit=8388608")
    return db


def seed_archive(path: Path, previous: int, count: int) -> dict:
    started = time.perf_counter()
    with closing(connect(path)) as db:
        db.execute("CREATE TABLE IF NOT EXISTS history_sample(unix INTEGER PRIMARY KEY,payload BLOB NOT NULL)")
        db.execute("CREATE TABLE IF NOT EXISTS history_meta(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
        for start in range(previous, count, 32768):
            db.execute("BEGIN IMMEDIATE")
            db.execute(
                """WITH RECURSIVE seq(n) AS (VALUES(?) UNION ALL SELECT n+1 FROM seq WHERE n<?)
                   INSERT INTO history_sample SELECT n, ? FROM seq""",
                (SECONDS_ORIGIN + start, SECONDS_ORIGIN + min(start + 32768, count) - 1, SEED_PAYLOAD),
            )
            db.execute("COMMIT")
        assert db.execute("SELECT COUNT(*) FROM history_sample").fetchone() == (count,)
        db.execute("PRAGMA wal_checkpoint(PASSIVE)").fetchone()
        query = "SELECT payload FROM history_sample WHERE unix BETWEEN ? AND ? ORDER BY unix"
        window_rows = min(count, 28_800)
        params = (SECONDS_ORIGIN + count - window_rows, SECONDS_ORIGIN + count - 1)
        plan = db.execute("EXPLAIN QUERY PLAN " + query, params).fetchone()[3]
        hydration_start = time.perf_counter()
        decoded = 0
        for (blob,) in db.execute(query, params):
            json.loads(blob)
            decoded += 1
        assert decoded == window_rows
    return {"retained": count, "db_bytes": path.stat().st_size, "seed_seconds": round(time.perf_counter() - started, 3),
            "window_decode_ms": round((time.perf_counter() - hydration_start) * 1000, 2), "plan": plan}


def sample_frame(position: int) -> tuple[bytes, bytes]:
    inner = bytearray(112)
    inner[:3] = b"\x2f\x12\x80"
    struct.pack_into("<II", inner, 3, position, position)
    inner[14:22] = b"\x41\x03\x8e\x03\x98\x03\xa2\x03"
    body = bytes(inner)
    return body, build_frame(body, GEN5_PROFILE)


def run(path: Path, capture: Path, first: int, count: int, rate: float | None, fmt: str) -> dict:
    pending = queue.Queue(maxsize=16)
    peak_depth = blocked = 0
    capture_ms, sql_ms, ack_ms = [], [], []
    sent = committed = wire_bytes = peak_wal = 0
    failure: list[Exception] = []

    def worker():
        nonlocal committed, peak_wal
        db = None
        try:
            db = connect(path)
            reassembler = FrameReassembler(GEN5_PROFILE)
            with capture.open("wb", buffering=256 * 1024) as output:
                if fmt == "compact":
                    output.write(compact.MAGIC)
                while (batch := pending.get()) is not None:
                    arrived, entries = batch
                    capture_start = time.perf_counter()
                    for t, (body, wire) in entries:
                        if fmt == "compact":
                            output.write(compact.encode_record(compact.CHUNK, CHANNEL, t, wire))
                        else:
                            obj = {"t": t / 10_000, "uuid": CHANNEL}
                            output.write(json.dumps({**obj, "chunk": wire.hex()}, separators=(",", ":")).encode() + b"\n")
                            frame = {**obj, "packet_type": 47, "opcode": 128, "seq": 18,
                                     "len": len(body), "inner": body.hex()}
                            output.write(json.dumps({"frame": frame}, separators=(",", ":")).encode() + b"\n")
                    output.flush()
                    os.fsync(output.fileno())
                    capture_ms.append((time.perf_counter() - capture_start) * 1000)
                    rows = []
                    for _, (expected, wire) in entries:
                        frames = reassembler.feed(wire)
                        assert frames == [expected]
                        sample = decode_v18(frames[0])
                        assert sample is not None
                        obj = {**PAYLOAD_TEMPLATE, "header": {**PAYLOAD_TEMPLATE["header"],
                               "unix": sample.unix, "recordIndex": sample.header.record_index}}
                        rows.append((sample.unix, json.dumps(obj, separators=(",", ":"), sort_keys=True).encode()))
                    sql_start = time.perf_counter()
                    db.execute("BEGIN IMMEDIATE")
                    db.executemany(INSERT, rows)
                    db.execute("INSERT INTO history_meta VALUES ('last_history_chunk',?) "
                               "ON CONFLICT(key) DO UPDATE SET value=excluded.value", (str(rows[-1][0]),))
                    db.execute("COMMIT")
                    sql_ms.append((time.perf_counter() - sql_start) * 1000)
                    committed += len(rows)
                    ack_ms.append((time.perf_counter() - arrived) * 1000)
                    wal = Path(str(path) + "-wal")
                    if wal.exists():
                        peak_wal = max(peak_wal, wal.stat().st_size)
        except Exception as exc:
            failure.append(exc)
        finally:
            if db is not None:
                db.close()

    def send(value):
        nonlocal peak_depth, blocked
        while not failure:
            try:
                pending.put(value, timeout=0.05)
                peak_depth = max(peak_depth, pending.qsize())
                return
            except queue.Full:
                blocked += 1
        raise failure[0]

    began = time.perf_counter()
    cpu_began = time.process_time()
    thread = threading.Thread(target=worker, daemon=True)
    thread.start()
    for offset in range(0, count, BURST):
        if rate:
            due = began + min(offset + BURST, count) / rate
            time.sleep(max(0, due - time.perf_counter()))
        entries = [(i, sample_frame(first + i)) for i in range(offset, min(count, offset + BURST))]
        wire_bytes += sum(len(wire) for _, (_, wire) in entries)
        sent += len(entries)
        send((time.perf_counter(), entries))
    send(None)
    thread.join()
    wall = time.perf_counter() - began
    cpu_seconds = time.process_time() - cpu_began
    if failure:
        raise failure[0]
    with closing(connect(path)) as db:
        stored = db.execute("SELECT COUNT(*) FROM history_sample WHERE unix BETWEEN ? AND ?",
                            (first, first + count - 1)).fetchone()[0]
    replayed = 0
    for replayed, frame in enumerate(iter_inner_frames(capture), start=1):
        assert frame == sample_frame(first + replayed - 1)[0]
    assert sent == committed == stored == replayed == count
    assert len(ack_ms) == (count + BURST - 1) // BURST

    def p95(values):
        return sorted(values)[min(len(values) - 1, int(len(values) * 0.95))]

    size = capture.stat().st_size
    return {"format": fmt, "target_records_s": rate, "records": sent, "lost": sent - replayed,
            "wall_seconds": round(wall, 3), "records_s": round(sent / wall, 1),
            "wire_bytes_s": round(wire_bytes / wall), "capture_bytes": size,
            "capture_write_bytes_s": round(size * 1000 / sum(capture_ms)),
            "cpu_seconds": round(cpu_seconds, 3), "ack_p50_ms": round(statistics.median(ack_ms), 2),
            "ack_p95_ms": round(p95(ack_ms), 2), "capture_fsync_p95_ms": round(p95(capture_ms), 2),
            "sqlite_full_commit_p95_ms": round(p95(sql_ms), 2), "peak_wal_bytes": peak_wal,
            "peak_queue_bursts_including_stop": peak_depth, "queue_capacity_bursts": pending.maxsize,
            "queue_blocked_50ms": blocked}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sizes", type=int, nargs="+", default=[1_000_000, 5_000_000, 10_000_000])
    parser.add_argument("--seconds", type=float, default=8)
    parser.add_argument("--peak-bytes", type=float, default=20_036)
    parser.add_argument("--peak-records", type=float, default=155.3)
    parser.add_argument("--compare-records", type=int, default=18_000)
    args = parser.parse_args()
    wire_per_record = len(sample_frame(SECONDS_ORIGIN)[1])
    peak = max(args.peak_records, args.peak_bytes / wire_per_record)
    first = SECONDS_ORIGIN + 15_000_000
    with tempfile.TemporaryDirectory(prefix="strap-throughput-") as tmp:
        directory = Path(tmp)
        for fmt in ("jsonl", "compact"):
            path = directory / (fmt + ".sqlite")
            seed_archive(path, 0, 30_000)
            print(json.dumps({"comparison": run(path, directory / ("test." + ("strapcap" if fmt == "compact" else fmt)),
                                                first, args.compare_records, None, fmt)}), flush=True)
        path = directory / "retained.sqlite"
        previous = 0
        for size in sorted(args.sizes):
            print(json.dumps({"archive": seed_archive(path, previous, size)}), flush=True)
            for multiple in (2, 5, 10):
                run_count = max(BURST, round(peak * multiple * args.seconds / BURST) * BURST)
                outcome = run(path, directory / "stress.strapcap", first, run_count, peak * multiple, "compact")
                print(json.dumps({"retained_before_workload": size, "multiple": multiple, **outcome}), flush=True)
                # Remove the synthetic test tail from this disposable benchmark DB.
                with closing(connect(path)) as db:
                    db.execute("DELETE FROM history_sample WHERE unix >= ?", (first,))
            previous = size
        usage = resource.getrusage(resource.RUSAGE_SELF)
        print(json.dumps({"suite_peak_rss_kib_linux": usage.ru_maxrss,
                          "incoming_reference_bytes_s": args.peak_bytes,
                          "incoming_reference_records_s": args.peak_records,
                          "wire_bytes_per_fixture": wire_per_record}), flush=True)


if __name__ == "__main__":
    main()
