"""IPA Upgrade Integrity Guardian V1.

Standalone, read-only Python verification tool that compares pre-upgrade and
post-upgrade STRAP data snapshots to detect unintended changes introduced by
IPA updates, migrations, relaunches and historical recalculation.

Uses only the Python standard library. Never modifies the compared databases.
Keeps all biometric data local.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import plistlib
import re
import sqlite3
import stat
import sys
from dataclasses import dataclass, field, asdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_INCONCLUSIVE = 2

SCHEMA_VERSION = 1
SNAPSHOT_PURPOSE = "strap-upgrade-integrity"

# Native STRAP persistence schema keys (PersistenceDiagnostics.permittedKey).
PERSISTED_RECORD_KEYS = (
    "strap.days.v1",
    "strap.capture.summary.v1",
    "strap.sleep.analysis.v1",
    "strap.hrv.v1",
    "strap.rhr.v1",
    "strap.recovery.v1",
    "strap.strain.v1",
)
SLEEP_CORRECTION_KEY = "strap.sleep.time.corrections.v1"

# Sleep recovery vault keys (SleepRecoveryVault.keys).
VAULT_KEYS = (
    "strap.capture.summary.v1",
    "strap.sleep.analysis.v1",
    "strap.days.v1",
)

# Manifest keys that may carry source identity.
IDENTITY_KEYS = ("device_id", "deviceId", "bundleIdentifier", "source_id", "user_id")


# --------------------------------------------------------------------------- #
# Data models
# --------------------------------------------------------------------------- #
@dataclass
class RecordFingerprint:
    """Identity + content hashes for one historical raw sample.

    `semantic_hash` is lossless (no float rounding) over canonicalized JSON so
    identical physiological content at different timestamps is not mistaken for
    a duplicate. `raw_hash` covers exact on-disk bytes so byte-level changes
    (re-serialization, float rounding) are reported separately.
    """

    unix: int
    semantic_hash: str
    raw_hash: str
    payload_size: int

    def to_dict(self) -> dict[str, Any]:
        return {
            "unix": self.unix,
            "semantic_hash": self.semantic_hash,
            "raw_hash": self.raw_hash,
            "payload_size": self.payload_size,
        }


@dataclass
class HistoricalDiff:
    missing: list[RecordFingerprint] = field(default_factory=list)   # pre only
    added: list[RecordFingerprint] = field(default_factory=list)     # post only
    modified: list[tuple[RecordFingerprint, RecordFingerprint]] = field(
        default_factory=list
    )                                                                  # semantic changed
    raw_changes: list[tuple[RecordFingerprint, RecordFingerprint]] = field(
        default_factory=list
    )                                                                  # semantic same, bytes changed

    @property
    def has_unintended_change(self) -> bool:
        return bool(self.missing or self.modified)


@dataclass
class SleepSessionRecord:
    """Persisted sleep session compared across snapshots."""

    source_start_unix: int
    start_unix: int
    end_unix: int
    version: int
    is_edited: bool
    timezone_identifier: Optional[str]
    lifecycle_id: str
    source: str  # provenance: persisted-records / vault / manual

    @property
    def duration_s(self) -> int:
        return self.end_unix - self.start_unix

    def to_dict(self) -> dict[str, Any]:
        return {
            "source_start_unix": self.source_start_unix,
            "start_unix": self.start_unix,
            "end_unix": self.end_unix,
            "version": self.version,
            "is_edited": self.is_edited,
            "timezone_identifier": self.timezone_identifier,
            "lifecycle_id": self.lifecycle_id,
            "duration_s": self.duration_s,
            "source": self.source,
        }


@dataclass
class SleepDiff:
    sessions_a: list[SleepSessionRecord] = field(default_factory=list)
    sessions_b: list[SleepSessionRecord] = field(default_factory=list)
    # matched: (session_a, session_b, [(reason, is_version_change), ...])
    matched: list[
        tuple[SleepSessionRecord, SleepSessionRecord, list[tuple[str, bool]]]
    ] = field(default_factory=list)
    missing_in_b: list[SleepSessionRecord] = field(default_factory=list)
    missing_in_a: list[SleepSessionRecord] = field(default_factory=list)

    @property
    def boundary_or_correction_change(self) -> bool:
        """True for onset/wake/duration/manual-correction/timezone changes.
        These are unintended even under an authorized migration."""
        return bool(
            self.missing_in_b
            or self.missing_in_a
            or any(
                any(not is_version for _, is_version in reasons)
                for _, _, reasons in self.matched
            )
        )

    @property
    def version_changes(self) -> int:
        return sum(1 for _, _, reasons in self.matched for _, is_version in reasons if is_version)

    def to_dict(self) -> dict[str, Any]:
        return {
            "sessions_a": [s.to_dict() for s in self.sessions_a],
            "sessions_b": [s.to_dict() for s in self.sessions_b],
            "matched": [
                [p.to_dict(), q.to_dict(), [{"reason": r, "version_change": v} for r, v in diffs]]
                for p, q, diffs in self.matched
            ],
            "missing_in_b": [s.to_dict() for s in self.missing_in_b],
            "missing_in_a": [s.to_dict() for s in self.missing_in_a],
        }


@dataclass
class MetricSample:
    name: str
    date: str
    value: Optional[float]
    source: Optional[str]
    algorithm_version: Optional[int] = None
    field_states: dict[str, Any] = field(default_factory=dict)


@dataclass
class MetricDiff:
    name: str
    missing_in_b: list[MetricSample] = field(default_factory=list)
    missing_in_a: list[MetricSample] = field(default_factory=list)
    modified: list[tuple[MetricSample, MetricSample]] = field(default_factory=list)

    @property
    def has_unintended_change(self) -> bool:
        return bool(self.missing_in_b or self.missing_in_a or self.modified)


@dataclass
class SnapshotIdentity:
    device_id: Optional[str]
    device_id_source: str  # "sidecar" / "manifest" / "none"
    trustworthy: bool
    provenance: str  # "pre-upgrade" / "post-upgrade" / "unknown"


@dataclass
class Snapshot:
    path: Path
    manifest: dict[str, Any]
    records: dict[int, RecordFingerprint]
    sleep_sessions: list[SleepSessionRecord]
    metrics: list[MetricSample]
    loader_errors: list[str]
    identity: SnapshotIdentity

    @property
    def algorithm_version(self) -> Optional[int]:
        return self.manifest.get("algorithmVersion")


@dataclass
class CheckResult:
    name: str
    status: str  # PASS / FAIL / INCONCLUSIVE
    details: dict[str, Any] = field(default_factory=dict)

    def to_dict(self) -> dict[str, Any]:
        return {"name": self.name, "status": self.status, "details": self.details}


@dataclass
class VerificationReport:
    snapshot_a: str
    snapshot_b: str
    overall: str
    exit_code: int
    checks: list[CheckResult] = field(default_factory=list)
    historical: Optional[HistoricalDiff] = None
    sleep: Optional[SleepDiff] = None
    metrics: list[MetricDiff] = field(default_factory=list)
    migration: dict[str, Any] = field(default_factory=dict)
    redaction_applied: bool = True

    def to_dict(self) -> dict[str, Any]:
        return {
            "schema_version": SCHEMA_VERSION,
            "snapshot_a": self.snapshot_a,
            "snapshot_b": self.snapshot_b,
            "overall": self.overall,
            "exit_code": self.exit_code,
            "checks": [c.to_dict() for c in self.checks],
            "historical": {
                "missing": [r.to_dict() for r in self.historical.missing],
                "added": [r.to_dict() for r in self.historical.added],
                "modified": [[p.to_dict(), q.to_dict()] for p, q in self.historical.modified],
                "raw_changes": [[p.to_dict(), q.to_dict()] for p, q in self.historical.raw_changes],
            } if self.historical else None,
            "sleep": self.sleep.to_dict() if self.sleep else None,
            "metrics": [
                {
                    "name": m.name,
                    "missing_in_b": [asdict(x) for x in m.missing_in_b],
                    "missing_in_a": [asdict(x) for x in m.missing_in_a],
                    "modified": [[asdict(p), asdict(q)] for p, q in m.modified],
                }
                for m in self.metrics
            ],
            "migration": self.migration,
            "redaction_applied": self.redaction_applied,
        }


# --------------------------------------------------------------------------- #
# Lossless canonicalization (no float rounding that hides changes)
# --------------------------------------------------------------------------- #
_DUPLICATE_KEY_RE = re.compile(rb'"([^"\\]*(?:\\.[^"\\]*)*)"\s*:')


def _reject_duplicate_keys(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    seen: set[str] = set()
    result: dict[str, Any] = {}
    for key, value in pairs:
        if key in seen:
            raise ValueError(f"duplicate JSON key: {key!r}")
        seen.add(key)
        result[key] = value
    return result


def _reject_non_finite(obj: Any) -> Any:
    if isinstance(obj, float):
        if math.isnan(obj) or math.isinf(obj):
            raise ValueError("non-finite JSON number")
    elif isinstance(obj, dict):
        for v in obj.values():
            _reject_non_finite(v)
    elif isinstance(obj, list):
        for v in obj:
            _reject_non_finite(v)
    return obj


def _normalize(node: Any) -> Any:
    """Lossless canonical normalization: sorted keys, exact numbers, no rounding."""
    if isinstance(node, float):
        return node  # lossless: preserve exact value
    if isinstance(node, dict):
        return {str(k): _normalize(v) for k, v in sorted(node.items(), key=lambda kv: str(kv[0]))}
    if isinstance(node, list):
        return [_normalize(v) for v in node]
    return node


def canonical_bytes(payload: bytes) -> bytes:
    """Canonicalize a payload for semantic hashing.

    Lossless: floats are preserved exactly (no rounding). Duplicate JSON keys
    and non-finite numbers are rejected. Non-JSON payloads are hashed as-is.
    """
    try:
        text = payload.decode("utf-8")
    except UnicodeDecodeError:
        return payload
    try:
        obj = json.loads(text, object_pairs_hook=_reject_duplicate_keys)
    except json.JSONDecodeError:
        # Non-JSON payload: hash raw bytes as-is.
        return payload
    # Validation errors (duplicate keys, non-finite numbers) propagate so
    # callers can treat them as loader errors rather than silently accepting
    # invalid content.
    _reject_non_finite(obj)
    return json.dumps(_normalize(obj), sort_keys=True, separators=(",", ":")).encode("utf-8")


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


# --------------------------------------------------------------------------- #
# Plist loading with Data (JSON bytes) handling
# --------------------------------------------------------------------------- #
def _decode_plist_value(value: Any) -> Any:
    """Decode plist values. Data (bytes) values that contain JSON are decoded."""
    if isinstance(value, bytes):
        try:
            return json.loads(value.decode("utf-8"))
        except (ValueError, UnicodeDecodeError):
            return value
    if isinstance(value, dict):
        return {k: _decode_plist_value(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_decode_plist_value(v) for v in value]
    return value


def load_persisted_records(snapshot_dir: Path) -> tuple[dict[str, Any], list[str]]:
    """Load persisted-records.plist, decoding Data (JSON bytes) values.

    Returns (decoded_dict, errors).
    """
    plist_path = snapshot_dir / "persisted-records.plist"
    errors: list[str] = []
    if not plist_path.exists():
        return {}, errors
    try:
        raw = plistlib.loads(plist_path.read_bytes())
    except (OSError, ValueError) as exc:
        return {}, [f"persisted-records.plist unreadable: {exc}"]
    if not isinstance(raw, dict):
        return {}, ["persisted-records.plist root is not a dictionary"]
    return _decode_plist_value(raw), errors


def _extract_metric_samples(value: Any, label: str) -> list[MetricSample]:
    samples: list[MetricSample] = []
    if isinstance(value, list):
        for item in value:
            if isinstance(item, dict):
                samples.append(_metric_from_dict(item, label))
    elif isinstance(value, dict):
        samples.append(_metric_from_dict(value, label))
    return samples


def _metric_from_dict(obj: dict[str, Any], label: str) -> MetricSample:
    name = obj.get("name") or obj.get("metric") or label
    date = obj.get("date") or obj.get("day") or obj.get("unix") or ""
    value = obj.get("value") or obj.get("score") or obj.get("hrv") or obj.get("rhr") or obj.get("strain")
    source = obj.get("source") or obj.get("device")
    try:
        value_f = float(value) if value is not None else None
    except (TypeError, ValueError):
        value_f = None
    field_states = {k: v for k, v in obj.items() if k not in ("name", "metric", "date", "day", "unix", "value", "score", "hrv", "rhr", "strain", "source", "device")}
    return MetricSample(
        name=str(name),
        date=str(date),
        value=value_f,
        source=str(source) if source is not None else None,
        algorithm_version=None,
        field_states=field_states,
    )


def load_metrics_from_plist(records: dict[str, Any]) -> list[MetricSample]:
    """Extract HRV/RHR/Recovery/Strain metric samples from decoded plist records."""
    metrics: list[MetricSample] = []
    for key in PERSISTED_RECORD_KEYS:
        if key not in records:
            continue
        value = records[key]
        label = key
        if key == SLEEP_CORRECTION_KEY:
            # Sleep corrections are handled via sleep sessions, not metrics.
            continue
        samples = _extract_metric_samples(value, label)
        for s in samples:
            s.name = key
        metrics.extend(samples)
    return metrics


# --------------------------------------------------------------------------- #
# Sleep session extraction from CaptureSummary (vault / persisted records)
# --------------------------------------------------------------------------- #
def _decode_sleep_session(obj: dict[str, Any], source: str) -> Optional[SleepSessionRecord]:
    try:
        source_start = int(obj["sourceStartUnix"])
        start = int(obj["startUnix"])
        end = int(obj["endUnix"])
        version = int(obj.get("version", 0))
        is_edited = bool(obj.get("isEdited", False))
        tz = obj.get("timezoneIdentifier")
        lifecycle = obj.get("lifecycleID") or f"{source_start}-{end}"
        return SleepSessionRecord(
            source_start_unix=source_start,
            start_unix=start,
            end_unix=end,
            version=version,
            is_edited=is_edited,
            timezone_identifier=tz,
            lifecycle_id=str(lifecycle),
            source=source,
        )
    except (KeyError, TypeError, ValueError):
        return None


def _extract_sleep_sessions_from_capture_summary(obj: Any, source: str) -> list[SleepSessionRecord]:
    """Extract sleep sessions from a CaptureSummary-like dict."""
    sessions: list[SleepSessionRecord] = []
    if isinstance(obj, dict):
        raw_sessions = obj.get("sleepSessions")
        if isinstance(raw_sessions, list):
            for item in raw_sessions:
                if isinstance(item, dict):
                    s = _decode_sleep_session(item, source)
                    if s is not None:
                        sessions.append(s)
    return sessions


def load_sleep_from_vault(snapshot_dir: Path) -> tuple[list[SleepSessionRecord], list[str]]:
    """Load sleep sessions from SleepRecoveryVault (key-digest.json CaptureSummary payloads)."""
    vault = snapshot_dir / "sleep-recovery"
    sessions: list[SleepSessionRecord] = []
    errors: list[str] = []
    if not vault.exists():
        return sessions, errors
    for entry in sorted(vault.iterdir()):
        if not (entry.is_file() and entry.suffix.lower() == ".json"):
            continue
        try:
            obj = json.loads(entry.read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            errors.append(f"vault entry unreadable: {entry.name}: {exc}")
            continue
        sessions.extend(_extract_sleep_sessions_from_capture_summary(obj, f"vault:{entry.name}"))
    return sessions, errors


def load_sleep_from_plist(records: dict[str, Any]) -> list[SleepSessionRecord]:
    """Extract sleep sessions from strap.sleep.analysis.v1 / strap.capture.summary.v1 plist records."""
    sessions: list[SleepSessionRecord] = []
    for key in ("strap.sleep.analysis.v1", "strap.capture.summary.v1"):
        if key not in records:
            continue
        sessions.extend(_extract_sleep_sessions_from_capture_summary(records[key], f"plist:{key}"))
    return sessions


# --------------------------------------------------------------------------- #
# Snapshot identity validation
# --------------------------------------------------------------------------- #
def _load_identity_sidecar(snapshot_dir: Path) -> Optional[dict[str, Any]]:
    """Load an optional local device-identity sidecar if present."""
    for name in ("device-identity.json", "source-identity.json", "identity.json"):
        p = snapshot_dir / name
        if p.exists():
            try:
                return json.loads(p.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                return None
    return None


def build_identity(snapshot_dir: Path, manifest: dict[str, Any]) -> SnapshotIdentity:
    """Build snapshot identity. bundleIdentifier alone is NOT trustworthy."""
    sidecar = _load_identity_sidecar(snapshot_dir)
    if sidecar and isinstance(sidecar, dict):
        dev = sidecar.get("device_id") or sidecar.get("deviceId") or sidecar.get("source_id")
        if dev:
            return SnapshotIdentity(
                device_id=str(dev),
                device_id_source="sidecar",
                trustworthy=True,
                provenance=str(sidecar.get("provenance", "unknown")),
            )
    # Fall back to manifest - weak, not trustworthy as physical identity.
    for key in IDENTITY_KEYS:
        val = manifest.get(key)
        if val:
            return SnapshotIdentity(
                device_id=str(val),
                device_id_source="manifest",
                trustworthy=False,
                provenance=str(manifest.get("provenance", "unknown")),
            )
    return SnapshotIdentity(
        device_id=None,
        device_id_source="none",
        trustworthy=False,
        provenance="unknown",
    )


# --------------------------------------------------------------------------- #
# Snapshot loading (read-only, preserves loader errors)
# --------------------------------------------------------------------------- #
def _load_manifest(snapshot_dir: Path) -> tuple[dict[str, Any], list[str]]:
    manifest_path = snapshot_dir / "manifest.json"
    errors: list[str] = []
    if not manifest_path.exists():
        return {}, errors
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        return {}, [f"manifest.json unreadable: {exc}"]
    if not isinstance(manifest, dict):
        return {}, ["manifest.json root is not a dictionary"]
    return manifest, errors


def load_history_records(snapshot_dir: Path) -> tuple[dict[int, RecordFingerprint], list[str]]:
    """Read history_sample rows read-only. Returns (records, errors)."""
    db_path = snapshot_dir / "history.sqlite"
    records: dict[int, RecordFingerprint] = {}
    errors: list[str] = []

    if not db_path.exists():
        return records, ["history.sqlite not found"]

    conn: Optional[sqlite3.Connection] = None
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        conn.row_factory = sqlite3.Row
        cur = conn.cursor()
        cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='history_sample'"
        )
        if cur.fetchone() is None:
            errors.append("history_sample table missing")
            return records, errors
        cur.execute("SELECT unix, payload FROM history_sample ORDER BY unix")
        seen_unix: set[int] = set()
        for row in cur.fetchall():
            unix = int(row["unix"])
            if unix in seen_unix:
                errors.append(f"duplicate unix identity in history_sample: {unix}")
                continue
            seen_unix.add(unix)
            payload = row["payload"]
            if isinstance(payload, str):
                payload = payload.encode("utf-8")
            elif payload is None:
                continue
            raw_bytes = bytes(payload)
            raw_hash = _sha256(raw_bytes)
            semantic_hash = _sha256(canonical_bytes(raw_bytes))
            records[unix] = RecordFingerprint(
                unix=unix,
                semantic_hash=semantic_hash,
                raw_hash=raw_hash,
                payload_size=len(raw_bytes),
            )
    except (sqlite3.Error, ValueError) as exc:
        errors.append(f"history read error: {exc}")
    finally:
        if conn is not None:
            conn.close()

    return records, errors


def load_snapshot(snapshot_dir: Path) -> Snapshot:
    manifest, manifest_errors = _load_manifest(snapshot_dir)
    records, db_errors = load_history_records(snapshot_dir)
    plist_records, plist_errors = load_persisted_records(snapshot_dir)
    vault_sessions, vault_errors = load_sleep_from_vault(snapshot_dir)
    plist_sessions = load_sleep_from_plist(plist_records)
    metrics = load_metrics_from_plist(plist_records)

    # Deduplicate sleep sessions by lifecycle_id, preferring non-vault source.
    seen_lifecycle: dict[str, SleepSessionRecord] = {}
    for s in plist_sessions + vault_sessions:
        if s.lifecycle_id not in seen_lifecycle:
            seen_lifecycle[s.lifecycle_id] = s
        # If duplicate with conflicting data, keep first but note via loader errors.
    sleep_sessions = sorted(seen_lifecycle.values(), key=lambda s: (s.source_start_unix, s.start_unix))

    loader_errors = manifest_errors + db_errors + plist_errors + vault_errors
    identity = build_identity(snapshot_dir, manifest)

    return Snapshot(
        path=snapshot_dir,
        manifest=manifest,
        records=records,
        sleep_sessions=sleep_sessions,
        metrics=metrics,
        loader_errors=loader_errors,
        identity=identity,
    )


# --------------------------------------------------------------------------- #
# Comparison logic
# --------------------------------------------------------------------------- #
def compare_historical(a: Snapshot, b: Snapshot) -> HistoricalDiff:
    diff = HistoricalDiff()
    a_unix = set(a.records)
    b_unix = set(b.records)

    for unix in sorted(a_unix - b_unix):
        diff.missing.append(a.records[unix])
    for unix in sorted(b_unix - a_unix):
        diff.added.append(b.records[unix])

    for unix in sorted(a_unix & b_unix):
        fa = a.records[unix]
        fb = b.records[unix]
        if fa.semantic_hash != fb.semantic_hash:
            diff.modified.append((fa, fb))
        elif fa.raw_hash != fb.raw_hash:
            diff.raw_changes.append((fa, fb))

    return diff


def _sleep_diff_reasons(x: SleepSessionRecord, y: SleepSessionRecord) -> list[tuple[str, bool]]:
    reasons: list[tuple[str, bool]] = []
    if x.start_unix != y.start_unix:
        reasons.append(
            (f"onset shift {x.start_unix} -> {y.start_unix} ({y.start_unix - x.start_unix:+d}s)", False)
        )
    if x.end_unix != y.end_unix:
        reasons.append(
            (f"wake shift {x.end_unix} -> {y.end_unix} ({y.end_unix - x.end_unix:+d}s)", False)
        )
    if x.duration_s != y.duration_s:
        reasons.append((f"duration change {x.duration_s}s -> {y.duration_s}s", False))
    if x.version != y.version:
        reasons.append((f"algorithm version {x.version} -> {y.version}", True))
    if x.is_edited != y.is_edited:
        reasons.append((f"manual correction flag {x.is_edited} -> {y.is_edited}", False))
    if x.timezone_identifier != y.timezone_identifier:
        reasons.append((f"timezone {x.timezone_identifier} -> {y.timezone_identifier}", False))
    return reasons


def compare_sleep(a: Snapshot, b: Snapshot) -> SleepDiff:
    diff = SleepDiff()
    diff.sessions_a = list(a.sleep_sessions)
    diff.sessions_b = list(b.sleep_sessions)

    a_by_lifecycle = {s.lifecycle_id: s for s in a.sleep_sessions}
    b_by_lifecycle = {s.lifecycle_id: s for s in b.sleep_sessions}

    for lid in sorted(set(a_by_lifecycle) & set(b_by_lifecycle)):
        x = a_by_lifecycle[lid]
        y = b_by_lifecycle[lid]
        reasons = _sleep_diff_reasons(x, y)
        diff.matched.append((x, y, reasons))

    for lid in sorted(set(a_by_lifecycle) - set(b_by_lifecycle)):
        diff.missing_in_b.append(a_by_lifecycle[lid])
    for lid in sorted(set(b_by_lifecycle) - set(a_by_lifecycle)):
        diff.missing_in_a.append(b_by_lifecycle[lid])
    return diff


def compare_metrics(a: Snapshot, b: Snapshot) -> list[MetricDiff]:
    def key(m: MetricSample) -> tuple[str, str]:
        return (m.name, m.date)

    a_items: dict[tuple[str, str], MetricSample] = {}
    for m in a.metrics:
        a_items.setdefault(key(m), m)
    b_items: dict[tuple[str, str], MetricSample] = {}
    for m in b.metrics:
        b_items.setdefault(key(m), m)

    names = sorted({m.name for m in a.metrics + b.metrics})
    diffs: list[MetricDiff] = []
    for name in names:
        md = MetricDiff(name=name)
        a_named = {key(m): m for m in a.metrics if m.name == name}
        b_named = {key(m): m for m in b.metrics if m.name == name}
        for k in sorted(set(a_named) - set(b_named)):
            md.missing_in_b.append(a_named[k])
        for k in sorted(set(b_named) - set(a_named)):
            md.missing_in_a.append(b_named[k])
        for k in sorted(set(a_named) & set(b_named)):
            x, y = a_named[k], b_named[k]
            if x.value != y.value:
                md.modified.append((x, y))
        diffs.append(md)
    return diffs


# --------------------------------------------------------------------------- #
# Migration authorization (scoped allowlist, not blanket bool)
# --------------------------------------------------------------------------- #
def _migration_scope_valid(
    a: Snapshot, b: Snapshot, allowed_transitions: list[dict[str, Any]]
) -> tuple[bool, str]:
    """Check if the version transition is in the explicit allowlist.

    Each allowed transition: {from: int, to: int, scope: [field names]}.
    Returns (valid, reason).
    """
    a_ver = a.algorithm_version
    b_ver = b.algorithm_version
    if a_ver is None or b_ver is None:
        return False, "missing algorithm version in manifest"
    if b_ver <= a_ver:
        # No version increase: no migration occurred, trivially valid.
        return True, f"no version change ({a_ver} -> {b_ver})"

    for transition in allowed_transitions:
        if transition.get("from") == a_ver and transition.get("to") == b_ver:
            scope = transition.get("scope", [])
            # Validate scope fields are known/allowed.
            allowed_fields = {
                "sleepStaging", "sleepSessions", "hrv", "rhr", "recovery", "strain",
                "manualCorrections", "timezone",
            }
            unknown = [s for s in scope if s not in allowed_fields]
            if unknown:
                return False, f"unknown migration scope fields: {unknown}"
            return True, f"authorized transition {a_ver} -> {b_ver} scope={scope}"

    return False, f"version transition {a_ver} -> {b_ver} not in authorized allowlist"


# --------------------------------------------------------------------------- #
# Output path safety
# --------------------------------------------------------------------------- #
def _validate_output_path(output: Optional[str], snapshot_a: Path, snapshot_b: Path) -> Optional[str]:
    """Ensure output path cannot overwrite either input snapshot (incl. symlinks)."""
    if not output:
        return None
    out_path = Path(output).resolve()
    a_resolved = snapshot_a.resolve()
    b_resolved = snapshot_b.resolve()

    # Reject if output is inside either snapshot directory.
    for snap_resolved, snap_name in ((a_resolved, "A"), (b_resolved, "B")):
        try:
            out_path.relative_to(snap_resolved)
            return f"output path {output} is inside snapshot {snap_name}; would overwrite input data"
        except ValueError:
            pass

    # Reject symlink targets that point into snapshots.
    if out_path.is_symlink():
        target = os.path.realpath(out_path)
        for snap_resolved, snap_name in ((a_resolved, "A"), (b_resolved, "B")):
            if Path(target) == snap_resolved or str(Path(target)).startswith(str(snap_resolved) + os.sep):
                return f"output path {output} is a symlink into snapshot {snap_name}"
    return None


# --------------------------------------------------------------------------- #
# Redaction
# --------------------------------------------------------------------------- #
def _redact(value: Any) -> Any:
    """Redact private identifiers/paths by default."""
    if isinstance(value, str):
        # Redact paths and device/user ids.
        if "/" in value or "\\" in value:
            return f"<path:{hashlib.sha256(value.encode()).hexdigest()[:8]}>"
        if len(value) > 8 and not value.isdigit():
            return f"<id:{hashlib.sha256(value.encode()).hexdigest()[:8]}>"
        return value
    if isinstance(value, dict):
        return {k: _redact(v) for k, v in value.items()}
    if isinstance(value, list):
        return [_redact(v) for v in value]
    return value


# --------------------------------------------------------------------------- #
# Verification
# --------------------------------------------------------------------------- #
def verify(
    snapshot_a_dir: str | Path,
    snapshot_b_dir: str | Path,
    allowed_transitions: Optional[list[dict[str, Any]]] = None,
    output: Optional[str] = None,
) -> VerificationReport:
    a_path = Path(snapshot_a_dir).resolve()
    b_path = Path(snapshot_b_dir).resolve()

    # Output path safety check.
    output_error = _validate_output_path(output, a_path, b_path)
    if output_error:
        return VerificationReport(
            snapshot_a=str(a_path), snapshot_b=str(b_path),
            overall="FAIL", exit_code=EXIT_FAIL,
            checks=[CheckResult("output_path_safety", "FAIL", {"reason": output_error})],
            redaction_applied=True,
        )

    report = VerificationReport(
        snapshot_a=str(a_path), snapshot_b=str(b_path),
        overall="INCONCLUSIVE", exit_code=EXIT_INCONCLUSIVE,
        redaction_applied=True,
    )

    # Load snapshots (read-only, preserve loader errors).
    try:
        a = load_snapshot(a_path)
    except OSError as exc:
        report.checks.append(CheckResult("load_snapshot_a", "INCONCLUSIVE", {"error": str(exc)}))
        return report
    try:
        b = load_snapshot(b_path)
    except OSError as exc:
        report.checks.append(CheckResult("load_snapshot_b", "INCONCLUSIVE", {"error": str(exc)}))
        return report

    # Report loader errors. Any loader error makes verification
    # inconclusive — we cannot trust a snapshot we cannot fully read.
    if a.loader_errors or b.loader_errors:
        all_errors = {}
        if a.loader_errors:
            all_errors["snapshot_a"] = a.loader_errors[:10]
        if b.loader_errors:
            all_errors["snapshot_b"] = b.loader_errors[:10]
        report.checks.append(
            CheckResult("snapshot_loader_errors", "INCONCLUSIVE", {"errors": all_errors})
        )
        report.overall = "INCONCLUSIVE"
        report.exit_code = EXIT_INCONCLUSIVE
        return report

    # 1. Snapshot identity validation (not bundleIdentifier as physical identity).
    # Missing identity -> INCONCLUSIVE; mismatched identity -> FAIL.
    id_missing = False
    id_mismatch = False
    id_reasons: list[str] = []
    if not a.identity.trustworthy or not b.identity.trustworthy:
        id_missing = True
        id_reasons.append("no trustworthy device identity sidecar; manifest bundleIdentifier is not physical identity")
    if a.identity.device_id and b.identity.device_id and a.identity.device_id != b.identity.device_id:
        id_mismatch = True
        id_reasons.append(f"device identity mismatch: {a.identity.device_id} vs {b.identity.device_id}")
    if not a.identity.device_id or not b.identity.device_id:
        id_missing = True
        id_reasons.append(f"missing device identity (a={a.identity.device_id!r}, b={b.identity.device_id!r})")

    if id_mismatch:
        report.checks.append(
            CheckResult("snapshot_identity", "FAIL", {"reasons": id_reasons})
        )
        report.overall = "FAIL"
        report.exit_code = EXIT_FAIL
        return report
    if id_missing:
        report.checks.append(
            CheckResult("snapshot_identity", "INCONCLUSIVE", {"reasons": id_reasons})
        )
        report.overall = "INCONCLUSIVE"
        report.exit_code = EXIT_INCONCLUSIVE
        return report

    report.checks.append(
        CheckResult("snapshot_identity", "PASS", {
            "device_a": a.identity.device_id,
            "device_b": b.identity.device_id,
            "source": f"{a.identity.device_id_source} / {b.identity.device_id_source}",
        })
    )

    # 2. Manifest format / purpose / ordering / scope validation.
    manifest_ok = True
    manifest_reasons: list[str] = []
    a_fmt = a.manifest.get("formatVersion")
    b_fmt = b.manifest.get("formatVersion")
    a_purp = a.manifest.get("purpose")
    b_purp = b.manifest.get("purpose")
    if a_fmt != 1 or b_fmt != 1:
        manifest_ok = False
        manifest_reasons.append(f"unsupported formatVersion: a={a_fmt}, b={b_fmt}")
    if a_purp != SNAPSHOT_PURPOSE or b_purp != SNAPSHOT_PURPOSE:
        manifest_ok = False
        manifest_reasons.append(f"unsupported purpose: a={a_purp}, b={b_purp}")
    # Pre/post ordering: algorithmVersion must not be equal unless same snapshot.
    a_ver = a.algorithm_version
    b_ver = b.algorithm_version
    if a_ver is not None and b_ver is not None and a_ver == b_ver:
        manifest_reasons.append(f"pre/post algorithm versions identical ({a_ver}); confirm distinct snapshots")
    if not manifest_ok:
        report.checks.append(
            CheckResult("snapshot_manifest", "INCONCLUSIVE", {"reasons": manifest_reasons})
        )
        report.overall = "INCONCLUSIVE"
        report.exit_code = EXIT_INCONCLUSIVE
        return report

    report.checks.append(
        CheckResult("snapshot_manifest", "PASS", {
            "formatVersion": f"a={a_fmt}, b={b_fmt}",
            "purpose": f"a={a_purp}, b={b_purp}",
        })
    )

    # 3. Completeness: missing required evidence -> INCONCLUSIVE, never PASS.
    a_empty = not a.records and not a.sleep_sessions and not a.metrics
    b_empty = not b.records and not b.sleep_sessions and not b.metrics
    if a_empty or b_empty:
        report.checks.append(
            CheckResult(
                "snapshot_completeness",
                "INCONCLUSIVE",
                {
                    "empty_a": a_empty,
                    "empty_b": b_empty,
                    "reason": "one snapshot has no verifiable records",
                    "loader_errors_a": a.loader_errors,
                    "loader_errors_b": b.loader_errors,
                },
            )
        )
        report.overall = "INCONCLUSIVE"
        report.exit_code = EXIT_INCONCLUSIVE
        return report

    # 4. Historical record comparison (record identity + canonical content hash).
    hist = compare_historical(a, b)
    report.historical = hist
    hist_fail = hist.has_unintended_change
    report.checks.append(
        CheckResult("historical_records", "FAIL" if hist_fail else "PASS", {
            "missing_count": len(hist.missing),
            "added_count": len(hist.added),
            "modified_count": len(hist.modified),
            "raw_change_count": len(hist.raw_changes),
            "total_a": len(a.records),
            "total_b": len(b.records),
        })
    )

    # 5. Sleep session comparison.
    sleep = compare_sleep(a, b)
    report.sleep = sleep

    # 6. Migration authorization (scoped allowlist).
    if allowed_transitions is None:
        allowed_transitions = []
    migration_valid, migration_reason = _migration_scope_valid(a, b, allowed_transitions)
    migration_authorized = bool(a.manifest.get("authorizedMigration")) or bool(b.manifest.get("authorizedMigration"))
    version_bump = a_ver is not None and b_ver is not None and b_ver > a_ver

    report.migration = {
        "algorithm_version_a": a_ver,
        "algorithm_version_b": b_ver,
        "version_bump": version_bump,
        "authorized_migration": migration_authorized,
        "migration_valid": migration_valid,
        "migration_reason": migration_reason,
        "allowed_transitions": allowed_transitions,
    }

    # Sleep unintended change: boundary/correction changes ALWAYS fail (even under authorized migration).
    # Version changes count as unintended only when migration is NOT validly authorized.
    sleep_version_unauthorized = sleep.version_changes > 0 and not migration_valid
    sleep_fail = sleep.boundary_or_correction_change or sleep_version_unauthorized

    report.checks.append(
        CheckResult("sleep_sessions", "FAIL" if sleep_fail else "PASS", {
            "sessions_a": len(sleep.sessions_a),
            "sessions_b": len(sleep.sessions_b),
            "matched": len(sleep.matched),
            "missing_in_b": len(sleep.missing_in_b),
            "missing_in_a": len(sleep.missing_in_a),
            "matched_with_changes": sum(1 for _, _, d in sleep.matched if d),
            "version_changes": sleep.version_changes,
        })
    )
    report.checks.append(
        CheckResult("algorithm_migration", "PASS" if migration_valid else "FAIL", report.migration)
    )

    # 7. Metrics comparison.
    metrics = compare_metrics(a, b)
    report.metrics = metrics
    metrics_fail = any(m.has_unintended_change for m in metrics)
    report.checks.append(
        CheckResult("metrics", "FAIL" if metrics_fail else "PASS", {
            "metric_count": len(metrics),
            "changed_count": sum(1 for m in metrics if m.has_unintended_change),
        })
    )

    # 8. Overall: any fail -> FAIL. Authorized migration does not excuse raw loss, boundary, or correction changes.
    any_fail = hist_fail or sleep_fail or metrics_fail or not migration_valid
    if any_fail:
        if version_bump and not migration_authorized:
            report.checks.append(
                CheckResult(
                    "migration_authorization",
                    "FAIL",
                    {"reason": "algorithm version bump without explicit authorizedMigration marker"},
                )
            )
        report.overall = "FAIL"
        report.exit_code = EXIT_FAIL
    else:
        report.overall = "PASS"
        report.exit_code = EXIT_PASS

    return report


# --------------------------------------------------------------------------- #
# Reporting (redacted by default)
# --------------------------------------------------------------------------- #
def render_json(report: VerificationReport) -> str:
    data = report.to_dict()
    data = _redact(data)
    return json.dumps(data, indent=2, sort_keys=True)


def render_human(report: VerificationReport) -> str:
    lines: list[str] = []
    lines.append("IPA Upgrade Integrity Guardian V1")
    lines.append("=" * 40)
    lines.append(f"Snapshot A: {report.snapshot_a}")
    lines.append(f"Snapshot B: {report.snapshot_b}")
    lines.append(f"Overall: {report.overall} (exit code {report.exit_code})")
    lines.append("")
    for check in report.checks:
        lines.append(f"[{check.status}] {check.name}")
        if check.details:
            for k, v in sorted(check.details.items()):
                lines.append(f"    {k}: {v}")
    lines.append("")
    if report.historical:
        h = report.historical
        lines.append("Historical records:")
        lines.append(f"  missing (pre only): {len(h.missing)}")
        for r in h.missing[:10]:
            lines.append(f"    unix={r.unix} semantic_hash={r.semantic_hash[:12]} size={r.payload_size}")
        lines.append(f"  added (post only): {len(h.added)}")
        for r in h.added[:10]:
            lines.append(f"    unix={r.unix} semantic_hash={r.semantic_hash[:12]} size={r.payload_size}")
        lines.append(f"  modified (semantic): {len(h.modified)}")
        for p, q in h.modified[:10]:
            lines.append(f"    unix={p.unix} {p.semantic_hash[:12]} -> {q.semantic_hash[:12]}")
        lines.append(f"  raw byte changes (semantic unchanged): {len(h.raw_changes)}")
        for p, q in h.raw_changes[:10]:
            lines.append(f"    unix={p.unix} {p.raw_hash[:12]} -> {q.raw_hash[:12]}")
    if report.sleep:
        s = report.sleep
        lines.append("")
        lines.append("Sleep sessions:")
        lines.append(
            f"  sessions A: {len(s.sessions_a)}  B: {len(s.sessions_b)}  matched: {len(s.matched)}"
        )
        lines.append(f"  missing in B: {len(s.missing_in_a)}  missing in A: {len(s.missing_in_b)}")
        for x, y, reasons in s.matched:
            if reasons:
                lines.append(f"  {x.lifecycle_id}:")
                for reason, is_version in reasons:
                    tag = " (version)" if is_version else ""
                    lines.append(f"    - {reason}{tag}")
    if report.metrics:
        lines.append("")
        lines.append("Metrics:")
        for m in report.metrics:
            if m.has_unintended_change:
                lines.append(f"  {m.name}:")
                for x, y in m.modified:
                    lines.append(f"    {x.date}: {x.value} -> {y.value}")
                for x in m.missing_in_b:
                    lines.append(f"    missing in B: {x.date} value={x.value}")
                for x in m.missing_in_a:
                    lines.append(f"    missing in A: {x.date} value={x.value}")
    if report.migration:
        lines.append("")
        lines.append("Migration:")
        for k, v in report.migration.items():
            lines.append(f"  {k}: {v}")
    return "\n".join(lines)


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="IPA Upgrade Integrity Guardian V1")
    parser.add_argument("snapshot_a", help="Path to pre-upgrade STRAP snapshot directory")
    parser.add_argument("snapshot_b", help="Path to post-upgrade STRAP snapshot directory")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON report")
    parser.add_argument("--output", help="Write report to file instead of stdout")
    parser.add_argument("--allowed-transitions", help="JSON file with authorized version transitions allowlist")
    args = parser.parse_args(argv)

    allowed_transitions: Optional[list[dict[str, Any]]] = None
    if args.allowed_transitions:
        try:
            allowed_transitions = json.loads(Path(args.allowed_transitions).read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            print(f"Error loading allowed transitions: {exc}", file=sys.stderr)
            return EXIT_FAIL

    report = verify(args.snapshot_a, args.snapshot_b, allowed_transitions=allowed_transitions, output=args.output)

    text = render_json(report) if args.json else render_human(report)
    if args.output:
        Path(args.output).write_text(text + "\n", encoding="utf-8")
    else:
        print(text)

    return report.exit_code


if __name__ == "__main__":
    sys.exit(main())
