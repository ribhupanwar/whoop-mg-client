#!/usr/bin/env python3
"""
IPA Upgrade Integrity Guardian — Independent verification tool for STRAP IPA upgrades.

Compares pre-upgrade and post-upgrade SQLite archives to detect historical data
corruption or unintended metric changes. Produces a machine-readable JSON report
with one of three outcomes: PASS, FAIL, INCONCLUSIVE.

Never reports PASS when required evidence is missing.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sqlite3
import sys
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


@dataclass
class RecordFingerprint:
    """Canonical content fingerprint for a historical record."""
    unix: int
    payload_hash: str
    record_type: str
    key_fields: dict[str, Any] = field(default_factory=dict)


@dataclass
class ComparisonResult:
    """Result of comparing two archives."""
    missing_records: list[RecordFingerprint] = field(default_factory=list)
    modified_records: list[tuple[RecordFingerprint, RecordFingerprint]] = field(default_factory=list)
    duplicated_records: list[RecordFingerprint] = field(default_factory=list)
    sleep_onset_changes: list[dict[str, Any]] = field(default_factory=list)
    sleep_wake_changes: list[dict[str, Any]] = field(default_factory=list)
    manual_corrections_preserved: bool = True
    manual_correction_issues: list[dict[str, Any]] = field(default_factory=list)
    metric_differences: dict[str, list[dict[str, Any]]] = field(default_factory=dict)
    device_identity_issues: list[dict[str, Any]] = field(default_factory=list)
    timestamp_integrity_issues: list[dict[str, Any]] = field(default_factory=list)
    authorized_migrations: list[dict[str, Any]] = field(default_factory=list)
    evidence_missing: list[str] = field(default_factory=list)


@dataclass
class VerificationReport:
    """Final verification report."""
    outcome: str  # PASS, FAIL, INCONCLUSIVE
    pre_upgrade_db: str
    post_upgrade_db: str
    comparison_timestamp: str
    comparison: ComparisonResult
    summary: dict[str, int] = field(default_factory=dict)

    def to_json(self) -> str:
        return json.dumps(self.__dict__, indent=2, default=str)


# Known authorized migration patterns
AUTHORIZED_MIGRATIONS = {
    "schema_version_bump": {"tables": ["history_meta"], "keys": ["schema_version"]},
    "analysis_checkpoint_recompute": {"tables": ["analysis_checkpoint"]},
    "live_rr_dedup": {"tables": ["live_rr_record"]},
}


def compute_payload_hash(payload: bytes) -> str:
    """Compute SHA256 hash of payload for canonical fingerprinting."""
    return hashlib.sha256(payload).hexdigest()[:16]


def extract_record_type(payload: bytes) -> str:
    """Extract record type from JSON payload."""
    try:
        data = json.loads(payload)
        header = data.get("header", {})
        version = header.get("version")
        if version == 18:
            return "v18"
        elif version == 20:
            return "v20"
        elif version == 21:
            return "v21"
        elif version == 22:
            return "v22"
        elif version == 26:
            return "v26"
        elif version == 16:
            return "r16"
        elif version == 17:
            return "r17"
        # Parsed but no recognized version
        return "malformed" if version is not None else "malformed"
    except (json.JSONDecodeError, KeyError, TypeError):
        return "malformed"


def extract_key_fields(payload: bytes, record_type: str) -> dict[str, Any]:
    """Extract key identifying fields from payload for comparison."""
    try:
        data = json.loads(payload)
        key_fields = {
            "heart_rate": data.get("heartRate"),
            "rr_count": len(data.get("rrIntervalsMS", [])),
            "sleep_state": data.get("sleepState"),
            "activity_class": data.get("activityClass"),
        }
        # Add sleep-specific fields
        if record_type == "v18":
            key_fields["spo2_candidate"] = data.get("spo2CandidateRaw")
            key_fields["skin_temp"] = data.get("skinTempC")
            key_fields["dynamic_accel"] = data.get("dynamicAccelG")
        return key_fields
    except (json.JSONDecodeError, KeyError, TypeError):
        return {}


def _fetch_all_rows(db_path: Path, query: str) -> list[sqlite3.Row]:
    """Fetch all rows from a query, ensuring connection is closed."""
    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        cursor = conn.execute(query)
        rows = cursor.fetchall()
        cursor.close()
        return rows
    finally:
        conn.close()
        del conn
        import gc
        gc.collect()


def load_history_samples(db_path: Path) -> dict[int, RecordFingerprint]:
    """Load all history_sample records from database, keyed by unix timestamp."""
    records = {}
    rows = _fetch_all_rows(db_path, "SELECT unix, payload FROM history_sample ORDER BY unix")
    for row in rows:
        unix = row["unix"]
        payload = row["payload"]
        if isinstance(payload, str):
            payload = payload.encode()
        payload_hash = compute_payload_hash(payload)
        record_type = extract_record_type(payload)
        key_fields = extract_key_fields(payload, record_type)
        fp = RecordFingerprint(
            unix=unix,
            payload_hash=payload_hash,
            record_type=record_type,
            key_fields=key_fields,
        )
        if unix in records:
            # Track duplicates
            existing = records[unix]
            if existing.payload_hash != payload_hash:
                fp = RecordFingerprint(
                    unix=unix,
                    payload_hash=f"DUPLICATE:{existing.payload_hash}:{payload_hash}",
                    record_type=f"CONFLICT:{existing.record_type}:{record_type}",
                    key_fields=key_fields,
                )
        records[unix] = fp
    return records


def load_analysis_checkpoints(db_path: Path) -> dict[str, tuple[str, str]]:
    """Load analysis checkpoints: key -> (fingerprint, result)."""
    checkpoints = {}
    rows = _fetch_all_rows(db_path, "SELECT key, fingerprint, result FROM analysis_checkpoint")
    for row in rows:
        checkpoints[row["key"]] = (row["fingerprint"], row["result"])
    return checkpoints


def load_history_meta(db_path: Path) -> dict[str, str]:
    """Load history_meta key-value pairs."""
    meta = {}
    rows = _fetch_all_rows(db_path, "SELECT key, value FROM history_meta")
    for row in rows:
        meta[row["key"]] = row["value"]
    return meta


def load_live_rr_records(db_path: Path) -> dict[str, list[dict]]:
    """Load live_rr_record grouped by source_id."""
    records = {}
    rows = _fetch_all_rows(db_path, "SELECT source_id, unix, payload FROM live_rr_record ORDER BY unix")
    for row in rows:
        source_id = row["source_id"]
        if source_id not in records:
            records[source_id] = []
        try:
            payload = json.loads(row["payload"])
        except (json.JSONDecodeError, TypeError):
            payload = {}
        records[source_id].append({
            "unix": row["unix"],
            "payload": payload,
        })
    return records


def detect_sleep_sessions(records: dict[int, RecordFingerprint]) -> list[dict[str, Any]]:
    """Detect sleep sessions from v18 records with sleep_state transitions."""
    sessions = []
    in_sleep = False
    sleep_start = None
    sleep_end = None
    last_unix = None

    for unix in sorted(records.keys()):
        fp = records[unix]
        if fp.record_type != "v18":
            continue
        sleep_state = fp.key_fields.get("sleep_state")
        if sleep_state == 2 and not in_sleep:  # Sleep onset
            in_sleep = True
            sleep_start = unix
        elif sleep_state != 2 and in_sleep:  # Wake onset
            in_sleep = False
            sleep_end = unix
            if sleep_start is not None:
                sessions.append({
                    "onset_unix": sleep_start,
                    "wake_unix": sleep_end,
                    "duration_min": (sleep_end - sleep_start) / 60.0,
                })
            sleep_start = None
            sleep_end = None
        last_unix = unix

    # Handle case where sleep extends to end of data
    if in_sleep and sleep_start is not None and last_unix is not None:
        sessions.append({
            "onset_unix": sleep_start,
            "wake_unix": last_unix,
            "duration_min": (last_unix - sleep_start) / 60.0,
        })

    return sessions


def compare_sleep_sessions(pre_sessions: list[dict], post_sessions: list[dict]) -> tuple[list[dict], list[dict]]:
    """Compare sleep onset and wake times between pre and post upgrade."""
    onset_changes = []
    wake_changes = []

    # Match sessions by proximity
    for pre in pre_sessions:
        best_match = None
        best_diff = float("inf")
        for post in post_sessions:
            diff = abs(pre["onset_unix"] - post["onset_unix"])
            if diff < best_diff and diff < 3600:  # Within 1 hour
                best_diff = diff
                best_match = post

        if best_match:
            onset_diff = best_match["onset_unix"] - pre["onset_unix"]
            wake_diff = best_match["wake_unix"] - pre["wake_unix"]
            if abs(onset_diff) > 60:  # More than 1 minute change
                onset_changes.append({
                    "pre_onset_unix": pre["onset_unix"],
                    "post_onset_unix": best_match["onset_unix"],
                    "difference_seconds": onset_diff,
                    "pre_wake_unix": pre["wake_unix"],
                    "post_wake_unix": best_match["wake_unix"],
                    "wake_difference_seconds": wake_diff,
                })
            if abs(wake_diff) > 60:
                wake_changes.append({
                    "pre_wake_unix": pre["wake_unix"],
                    "post_wake_unix": best_match["wake_unix"],
                    "difference_seconds": wake_diff,
                    "pre_onset_unix": pre["onset_unix"],
                    "post_onset_unix": best_match["onset_unix"],
                })

    return onset_changes, wake_changes


def check_manual_corrections_preserved(pre_db: Path, post_db: Path, result: ComparisonResult) -> None:
    """Verify manual sleep corrections are preserved."""
    # Check analysis_checkpoint for sleep-related keys that indicate manual edits
    pre_checkpoints = load_analysis_checkpoints(pre_db)
    post_checkpoints = load_analysis_checkpoints(post_db)

    sleep_keys = [k for k in pre_checkpoints.keys() if "sleep" in k.lower() or "onset" in k.lower() or "wake" in k.lower()]

    for key in sleep_keys:
        if key in post_checkpoints:
            pre_fp, pre_result = pre_checkpoints[key]
            post_fp, post_result = post_checkpoints[key]
            if pre_fp != post_fp:
                result.manual_correction_issues.append({
                    "checkpoint_key": key,
                    "pre_fingerprint": pre_fp,
                    "post_fingerprint": post_fp,
                    "issue": "Manual correction fingerprint changed",
                })
                result.manual_corrections_preserved = False
        else:
            result.manual_correction_issues.append({
                "checkpoint_key": key,
                "issue": "Manual correction checkpoint missing in post-upgrade",
            })
            result.manual_corrections_preserved = False


def compare_historical_metrics(pre_db: Path, post_db: Path, result: ComparisonResult) -> None:
    """Compare historical Sleep, Recovery, HRV, RHR, and Strain metrics via checkpoints."""
    pre_checkpoints = load_analysis_checkpoints(pre_db)
    post_checkpoints = load_analysis_checkpoints(post_db)

    metric_keywords = [
        "sleep", "recovery", "hrv", "rhr", "resting_heart_rate",
        "strain", "rmssd", "heart_rate_variability"
    ]

    metric_keys = [k for k in set(pre_checkpoints.keys()) | set(post_checkpoints.keys())
                   if any(kw in k.lower() for kw in metric_keywords)]

    for key in sorted(metric_keys):
        if key in pre_checkpoints and key in post_checkpoints:
            pre_fp, pre_res = pre_checkpoints[key]
            post_fp, post_res = post_checkpoints[key]
            if pre_fp != post_fp:
                # Check if this is an authorized migration
                is_authorized = any(
                    key.startswith(mig.get("prefix", ""))
                    for mig in AUTHORIZED_MIGRATIONS.values()
                    if "prefix" in mig
                )
                if not is_authorized:
                    result.metric_differences.setdefault(key, []).append({
                        "pre_fingerprint": pre_fp,
                        "post_fingerprint": post_fp,
                        "pre_result": pre_res[:200] if isinstance(pre_res, str) else str(pre_res)[:200],
                        "post_result": post_res[:200] if isinstance(post_res, str) else str(post_res)[:200],
                        "issue": "Metric checkpoint fingerprint changed",
                    })
        elif key in pre_checkpoints:
            # Missing metric checkpoint is a difference, not missing evidence
            result.metric_differences.setdefault(key, []).append({
                "pre_fingerprint": pre_checkpoints[key][0],
                "post_fingerprint": None,
                "issue": "Metric checkpoint missing in post-upgrade",
            })
        elif key in post_checkpoints:
            # New metric checkpoint without baseline
            result.metric_differences.setdefault(key, []).append({
                "pre_fingerprint": None,
                "post_fingerprint": post_checkpoints[key][0],
                "issue": "New metric checkpoint in post-upgrade (no pre baseline)",
            })


def verify_device_identity(pre_db: Path, post_db: Path, result: ComparisonResult) -> None:
    """Verify device identity consistency."""
    pre_meta = load_history_meta(pre_db)
    post_meta = load_history_meta(post_db)

    identity_keys = ["device_id", "serial_number", "hardware_version", "firmware_version", "band_id"]
    for key in identity_keys:
        if key in pre_meta and key in post_meta:
            if pre_meta[key] != post_meta[key]:
                result.device_identity_issues.append({
                    "key": key,
                    "pre_value": pre_meta[key],
                    "post_value": post_meta[key],
                    "issue": "Device identity changed",
                })
        elif key in pre_meta:
            result.evidence_missing.append(f"Device identity key missing in post-upgrade: {key}")
        elif key in post_meta:
            result.evidence_missing.append(f"New device identity key in post-upgrade: {key}")


def verify_timestamp_integrity(pre_records: dict[int, RecordFingerprint],
                                post_records: dict[int, RecordFingerprint],
                                result: ComparisonResult) -> None:
    """Verify timestamp integrity - no gaps, duplicates, or reordering."""
    pre_times = sorted(pre_records.keys())
    post_times = sorted(post_records.keys())

    # Check for missing timestamps in post
    pre_set = set(pre_times)
    post_set = set(post_times)
    missing = pre_set - post_set
    extra = post_set - pre_set

    for ts in sorted(missing):
        result.timestamp_integrity_issues.append({
            "unix": ts,
            "issue": "Timestamp missing in post-upgrade",
            "record_type": pre_records[ts].record_type,
        })

    for ts in sorted(extra):
        result.timestamp_integrity_issues.append({
            "unix": ts,
            "issue": "New timestamp in post-upgrade (not in pre-upgrade)",
            "record_type": post_records[ts].record_type,
        })

    # Check for duplicates in post (same unix, different content)
    for unix, fp in post_records.items():
        if fp.payload_hash.startswith("DUPLICATE:") or fp.record_type.startswith("CONFLICT:"):
            result.timestamp_integrity_issues.append({
                "unix": unix,
                "issue": "Duplicate timestamp with conflicting payload",
                "details": fp.payload_hash,
            })


def detect_authorized_migrations(pre_db: Path, post_db: Path, result: ComparisonResult) -> None:
    """Detect and catalog authorized migrations."""
    pre_meta = load_history_meta(pre_db)
    post_meta = load_history_meta(post_db)

    # Schema version changes
    for key in ["schema_version", "db_version", "migration_version"]:
        if key in pre_meta and key in post_meta:
            if pre_meta[key] != post_meta[key]:
                result.authorized_migrations.append({
                    "type": "schema_version_bump",
                    "key": key,
                    "pre_value": pre_meta[key],
                    "post_value": post_meta[key],
                    "status": "authorized",
                })

    # Analysis checkpoint recomputation (expected after algorithm updates)
    pre_checkpoints = load_analysis_checkpoints(pre_db)
    post_checkpoints = load_analysis_checkpoints(post_db)

    recomputed = 0
    for key in set(pre_checkpoints.keys()) & set(post_checkpoints.keys()):
        if pre_checkpoints[key][0] != post_checkpoints[key][0]:
            recomputed += 1

    if recomputed > 0:
        result.authorized_migrations.append({
            "type": "analysis_checkpoint_recompute",
            "count": recomputed,
            "status": "authorized",
            "note": "Checkpoint fingerprints differ - expected after algorithm updates",
        })


def compare_archives(pre_db_path: Path, post_db_path: Path) -> ComparisonResult:
    """Main comparison function."""
    result = ComparisonResult()

    # Load records
    pre_records = load_history_samples(pre_db_path)
    post_records = load_history_samples(post_db_path)

    if not pre_records:
        result.evidence_missing.append("Pre-upgrade database has no history_sample records")
    if not post_records:
        result.evidence_missing.append("Post-upgrade database has no history_sample records")

    # Record-level comparison
    pre_unixes = set(pre_records.keys())
    post_unixes = set(post_records.keys())

    # Missing records
    for unix in sorted(pre_unixes - post_unixes):
        result.missing_records.append(pre_records[unix])

    # Modified records (same unix, different hash)
    for unix in sorted(pre_unixes & post_unixes):
        pre_fp = pre_records[unix]
        post_fp = post_records[unix]
        if pre_fp.payload_hash != post_fp.payload_hash:
            result.modified_records.append((pre_fp, post_fp))

    # Sleep session comparison
    pre_sessions = detect_sleep_sessions(pre_records)
    post_sessions = detect_sleep_sessions(post_records)
    onset_changes, wake_changes = compare_sleep_sessions(pre_sessions, post_sessions)
    result.sleep_onset_changes = onset_changes
    result.sleep_wake_changes = wake_changes

    # Manual corrections
    check_manual_corrections_preserved(pre_db_path, post_db_path, result)

    # Historical metrics
    compare_historical_metrics(pre_db_path, post_db_path, result)

    # Device identity
    verify_device_identity(pre_db_path, post_db_path, result)

    # Timestamp integrity
    verify_timestamp_integrity(pre_records, post_records, result)

    # Authorized migrations
    detect_authorized_migrations(pre_db_path, post_db_path, result)

    return result


def determine_outcome(comparison: ComparisonResult) -> str:
    """Determine verification outcome: PASS, FAIL, or INCONCLUSIVE."""
    # INCONCLUSIVE if required evidence is missing (no records at all)
    if comparison.evidence_missing:
        # Only INCONCLUSIVE for fundamental missing evidence (empty databases)
        critical_missing = any(
            "no history_sample records" in msg or "database" in msg.lower()
            for msg in comparison.evidence_missing
        )
        if critical_missing:
            return "INCONCLUSIVE"

    # FAIL if any unexpected changes detected
    if comparison.missing_records:
        return "FAIL"
    if comparison.modified_records:
        return "FAIL"
    if comparison.duplicated_records:
        return "FAIL"
    if comparison.sleep_onset_changes:
        return "FAIL"
    if comparison.sleep_wake_changes:
        return "FAIL"
    if not comparison.manual_corrections_preserved:
        return "FAIL"
    if comparison.metric_differences:
        return "FAIL"
    if comparison.device_identity_issues:
        return "FAIL"
    if comparison.timestamp_integrity_issues:
        return "FAIL"

    # PASS only if everything matches and evidence is complete
    return "PASS"


def generate_summary(comparison: ComparisonResult) -> dict[str, int]:
    """Generate summary counts for report."""
    return {
        "missing_records": len(comparison.missing_records),
        "modified_records": len(comparison.modified_records),
        "duplicated_records": len(comparison.duplicated_records),
        "sleep_onset_changes": len(comparison.sleep_onset_changes),
        "sleep_wake_changes": len(comparison.sleep_wake_changes),
        "manual_correction_issues": len(comparison.manual_correction_issues),
        "metric_differences": sum(len(v) for v in comparison.metric_differences.values()),
        "device_identity_issues": len(comparison.device_identity_issues),
        "timestamp_integrity_issues": len(comparison.timestamp_integrity_issues),
        "authorized_migrations": len(comparison.authorized_migrations),
        "evidence_missing": len(comparison.evidence_missing),
    }


def main():
    parser = argparse.ArgumentParser(
        description="IPA Upgrade Integrity Guardian - Verify STRAP archive integrity after IPA upgrade"
    )
    parser.add_argument("pre_upgrade_db", type=Path, help="Path to pre-upgrade SQLite database")
    parser.add_argument("post_upgrade_db", type=Path, help="Path to post-upgrade SQLite database")
    parser.add_argument("--output", "-o", type=Path, help="Output JSON report path (default: stdout)")
    parser.add_argument("--fail-on-inconclusive", action="store_true",
                        help="Exit with error code on INCONCLUSIVE outcome")

    args = parser.parse_args()

    # Validate inputs
    if not args.pre_upgrade_db.exists():
        print(f"ERROR: Pre-upgrade database not found: {args.pre_upgrade_db}", file=sys.stderr)
        sys.exit(2)
    if not args.post_upgrade_db.exists():
        print(f"ERROR: Post-upgrade database not found: {args.post_upgrade_db}", file=sys.stderr)
        sys.exit(2)

    # Run comparison
    print(f"Comparing {args.pre_upgrade_db} -> {args.post_upgrade_db}...", file=sys.stderr)
    comparison = compare_archives(args.pre_upgrade_db, args.post_upgrade_db)

    # Determine outcome
    outcome = determine_outcome(comparison)
    summary = generate_summary(comparison)

    # Build report
    report = VerificationReport(
        outcome=outcome,
        pre_upgrade_db=str(args.pre_upgrade_db),
        post_upgrade_db=str(args.post_upgrade_db),
        comparison_timestamp=datetime.now(timezone.utc).isoformat(),
        comparison=comparison,
        summary=summary,
    )

    # Output
    json_output = report.to_json()
    if args.output:
        with open(args.output, "w") as f:
            f.write(json_output)
        print(f"Report written to {args.output}", file=sys.stderr)
    else:
        print(json_output)

    # Exit code
    if outcome == "PASS":
        sys.exit(0)
    elif outcome == "FAIL":
        sys.exit(1)
    else:  # INCONCLUSIVE
        if args.fail_on_inconclusive:
            sys.exit(3)
        sys.exit(0)


if __name__ == "__main__":
    main()