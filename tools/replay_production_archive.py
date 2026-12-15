#!/usr/bin/env python3
"""Python reference replay harness mirroring STRAP's native persistence pipeline.

Operates strictly on a separate copy of a ``history.sqlite`` archive (never the
original) and reconciles every CRC-verified captured frame through:

    captured -> structural validation -> attribution -> SQLite persistence
             -> conflict isolation -> hydration -> existing consumers

This is a Python reference replay (not native Swift/XCTest execution on Windows).
No device identifiers or raw physiological values are emitted in output summaries.
"""

from __future__ import annotations

import argparse
import ctypes
import hashlib
import shutil
import sqlite3
import sys
import time
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop.records import (  # noqa: E402
    V18_INNER_LEN,
    V20_INNER_LEN,
    V21_INNER_LEN,
    V22_INNER_LEN,
    V26_INNER_LEN,
    V20DrainQuality,
    decode_r16,
    decode_r17,
    decode_v18,
    decode_v20,
    decode_v21,
    decode_v22,
    decode_v26,
)
from whoop.revision_verification import CaptureReplay  # noqa: E402
from whoop.research_optical_coverage import V22LayoutCoverage, V26WireCoverage  # noqa: E402
from whoop.research_pip_parity import summarize_pip_ring_parity  # noqa: E402

# Match MGRawECGPacket.decodeVerifiedInner and HistoryDatabase, not the
# flexible decoder's minimum unpadded length of 1571.
R16_VERIFIED_LEN = 1572
R17_VERIFIED_LEN = 228
RECORDED_SOURCE_CONFIDENCE = frozenset({"verified_registry", "explicit_runtime", "owner_confirmed_same_band"})

SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS revision_evidence (
    source TEXT NOT NULL,
    revision INTEGER NOT NULL,
    epoch INTEGER NOT NULL,
    subsec INTEGER NOT NULL,
    sequence INTEGER NOT NULL,
    payload BLOB NOT NULL,
    PRIMARY KEY(source, revision, epoch, subsec, sequence, payload)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS revision_evidence_conflict (
    source TEXT NOT NULL,
    revision INTEGER NOT NULL,
    packet_type INTEGER NOT NULL,
    epoch INTEGER NOT NULL,
    subsec INTEGER NOT NULL,
    sequence INTEGER NOT NULL,
    first_payload_sha256 TEXT NOT NULL,
    conflicting_payload_sha256 TEXT NOT NULL,
    conflicting_payload BLOB NOT NULL,
    detected_unix INTEGER NOT NULL,
    PRIMARY KEY(source, revision, packet_type, epoch, subsec, sequence, conflicting_payload)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS capture_inventory (
    filename TEXT PRIMARY KEY,
    source TEXT,
    source_confidence TEXT NOT NULL DEFAULT 'unattributed',
    file_size INTEGER NOT NULL DEFAULT 0,
    modified_unix REAL NOT NULL DEFAULT 0,
    byte_offset INTEGER NOT NULL DEFAULT 0,
    v18_complete INTEGER NOT NULL DEFAULT 0,
    revision_complete INTEGER NOT NULL DEFAULT 0,
    status TEXT NOT NULL DEFAULT 'pending',
    attempted_records INTEGER NOT NULL DEFAULT 0,
    valid_records INTEGER NOT NULL DEFAULT 0,
    newly_inserted_records INTEGER NOT NULL DEFAULT 0,
    exact_duplicates INTEGER NOT NULL DEFAULT 0,
    cross_transport_duplicates INTEGER NOT NULL DEFAULT 0,
    conflicting_payloads INTEGER NOT NULL DEFAULT 0,
    rejected_records INTEGER NOT NULL DEFAULT 0,
    failed_transactions INTEGER NOT NULL DEFAULT 0,
    unattributed_records INTEGER NOT NULL DEFAULT 0,
    durably_persisted_records INTEGER NOT NULL DEFAULT 0,
    last_error TEXT,
    updated_unix REAL NOT NULL DEFAULT 0
);
"""


def _u16(b: bytes, i: int) -> int:
    return b[i] | (b[i + 1] << 8)


def _u32(b: bytes, i: int) -> int:
    return b[i] | (b[i + 1] << 8) | (b[i + 2] << 16) | (b[i + 3] << 24)


def _peak_rss_mib() -> float | None:
    if sys.platform == "win32":
        import ctypes.wintypes as wintypes

        class PROCESS_MEMORY_COUNTERS(ctypes.Structure):
            _fields_ = [
                ("cb", wintypes.DWORD),
                ("PageFaultCount", wintypes.DWORD),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
            ]

        kernel32 = ctypes.windll.kernel32
        kernel32.GetCurrentProcess.restype = wintypes.HANDLE
        kernel32.K32GetProcessMemoryInfo.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(PROCESS_MEMORY_COUNTERS),
            wintypes.DWORD,
        ]
        kernel32.K32GetProcessMemoryInfo.restype = wintypes.BOOL
        counters = PROCESS_MEMORY_COUNTERS()
        counters.cb = ctypes.sizeof(counters)
        handle = kernel32.GetCurrentProcess()
        if kernel32.K32GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb):
            return round(counters.PeakWorkingSetSize / (1024 * 1024), 2)
    else:
        try:
            import resource
            ru = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss
            # macOS returns bytes; Linux returns KiB.
            divisor = (1024 * 1024) if sys.platform == "darwin" else 1024
            return round(ru / divisor, 2)
        except Exception:
            pass
    return None


def validate_revision_frame(frame: bytes) -> tuple[bool, str | None]:
    """Mirror HistoryDatabase.validateRevisionFrame exactly."""
    n = len(frame)
    if not (13 <= n <= 4096):
        return False, f"invalid_length_{n}"
    pkt = frame[0]
    rev = frame[1]
    epoch = _u32(frame, 7)
    subsec = _u16(frame, 11)
    if subsec >= 32768:
        return False, f"invalid_subsec_{subsec}"
    if pkt == 0x2B:
        if rev == 16:
            if n != R16_VERIFIED_LEN or frame[-1] != 0 or decode_r16(frame) is None:
                return False, "r16_invalid_structure"
            return (True, None) if epoch > 0 else (False, "r16_zero_timestamp")
        if rev == 17:
            if n != R17_VERIFIED_LEN or frame[226] != 0 or frame[227] != 0:
                return False, "r17_invalid_structure"
            sample_count = _u16(frame, 24)
            if sample_count > 100 or decode_r17(frame) is None:
                return False, "r17_invalid_structure"
            return (True, None) if (epoch > 0 or sample_count > 0) else (False, "r17_control_or_zero_timestamp")
        if rev == 21:
            if n != V21_INNER_LEN:
                return False, f"v21_bad_length_{n}"
            accel_count = _u16(frame, 16)
            gyro_count = _u16(frame, 622)
            if accel_count > 100 or gyro_count > 100 or (accel_count == 0 and gyro_count == 0):
                return False, "v21_invalid_structure"
            return (True, None) if epoch > 0 else (False, "v21_zero_timestamp")
        return False, f"unsupported_live_revision_{rev}"
    if pkt == 0x2F:
        if rev == 16:
            if n != R16_VERIFIED_LEN or frame[-1] != 0 or decode_r16(frame) is None:
                return False, "r16_invalid_structure"
            return (True, None) if epoch > 0 else (False, "r16_zero_timestamp")
        if rev == 17:
            if n != R17_VERIFIED_LEN or frame[226] != 0 or frame[227] != 0 or decode_r17(frame) is None:
                return False, "r17_invalid_structure"
            return (True, None) if epoch > 0 else (False, "r17_zero_timestamp")
        if rev == 18:
            if n != V18_INNER_LEN:
                return False, f"v18_bad_length_{n}"
            return (True, None) if epoch > 0 else (False, "v18_zero_timestamp")
        if rev == 20:
            if n != V20_INNER_LEN:
                return False, f"v20_bad_length_{n}"
            for blk in range(5):
                if frame[18 + blk * 422] > 50:
                    return False, "v20_invalid_structure"
            return (True, None) if epoch > 0 else (False, "v20_zero_timestamp")
        if rev == 21:
            if n != V21_INNER_LEN:
                return False, f"v21_bad_length_{n}"
            accel_count = _u16(frame, 16)
            gyro_count = _u16(frame, 622)
            if accel_count > 100 or gyro_count > 100 or (accel_count == 0 and gyro_count == 0):
                return False, "v21_invalid_structure"
            return (True, None) if epoch > 0 else (False, "v21_zero_timestamp")
        if rev == 22:
            if n != V22_INNER_LEN:
                return False, f"v22_bad_length_{n}"
            return (True, None) if epoch > 0 else (False, "v22_zero_timestamp")
        if rev == 24:
            if n not in (24, V18_INNER_LEN):
                return False, f"v24_bad_length_{n}"
            return (True, None) if epoch > 0 else (False, "v24_zero_timestamp")
        if rev == 26:
            if n != V26_INNER_LEN:
                return False, f"v26_bad_length_{n}"
            return (True, None) if epoch > 0 else (False, "v26_zero_timestamp")
        return False, f"unsupported_historical_revision_{rev}"
    return False, f"unsupported_packet_type_0x{pkt:02X}"


def snapshot_db(conn: sqlite3.Connection) -> dict:
    rev_rows = Counter(
        dict(conn.execute("SELECT revision, COUNT(*) FROM revision_evidence GROUP BY revision").fetchall())
    )
    conflict_rows = Counter()
    try:
        conflict_rows = Counter(
            dict(conn.execute("SELECT revision, COUNT(*) FROM revision_evidence_conflict GROUP BY revision").fetchall())
        )
    except sqlite3.DatabaseError:
        pass
    history_samples = conn.execute("SELECT COUNT(*) FROM history_sample").fetchone()[0]
    inv_status = Counter()
    unattr_total = 0
    try:
        for st, cnt, unattr in conn.execute(
            "SELECT status, COUNT(*), COALESCE(SUM(unattributed_records), 0) FROM capture_inventory GROUP BY status"
        ):
            inv_status[st] = cnt
            unattr_total += int(unattr or 0)
    except sqlite3.DatabaseError:
        pass
    return {
        "history_sample": history_samples,
        "revision_evidence": dict(sorted(rev_rows.items())),
        "revision_evidence_conflict": dict(sorted(conflict_rows.items())),
        "capture_inventory_status": dict(sorted(inv_status.items())),
        "unattributed_isolated_total": unattr_total,
    }


def run_replay(
    archive_path: Path,
    copy_path: Path,
    capture_roots: list[Path],
    attributed_source: str | None = None,
) -> dict:
    copy_path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(archive_path, copy_path)
    for suffix in ("-wal", "-shm"):
        sidecar = Path(str(archive_path) + suffix)
        if sidecar.exists():
            shutil.copy2(sidecar, Path(str(copy_path) + suffix))

    conn = sqlite3.connect(str(copy_path))
    try:
        conn.execute("PRAGMA journal_mode=WAL")
        conn.execute("PRAGMA synchronous=NORMAL")
        conn.executescript(SCHEMA_SQL)
        conn.commit()
        before = snapshot_db(conn)

        files: list[Path] = []
        for root in capture_roots:
            if root.is_dir():
                files.extend(sorted(p for suffix in ("*.jsonl", "*.strapcap") for p in root.rglob(suffix)
                                    if p.is_file() and p.stat().st_size > 0))
            elif root.is_file() and root.stat().st_size > 0:
                files.append(root)
        seen_paths: set[Path] = set()
        unique_files: list[Path] = []
        for f in files:
            rf = f.resolve()
            if rf not in seen_paths:
                seen_paths.add(rf)
                unique_files.append(f)

        existing_sources: dict[str, tuple[str, str]] = {}
        for fn, src, confidence in conn.execute(
            "SELECT filename, source, source_confidence FROM capture_inventory WHERE source IS NOT NULL"
        ):
            existing_sources[fn] = (src, confidence)

        t0 = time.perf_counter()

        captured_by_rev: Counter[int] = Counter()
        unique_identities: dict[int, set[tuple[int, int, int, int]]] = defaultdict(set)
        eligible_by_rev: Counter[int] = Counter()
        newly_inserted_by_rev: Counter[int] = Counter()
        exact_dup_by_rev: Counter[int] = Counter()
        cross_dup_by_rev: Counter[int] = Counter()
        conflict_by_rev: Counter[int] = Counter()
        rejected_by_reason: Counter[str] = Counter()
        unattributed_by_rev: Counter[int] = Counter()
        hydrated_by_rev: Counter[int] = Counter()
        consumed_by_rev: Counter[int] = Counter()
        files_skipped_restart = 0

        additional_v18_epochs: set[int] = set()
        existing_v18_epochs: set[int] = set()
        provenance_by_rev: dict[int, Counter[str]] = defaultdict(Counter)
        source_resolution: Counter[str] = Counter()
        now_ts = int(time.time())
        r17_with_samples = 0
        r16_with_samples = 0
        r16_sample_count = 0
        r16_lead_pairs = 0
        r16_variability_unavailable = 0
        v26_decode_rejected = 0

        # Track unique inventory key across multi-root corpora (iOS uses a single flat captures dir).
        basename_counts = Counter(p.name for p in unique_files)

        def _inv_key(p: Path) -> str:
            if basename_counts[p.name] == 1:
                return p.name
            # A basename is not a unique file identity across multiple roots.
            # Never inherit a flat production registry entry for these files.
            return "replay-ambiguous:" + hashlib.sha256(str(p.resolve()).encode("utf-8")).hexdigest()

        for idx_file, path in enumerate(unique_files, start=1):
            if idx_file % 500 == 0:
                print(f"[replay] {idx_file}/{len(unique_files)} files...", file=sys.stderr, flush=True)
            st = path.stat()
            inv_key = _inv_key(path)
            replay = CaptureReplay()
            replay.ingest_file(path)
            recorded = existing_sources.get(path.name) if basename_counts[path.name] == 1 else None
            src = None
            if basename_counts[path.name] != 1:
                resolution = "ambiguous_basename"
            elif recorded and isinstance(recorded[0], str) and recorded[0].strip() and recorded[1] in RECORDED_SOURCE_CONFIDENCE:
                src = recorded[0]
                resolution = "recorded_source"
            elif recorded:
                resolution = "unverified_registry"
            elif attributed_source and attributed_source.strip():
                # Explicit counterfactual replay only. Never present this as
                # independently recorded device provenance.
                src = attributed_source
                resolution = "explicit_replay_assumption"
            else:
                resolution = "unattributed"
            source_resolution[resolution] += 1
            file_v18_missing_or_unverified = False
            unattr_in_file = 0
            file_attempted = 0
            file_valid = 0
            file_new = 0
            file_exact = 0
            file_cross = 0
            file_conf = 0
            file_rej = 0
            file_persisted = 0

            with conn:
                for item in replay.frames:
                    inner = item.inner
                    if not inner or inner[0] not in (0x2B, 0x2F) or len(inner) < 13:
                        continue
                    rev = inner[1]
                    captured_by_rev[rev] += 1
                    if item.synthetic:
                        provenance = "synthetic"
                    elif not item.crc_validated:
                        provenance = "crc_rejected"
                    elif not item.crc_verified:
                        provenance = "asserted_only"
                    else:
                        provenance = "wire_crc_verified"
                    provenance_by_rev[rev][provenance] += 1
                    if provenance != "wire_crc_verified":
                        file_attempted += 1
                        file_rej += 1
                        rejected_by_reason[f"rev{rev}:{provenance}"] += 1
                        if rev == 18:
                            file_v18_missing_or_unverified = True
                        continue
                    ok, reason = validate_revision_frame(inner)
                    seq = _u32(inner, 3)
                    epoch = _u32(inner, 7)
                    subsec = _u16(inner, 11)
                    if not ok:
                        file_attempted += 1
                        file_rej += 1
                        rejected_by_reason[f"rev{rev}:{reason}"] += 1
                        if rev == 18:
                            file_v18_missing_or_unverified = True
                        continue

                    unique_identities[rev].add((rev, epoch, subsec, seq))
                    if rev == 18:
                        eligible_by_rev[18] += 1
                        if conn.execute("SELECT 1 FROM history_sample WHERE unix=?", (epoch,)).fetchone():
                            # A timestamp match does not prove identical payload
                            # or device source. This harness does not insert V18.
                            existing_v18_epochs.add(epoch)
                        else:
                            additional_v18_epochs.add(epoch)
                            file_v18_missing_or_unverified = True
                        continue

                    file_attempted += 1
                    file_valid += 1
                    eligible_by_rev[rev] += 1
                    if src is None:
                        unattributed_by_rev[rev] += 1
                        unattr_in_file += 1
                        continue

                    existing = [
                        bytes(r[0])
                        for r in conn.execute(
                            "SELECT payload FROM revision_evidence WHERE source=? AND revision=? AND epoch=? AND subsec=? AND sequence=?",
                            (src, rev, epoch, subsec, seq),
                        ).fetchall()
                    ]
                    if any(p == inner for p in existing):
                        exact_dup_by_rev[rev] += 1
                        file_exact += 1
                        continue
                    same_transport = next((p for p in existing if p[0] == inner[0]), None)
                    if same_transport is not None:
                        conflict_by_rev[rev] += 1
                        file_conf += 1
                        conn.execute(
                            """INSERT OR IGNORE INTO revision_evidence_conflict(
                                source, revision, packet_type, epoch, subsec, sequence,
                                first_payload_sha256, conflicting_payload_sha256, conflicting_payload, detected_unix
                            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                            (
                                src, rev, inner[0], epoch, subsec, seq,
                                hashlib.sha256(same_transport).hexdigest(),
                                hashlib.sha256(inner).hexdigest(),
                                inner, now_ts,
                            ),
                        )
                        continue
                    is_cross = False
                    if existing:
                        if any(p[1:] == inner[1:] for p in existing):
                            is_cross = True
                            cross_dup_by_rev[rev] += 1
                            file_cross += 1
                        else:
                            conflict_by_rev[rev] += 1
                            file_conf += 1
                            conn.execute(
                                """INSERT OR IGNORE INTO revision_evidence_conflict(
                                    source, revision, packet_type, epoch, subsec, sequence,
                                    first_payload_sha256, conflicting_payload_sha256, conflicting_payload, detected_unix
                                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                                (
                                    src, rev, inner[0], epoch, subsec, seq,
                                    hashlib.sha256(existing[0]).hexdigest(),
                                    hashlib.sha256(inner).hexdigest(),
                                    inner, now_ts,
                                ),
                            )
                            continue
                    cur = conn.execute(
                        "INSERT OR IGNORE INTO revision_evidence(source, revision, epoch, subsec, sequence, payload) VALUES (?, ?, ?, ?, ?, ?)",
                        (src, rev, epoch, subsec, seq, inner),
                    )
                    rc = cur.rowcount
                    file_persisted += rc
                    if not is_cross and rc > 0:
                        newly_inserted_by_rev[rev] += rc
                        file_new += rc

                status = "completed" if src else ("isolated_unattributed" if unattr_in_file > 0 else "completed_v18_only")
                if file_v18_missing_or_unverified and status != "isolated_unattributed":
                    status = "partial_v18"
                stored_source, stored_confidence = recorded if recorded else (
                    src, "replay_assumption" if src else "unattributed"
                )
                conn.execute(
                    """INSERT OR REPLACE INTO capture_inventory(
                        filename, source, source_confidence, file_size, modified_unix, byte_offset,
                        v18_complete, revision_complete, status, attempted_records, valid_records,
                        newly_inserted_records, exact_duplicates, cross_transport_duplicates,
                        conflicting_payloads, rejected_records, failed_transactions,
                        unattributed_records, durably_persisted_records, last_error, updated_unix
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                    (
                        inv_key, stored_source, stored_confidence,
                        st.st_size, st.st_mtime, st.st_size, int(not file_v18_missing_or_unverified),
                        1 if (src is not None or unattr_in_file == 0) else 0,
                        status, file_attempted, file_valid, file_new, file_exact,
                        file_cross, file_conf, file_rej, 0, unattr_in_file, file_persisted,
                        None, float(now_ts),
                    ),
                )

        inv_map = {
            row[0]: (row[1], row[2], row[3])
            for row in conn.execute("SELECT filename, file_size, status, revision_complete FROM capture_inventory")
        }
        for path in unique_files:
            entry = inv_map.get(_inv_key(path))
            if entry and entry[0] == path.stat().st_size and entry[1] != "partial_v18" and (entry[2] == 1 or entry[1] == "isolated_unattributed"):
                files_skipped_restart += 1

        # Report only the selected source; unattributed captures never
        # become a zero-quality measurement.
        v20q = v22q = v26q = None
        pip_ring_parity = None
        if attributed_source:
            last_hydrated_identity: dict[int, tuple[int, int, int]] = {}
            v20q = V20DrainQuality()
            v22q = V22LayoutCoverage()
            v26q = V26WireCoverage()
            for rev, epoch, subsec, seq, payload in conn.execute(
                "SELECT revision, epoch, subsec, sequence, payload FROM revision_evidence WHERE source=? ORDER BY revision, epoch, subsec, sequence",
                (attributed_source,),
            ):
                payload_b = bytes(payload)
                key = (epoch, subsec, seq)
                if key == last_hydrated_identity.get(rev):
                    continue
                last_hydrated_identity[rev] = key
                hydrated_by_rev[rev] += 1
                if rev == 20:
                    rec = decode_v20(payload_b)
                    if rec is not None:
                        v20q.record(rec)
                        consumed_by_rev[20] += 1
                elif rev == 21 and decode_v21(payload_b) is not None:
                    consumed_by_rev[21] += 1
                elif rev == 26:
                    wave = decode_v26(payload_b)
                    if wave is not None:
                        consumed_by_rev[26] += 1
                        v26q.record(payload_b, wave)
                    else:
                        v26_decode_rejected += 1
                elif rev == 16:
                    # Do not count previously stored malformed rows as decoded.
                    rec16 = decode_r16(payload_b) if validate_revision_frame(payload_b)[0] else None
                    if rec16 is not None:
                        consumed_by_rev[16] += 1
                        r16_with_samples += int(bool(rec16.samples))
                        r16_sample_count += len(rec16.samples)
                        r16_lead_pairs += len(rec16.lead_i)
                        r16_variability_unavailable += int(rec16.status.variability_raw is None)
                elif rev == 17:
                    rec17 = decode_r17(payload_b)
                    if rec17 is not None:
                        consumed_by_rev[17] += 1
                        if len(rec17.samples) > 0:
                            r17_with_samples += 1
                elif rev == 22:
                    rec22 = decode_v22(payload_b)
                    if rec22 is not None:
                        # A raw retained record is decodable as an envelope even
                        # when its inner tagged layout is unknown. Report that
                        # distinction separately; no unknown tag is promoted.
                        consumed_by_rev[22] += 1
                        v22q.record(rec22)
            pip_ring_parity = summarize_pip_ring_parity(conn, attributed_source)

        elapsed = time.perf_counter() - t0
        after = snapshot_db(conn)
    finally:
        conn.close()

    def _native_consumer_reach(rev: int) -> dict:
        if rev == 18:
            return {
                "pipeline": "history_sample -> SleepDetect/Recovery/HRV/Steps (full 72h+ retained window)",
                "preexisting_history_sample_rows": before["history_sample"],
                "additional_captured_epochs_not_inserted_by_harness": len(additional_v18_epochs),
            }
        if rev in (20, 26):
            return {
                "pipeline": "optical_respiratory_burst (full-night rebuild up to 2048 bursts) + latestRevisionFrames(300) tail",
                "relaunch_raw_tail_cap": min(hydrated_by_rev[rev], 300),
                "full_night_optical_burst_eligible_frames": hydrated_by_rev[rev],
            }
        if rev == 21:
            return {
                "pipeline": "latestRevisionFrames(300) tail -> PhysiologicalFeatureProvider.imuByUnix / NativeIMUClassifierEvidence",
                "relaunch_raw_tail_cap": min(hydrated_by_rev[21], 300),
                "durable_only_beyond_tail": max(0, hydrated_by_rev[21] - 300),
            }
        if rev == 17:
            return {
                "pipeline": "latestRevisionFrames(300) tail -> NativeDeepTelemetry.ecgSummary / PhysiologicalFeatureProvider.ecgByUnix; passiveECG requires sampleCount > 0",
                "relaunch_raw_tail_cap": min(hydrated_by_rev[17], 300),
                "frames_with_waveform_samples": r17_with_samples,
            }
        return {"relaunch_raw_tail_cap": min(hydrated_by_rev[rev], 300)}

    return {
        "mode": "python_reference_replay",
        "files_examined": len(unique_files),
        # Every file was replayed in this run. This is only a model of
        # restart eligibility, not a measured O(1) skip.
        "restart_o1_skipped_files": 0,
        "restart_eligible_files": files_skipped_restart,
        "source_resolution_files": dict(sorted(source_resolution.items())),
        "v18_epoch_comparison": {
            "existing_distinct_epochs": len(existing_v18_epochs),
            "missing_distinct_epochs": len(additional_v18_epochs),
            "comparison_scope": "timestamp_only_not_payload_or_source",
            "inserted_by_reference_harness": 0,
        },
        "elapsed_seconds": round(elapsed, 3),
        "peak_rss_mib": _peak_rss_mib(),
        "before": before,
        "after": after,
        "per_revision": {
            str(rev): {
                "captured_frames": captured_by_rev[rev],
                "crc_provenance": dict(sorted(provenance_by_rev[rev].items())),
                "unique_identities": len(unique_identities[rev]),
                "eligible_records": eligible_by_rev[rev],
                "newly_persisted": newly_inserted_by_rev[rev],
                "exact_duplicates": exact_dup_by_rev[rev],
                "cross_transport_duplicates": cross_dup_by_rev[rev],
                "conflicts": conflict_by_rev[rev],
                "unattributed": unattributed_by_rev[rev],
                "hydrated_and_decodable": consumed_by_rev[rev] if rev != 18 else 0,
                "native_swift_consumer_reach": _native_consumer_reach(rev),
            }
            for rev in sorted(set(captured_by_rev) | set(eligible_by_rev))
        },
        "v20_optical_container_quality": (
            v20q.diagnostic_summary() if v20q is not None else None
        ),
        "r16_archive_decode": ({
            "frames": consumed_by_rev[16],
            "frames_with_waveform_samples": r16_with_samples,
            "declared_samples": r16_sample_count,
            "declared_lead_pairs": r16_lead_pairs,
            "variability_unavailable_frames": r16_variability_unavailable,
        } if attributed_source else None),
        "v26_wire_reconstruction": ({
            **v26q.summary(), "decode_rejected_frames": v26_decode_rejected,
        } if v26q is not None else None),
        "v22_reference_layout_coverage": (
            v22q.summary() if v22q is not None else None
        ),
        "r22_tag5_r26_ring_parity": pip_ring_parity,
        "rejected_by_reason": dict(rejected_by_reason),
    }


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--archive", required=True)
    parser.add_argument("--copy-out", required=True)
    parser.add_argument("--capture-root", action="append", required=True)
    parser.add_argument("--attribute-all-source", default=None)
    parser.add_argument("--json-out", default=None)
    args = parser.parse_args(argv)

    import json
    result = run_replay(
        archive_path=Path(args.archive),
        copy_path=Path(args.copy_out),
        capture_roots=[Path(r) for r in args.capture_root],
        attributed_source=args.attribute_all_source,
    )
    rendered = json.dumps(result, indent=2)
    print(rendered)
    if args.json_out:
        Path(args.json_out).write_text(rendered, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
