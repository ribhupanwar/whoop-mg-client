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
import plistlib
import sqlite3
import sys
from dataclasses import dataclass, field, asdict
from pathlib import Path
from typing import Any, Optional

EXIT_PASS = 0
EXIT_FAIL = 1
EXIT_INCONCLUSIVE = 2

SCHEMA_VERSION = 1
SNAPSHOT_PURPOSE = "strap-upgrade-integrity"

# Manifest keys used to establish device identity across snapshots.
DEVICE_ID_KEYS = ("device_id", "deviceId", "bundleIdentifier", "device_id_v1")


# --------------------------------------------------------------------------- #
# Data models
# --------------------------------------------------------------------------- #
@dataclass
class RecordFingerprint:
    """Identity + content hashes for one historical raw sample.

    `semantic_hash` is computed over a canonicalized form of the payload so
    that identical physiological content at different timestamps is not
    mistaken for a duplicate. `raw_hash` covers the exact on-disk bytes so
    byte-level changes (re-serialization, float rounding) are reported
    separately from semantic changes.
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
    missing: list[RecordFingerprint] = field(default_factory=list)  # pre only
    added: list[RecordFingerprint] = field(default_factory=list)    # post only
    modified: list[tuple[RecordFingerprint, RecordFingerprint]] = field(
        default_factory=list
    )  # same unix, semantic content changed
    raw_changes: list[tuple[RecordFingerprint, RecordFingerprint]] = field(
        default_factory=list
    )  # same unix, semantic same but raw bytes changed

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
class Snapshot:
    path: Path
    manifest: dict[str, Any]
    records: dict[int, RecordFingerprint]  # unix -> fingerprint
    sleep_sessions: list[SleepSessionRecord]
    metrics: list[MetricSample]

    @property
    def device_id(self) -> Optional[str]:
        for key in DEVICE_ID_KEYS:
            value = self.manifest.get(key)
            if value:
                return str(value)
        return None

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
            }
            if self.historical
            else None,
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
        }


# --------------------------------------------------------------------------- #
# Canonicalization
# --------------------------------------------------------------------------- #
def _canonical_bytes(payload: bytes) -> bytes:
    """Canonicalize a payload for semantic hashing.

    JSON payloads are re-serialized with sorted keys and normalized floats so
    that identical physiological content yields an identical hash regardless of
    key ordering or float formatting. Non-JSON payloads are hashed as-is.
    """
    try:
        obj = json.loads(payload.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return payload

    def normalize(node: Any) -> Any:
        if isinstance(node, float):
            return round(node, 6)
        if isinstance(node, dict):
            return {str(k): normalize(v) for k, v in sorted(node.items(), key=lambda kv: str(kv[0]))}
        if isinstance(node, list):
            return [normalize(v) for v in node]
        return node

    return json.dumps(normalize(obj), sort_keys=True, separators=(",", ":")).encode("utf-8")


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


# --------------------------------------------------------------------------- #
# Snapshot loading (read-only)
# --------------------------------------------------------------------------- #
def _load_manifest(snapshot_dir: Path) -> dict[str, Any]:
    manifest_path = snapshot_dir / "manifest.json"
    if manifest_path.exists():
        try:
            return json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return {}
    return {}


def load_history_records(snapshot_dir: Path) -> tuple[dict[int, RecordFingerprint], Optional[str]]:
    """Read history_sample rows read-only. Returns (records, error)."""
    db_path = snapshot_dir / "history.sqlite"
    records: dict[int, RecordFingerprint] = {}

    if not db_path.exists():
        return records, "history.sqlite not found"

    conn: Optional[sqlite3.Connection] = None
    try:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
        conn.row_factory = sqlite3.Row
        cur = conn.cursor()
        cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='history_sample'"
        )
        if cur.fetchone() is None:
            return records, "history_sample table missing"
        cur.execute("SELECT unix, payload FROM history_sample ORDER BY unix")
        for row in cur.fetchall():
            unix = int(row["unix"])
            payload = row["payload"]
            if isinstance(payload, str):
                payload = payload.encode("utf-8")
            elif payload is None:
                continue
            raw_bytes = bytes(payload)
            raw_hash = _sha256(raw_bytes)
            semantic_hash = _sha256(_canonical_bytes(raw_bytes))
            records[unix] = RecordFingerprint(
                unix=unix,
                semantic_hash=semantic_hash,
                raw_hash=raw_hash,
                payload_size=len(raw_bytes),
            )
    except sqlite3.Error as exc:
        return records, f"sqlite error: {exc}"
    finally:
        if conn is not None:
            conn.close()

    return records, None


def _decode_sleep_session(obj: dict[str, Any]) -> Optional[SleepSessionRecord]:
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
        )
    except (KeyError, TypeError, ValueError):
        return None


def load_sleep_sessions(snapshot_dir: Path) -> list[SleepSessionRecord]:
    vault = snapshot_dir / "sleep-recovery"
    sessions: list[SleepSessionRecord] = []
    if not vault.exists():
        return sessions
    for entry in sorted(vault.iterdir()):
        if entry.is_file() and entry.suffix.lower() == ".json":
            try:
                obj = json.loads(entry.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                continue
            session = _decode_sleep_session(obj)
            if session is not None:
                sessions.append(session)
    sessions.sort(key=lambda s: (s.source_start_unix, s.start_unix))
    return sessions


def load_persisted_metrics(snapshot_dir: Path) -> list[MetricSample]:
    """Read persisted HRV/RHR/Recovery/Strain from persisted-records.plist if present."""
    plist_path = snapshot_dir / "persisted-records.plist"
    metrics: list[MetricSample] = []
    if not plist_path.exists():
        return metrics
    try:
        data = plistlib.loads(plist_path.read_bytes())
    except (OSError, ValueError) as exc:
        # Unreadable persisted-record evidence is an incomplete input.
        metrics.append(
            MetricSample(name="_persisted_records", date="", value=None, source="persisted-records.plist")
        )
        return metrics
    if not isinstance(data, dict):
        return metrics

    metric_keys = {
        "strap.days.v1": "days",
        "strap.sleep.analysis.v1": "sleep_analysis",
        "strap.capture.summary.v1": "capture_summary",
        "strap.hrv.v1": "hrv",
        "strap.rhr.v1": "rhr",
        "strap.recovery.v1": "recovery",
        "strap.strain.v1": "strain",
    }
    for key, label in metric_keys.items():
        if key not in data:
            continue
        value = data[key]
        samples = _extract_metric_samples(value, label)
        metrics.extend(samples)
    return metrics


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
    date = obj.get("date") or obj.get("day") or obj.get("unix")
    value = obj.get("value") or obj.get("score") or obj.get("hrv") or obj.get("rhr") or obj.get("strain")
    source = obj.get("source") or obj.get("device")
    try:
        value_f = float(value) if value is not None else None
    except (TypeError, ValueError):
        value_f = None
    return MetricSample(
        name=str(name),
        date=str(date) if date is not None else "",
        value=value_f,
        source=str(source) if source is not None else None,
        algorithm_version=None,
    )


def load_snapshot(snapshot_dir: Path) -> Snapshot:
    manifest = _load_manifest(snapshot_dir)
    records, _err = load_history_records(snapshot_dir)
    sleep_sessions = load_sleep_sessions(snapshot_dir)
    metrics = load_persisted_metrics(snapshot_dir)
    return Snapshot(
        path=snapshot_dir,
        manifest=manifest,
        records=records,
        sleep_sessions=sleep_sessions,
        metrics=metrics,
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
# Verification
# --------------------------------------------------------------------------- #
def _device_identity(a: Snapshot, b: Snapshot) -> Optional[tuple[str, str]]:
    """Return (status, reason) if device identity is missing or mismatched.

    Missing identity -> INCONCLUSIVE (cannot confirm same source).
    Mismatched identity -> FAIL (unrelated snapshots).
    Returns None when identity is present and consistent.
    """
    a_dev = a.device_id
    b_dev = b.device_id
    if not a_dev or not b_dev:
        return ("INCONCLUSIVE", f"missing device identity (a={a_dev!r}, b={b_dev!r})")
    if a_dev != b_dev:
        return ("FAIL", f"device mismatch: {a_dev} vs {b_dev}")
    return None


def verify(snapshot_a_dir: str | Path, snapshot_b_dir: str | Path) -> VerificationReport:
    a_path = Path(snapshot_a_dir).resolve()
    b_path = Path(snapshot_b_dir).resolve()

    report = VerificationReport(
        snapshot_a=str(a_path), snapshot_b=str(b_path), overall="INCONCLUSIVE", exit_code=EXIT_INCONCLUSIVE
    )

    # Load snapshots (read-only).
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

    # 1. Reject unrelated / incomplete inputs.
    device_issue = _device_identity(a, b)
    if device_issue is not None:
        status, reason = device_issue
        report.checks.append(
            CheckResult("snapshot_compatibility", status, {"reason": reason})
        )
        report.overall = status
        report.exit_code = EXIT_INCONCLUSIVE if status == "INCONCLUSIVE" else EXIT_FAIL
        return report

    a_build = a.manifest.get("build")
    b_build = b.manifest.get("build")
    if a_build and b_build and a_build != b_build:
        # Different builds are expected across an upgrade; allowed.
        pass

    a_empty = not a.records and not a.sleep_sessions
    b_empty = not b.records and not b.sleep_sessions
    if a_empty or b_empty:
        report.checks.append(
            CheckResult(
                "snapshot_completeness",
                "INCONCLUSIVE",
                {
                    "empty_a": a_empty,
                    "empty_b": b_empty,
                    "reason": "one snapshot has no verifiable records",
                },
            )
        )
        report.overall = "INCONCLUSIVE"
        report.exit_code = EXIT_INCONCLUSIVE
        return report

    report.checks.append(
        CheckResult("snapshot_compatibility", "PASS", {"device_a": a.device_id, "device_b": b.device_id})
    )

    # 2. Historical record comparison (record identity + canonical content hash).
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

    # 3. Sleep session comparison.
    sleep = compare_sleep(a, b)
    report.sleep = sleep

    # 4. Migration context.
    a_ver = a.algorithm_version
    b_ver = b.algorithm_version
    migration_authorized = bool(a.manifest.get("authorizedMigration")) or bool(
        b.manifest.get("authorizedMigration")
    )
    version_bump = a_ver is not None and b_ver is not None and b_ver > a_ver
    report.migration = {
        "algorithm_version_a": a_ver,
        "algorithm_version_b": b_ver,
        "version_bump": version_bump,
        "authorized_migration": migration_authorized,
    }

    # Sleep unintended change: boundary/correction changes always fail.
    # Version changes count as unintended only when migration is NOT authorized.
    sleep_version_unauthorized = sleep.version_changes > 0 and not migration_authorized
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
    report.checks.append(CheckResult("algorithm_migration", "PASS", report.migration))

    # 5. Metrics comparison.
    metrics = compare_metrics(a, b)
    report.metrics = metrics
    metrics_fail = any(m.has_unintended_change for m in metrics)
    report.checks.append(
        CheckResult("metrics", "FAIL" if metrics_fail else "PASS", {
            "metric_count": len(metrics),
            "changed_count": sum(1 for m in metrics if m.has_unintended_change),
        })
    )

    # 6. Overall.
    any_fail = hist_fail or sleep_fail or metrics_fail
    if any_fail:
        if version_bump and not migration_authorized:
            report.checks.append(
                CheckResult(
                    "migration_authorization",
                    "FAIL",
                    {
                        "reason": "algorithm version bump without explicit authorizedMigration marker"
                    },
                )
            )
        report.overall = "FAIL"
        report.exit_code = EXIT_FAIL
    else:
        report.overall = "PASS"
        report.exit_code = EXIT_PASS

    return report


# --------------------------------------------------------------------------- #
# Reporting
# --------------------------------------------------------------------------- #
def render_json(report: VerificationReport) -> str:
    return json.dumps(report.to_dict(), indent=2, sort_keys=True)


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
    args = parser.parse_args(argv)

    report = verify(args.snapshot_a, args.snapshot_b)

    text = render_json(report) if args.json else render_human(report)
    if args.output:
        Path(args.output).write_text(text + "\n", encoding="utf-8")
    else:
        print(text)

    return report.exit_code


if __name__ == "__main__":
    sys.exit(main())
