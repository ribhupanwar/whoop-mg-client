"""IPA Upgrade Integrity Guardian V1.1.

Standalone, read-only Python verification tool that compares pre-upgrade and
post-upgrade STRAP data snapshots to detect unintended changes introduced by
IPA updates, migrations, relaunches and historical recalculation.

Uses only the Python standard library. Never modifies the compared databases.
Keeps all biometric data local.
"""

from __future__ import annotations

import argparse
import hashlib
import math
from decimal import Decimal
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

SCHEMA_VERSION = 2
SNAPSHOT_PURPOSE = "strap-upgrade-integrity"

# Manifest keys used to establish device identity across snapshots.
DEVICE_ID_KEYS = ("device_id", "deviceId", "device_id_v1")
# Optional exports written by the app (ios/Strap/Analysis/DeviceIdentityEvidence.swift).
# The block carries only a salted SHA-256 of the paired-band identifier.
EXPORTED_IDENTITY_KEY = "deviceIdentity"
EXPORTED_IDENTITY_VERSION = 1
EXPORTED_IDENTITY_ALGORITHM = "sha256"
# Stable, public domain separator used by the app. Hashes are compared across
# app versions, so this constant must not change.
BAND_IDENTITY_HASH_PREFIX = "strap.band.identity.v1:"
DAYS_KEY = "strap.days.v1"
SUMMARY_KEY = "strap.capture.summary.v1"
ANALYSIS_KEY = "strap.sleep.analysis.v1"
CORRECTIONS_KEY = "strap.sleep.time.corrections.v1"


class InvalidEvidence(ValueError):
    """Detected contradictory or invalid persisted evidence."""


class MissingEvidence(ValueError):
    """Required evidence unavailable; cannot certify the upgrade."""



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
    content_hash: Optional[str] = None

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
    content_hash: Optional[str] = None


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
class ExportedDeviceIdentity:
    """Optional native export block: hashed band identity plus its provenance.

    Never contains the raw paired-band identifier. All fields are optional so
    archives written before the block existed keep verifying unchanged.
    """

    band_id_hash: Optional[str] = None
    hash_prefix: str = BAND_IDENTITY_HASH_PREFIX
    source: Optional[str] = None
    app_version: Optional[str] = None
    app_build: Optional[str] = None
    checkpoint_device_hash: Optional[str] = None
    checkpoint_firmware_revision: Optional[str] = None
    # Internal only: set when an exported hash value is malformed. Never part
    # of the output schema.
    identity_error: Optional[str] = None

    def to_dict(self) -> dict[str, Any]:
        return {
            "band_id_hash": self.band_id_hash,
            "hash_prefix": self.hash_prefix,
            "source": self.source,
            "app_version": self.app_version,
            "app_build": self.app_build,
            "checkpoint_device_identifier_hash": self.checkpoint_device_hash,
            "checkpoint_firmware_revision": self.checkpoint_firmware_revision,
        }


@dataclass
class Snapshot:
    path: Path
    manifest: dict[str, Any]
    records: dict[int, RecordFingerprint]  # unix -> fingerprint
    sleep_sessions: list[SleepSessionRecord]
    metrics: list[MetricSample]
    corrections: dict[str, Any] = field(default_factory=dict)
    auxiliary: dict[str, dict[str, str]] = field(default_factory=dict)
    issues: list[str] = field(default_factory=list)
    checkpoint_device_id: Optional[str] = None
    exported_identity: Optional[ExportedDeviceIdentity] = None

    @property
    def device_id(self) -> Optional[str]:
        return self.checkpoint_device_id or next(
            (self.manifest[k] for k in DEVICE_ID_KEYS
             if isinstance(self.manifest.get(k), str) and self.manifest[k].strip()), None
        )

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
            "scope": "Persisted evidence only; runtime Recovery, UI scores and physical BLE completeness are not verified.",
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
def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise InvalidEvidence("duplicate JSON key")
        result[key] = value
    return result


def _reject_constant(_):
    raise InvalidEvidence("non-finite JSON number")


def _decode_json(payload):
    return json.loads(payload, object_pairs_hook=_unique_object,
                      parse_float=Decimal, parse_constant=_reject_constant)


def _fingerprint(value):
    def normalize(node):
        if node is None or isinstance(node, (str, bool)):
            return [type(node).__name__, node]
        if isinstance(node, (int, Decimal, float)):
            n = Decimal(str(node)) if isinstance(node, float) else Decimal(node)
            if not n.is_finite():
                raise InvalidEvidence("non-finite number")
            sign, digits, exponent = n.as_tuple()
            digits = "".join(map(str, digits))
            if not any(c != "0" for c in digits):
                return ["number", 0, "0", 0]
            while digits.endswith("0"):
                digits = digits[:-1]
                exponent += 1
            return ["number", sign, digits, exponent]
        if isinstance(node, dict):
            return ["object", [[k, normalize(v)] for k, v in sorted(node.items())]]
        if isinstance(node, list):
            return ["array", [normalize(v) for v in node]]
        raise InvalidEvidence("unsupported value type")
    return _sha256(json.dumps(normalize(value), ensure_ascii=True,
                              separators=(",", ":")).encode("ascii"))


def _valid_unix(value):
    return type(value) is int and 0 < value <= 0xffffffff


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _band_identity_hash(identifier: str, prefix: str) -> str:
    """Hash a raw band identifier exactly as the native exporter does.

    The app normalizes the value (trim + lowercase) and prepends a stable,
    public domain separator before SHA-256. The raw identifier never enters the
    manifest, so this function is the only way to bridge raw and hashed forms.
    """
    return _sha256((prefix + identifier.strip().lower()).encode("utf-8"))


def _strict_band_hash(value: Any) -> bool:
    """True for exactly a lowercase 64-character hex SHA-256 digest.

    No other prefix, case, length, whitespace or trailing character is
    accepted: the digest must stand alone, with the domain separator carried by
    `hashPrefix`.
    """
    return (isinstance(value, str) and len(value) == 64
            and value == value.lower()
            and all(c in "0123456789abcdef" for c in value))


def _hex64(value: Any, field_name: str) -> str:
    if not _strict_band_hash(value):
        raise InvalidEvidence(f"invalid {field_name} in exported device identity")
    return value


def _optional_str(value: Any, field_name: str) -> Optional[str]:
    if value is None:
        return None
    if not isinstance(value, str):
        raise InvalidEvidence(f"invalid {field_name} in exported device identity")
    return value


def parse_exported_identity(manifest: dict[str, Any]) -> Optional[ExportedDeviceIdentity]:
    """Parse the optional native identity block.

    Absent block -> None (legacy archive, unchanged behaviour).
    Present but structurally malformed -> InvalidEvidence (FAIL); an unreadable
    identity must never be treated as missing evidence that could drift into
    PASS. A malformed *hash value* is recorded in `identity_error` instead: it
    FAILs when a valid checkpoint identity contradicts it and stays
    INCONCLUSIVE when it is the only identity evidence (see `load_snapshot`).
    """
    raw = manifest.get(EXPORTED_IDENTITY_KEY)
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise InvalidEvidence("invalid exported device identity")
    if type(raw.get("version")) is not int or raw["version"] != EXPORTED_IDENTITY_VERSION:
        raise InvalidEvidence("unsupported exported device identity version")
    if raw.get("algorithm") != EXPORTED_IDENTITY_ALGORITHM:
        raise InvalidEvidence("unsupported exported device identity algorithm")
    prefix = raw.get("hashPrefix")
    if not isinstance(prefix, str) or not prefix:
        raise InvalidEvidence("missing exported device identity hash prefix")
    error: Optional[str] = None
    if prefix != BAND_IDENTITY_HASH_PREFIX:
        # Only the app's stable domain separator is supported. Any other prefix
        # (or a different case of it) makes the exported digests unverifiable.
        error = "unsupported exported device identity hash prefix"
    band_hash = raw.get("bandIdHash")
    if band_hash is not None and not _strict_band_hash(band_hash):
        error = error or "malformed exported bandIdHash"
        band_hash = None
    checkpoint_hash = raw.get("checkpointDeviceIdentifierHash")
    if checkpoint_hash is not None:
        checkpoint_hash = (None if error is not None
                           else _hex64(checkpoint_hash, "checkpointDeviceIdentifierHash"))
    return ExportedDeviceIdentity(
        band_id_hash=band_hash,
        hash_prefix=BAND_IDENTITY_HASH_PREFIX,
        source=_optional_str(raw.get("bandIdSource"), "bandIdSource"),
        app_version=_optional_str(raw.get("appVersion"), "appVersion"),
        app_build=_optional_str(raw.get("appBuild"), "appBuild"),
        checkpoint_device_hash=checkpoint_hash,
        checkpoint_firmware_revision=_optional_str(raw.get("checkpointFirmwareRevision"),
                                                   "checkpointFirmwareRevision"),
        identity_error=error,
    )


def _identity_token(snapshot: Snapshot) -> tuple[Optional[str], Optional[str]]:
    """Return (hashed identity token, evidence source) for one snapshot.

    Prefers the exported hashed identity, falls back to the checkpoint
    `device_identifier` for archives written before the export block existed.
    """
    exported = snapshot.exported_identity
    prefix = exported.hash_prefix if exported is not None else BAND_IDENTITY_HASH_PREFIX
    if exported is not None and exported.band_id_hash:
        return exported.band_id_hash, exported.source or "exported"
    if snapshot.checkpoint_device_id:
        return (_band_identity_hash(snapshot.checkpoint_device_id, prefix),
                exported.source if exported is not None and exported.source
                else "checkpoint device_identifier")
    return None, None


# --------------------------------------------------------------------------- #
# Snapshot loading (read-only)
# --------------------------------------------------------------------------- #
def _load_manifest(snapshot_dir: Path) -> dict[str, Any]:
    manifest = _decode_json((snapshot_dir / "manifest.json").read_bytes())
    if not isinstance(manifest, dict):
        raise InvalidEvidence("invalid manifest")
    if manifest.get("formatVersion") != 1 or manifest.get("purpose") not in ("diagnostics", "strap-backup"):
        raise MissingEvidence("native STRAP export manifest required")
    if type(manifest.get("algorithmVersion")) is not int or manifest["algorithmVersion"] <= 0:
        raise MissingEvidence("algorithm version unavailable")
    files = manifest.get("files")
    if not isinstance(files, list):
        raise MissingEvidence("manifest file inventory missing")
    seen = set()
    for item in files:
        if not isinstance(item, dict):
            raise InvalidEvidence("invalid manifest entry")
        name = item.get("path")
        if not isinstance(name, str) or not name or any(p in ("", ".", "..") for p in name.split("/")) or "\\" in name or ":" in name:
            raise InvalidEvidence("unsafe manifest path")
        if name in seen:
            raise InvalidEvidence("duplicate manifest entry")
        seen.add(name)
        if name.startswith("source-inventory/"):
            continue  # Original live sidecar observations, not snapshot files.
        target = snapshot_dir.joinpath(*name.split("/"))
        if any(p.is_symlink() for p in (target, *target.parents)):
            raise InvalidEvidence("symbolic link in snapshot evidence")
        if not target.is_file():
            raise MissingEvidence("manifest-listed file missing")
        digest = hashlib.sha256()
        with target.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        if type(item.get("bytes")) is not int or item["bytes"] != target.stat().st_size or item.get("sha256") != digest.hexdigest():
            raise InvalidEvidence("manifest checksum or size mismatch")
    if not {"history.sqlite", "persisted-records.plist"} <= seen:
        raise MissingEvidence("history and persisted-record checksums required")
    if any((snapshot_dir / ("history.sqlite" + suffix)).exists() for suffix in ("-wal", "-shm", "-journal")):
        raise MissingEvidence("use exported standalone SQLite, not live database sidecars")
    return manifest


def load_history_records(snapshot_dir: Path) -> tuple[dict[int, RecordFingerprint], Optional[str]]:
    """Read history_sample rows read-only. Returns (records, error)."""
    db_path = snapshot_dir / "history.sqlite"
    records: dict[int, RecordFingerprint] = {}

    if not db_path.exists():
        return records, "history.sqlite not found"

    conn: Optional[sqlite3.Connection] = None
    try:
        conn = sqlite3.connect(db_path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
        conn.execute("PRAGMA query_only=ON")
        if conn.execute("PRAGMA quick_check").fetchall() != [("ok",)]:
            raise InvalidEvidence("SQLite integrity check failed")
        conn.row_factory = sqlite3.Row
        cur = conn.cursor()
        cur.execute(
            "SELECT name FROM sqlite_master WHERE type='table' AND name='history_sample'"
        )
        if cur.fetchone() is None:
            return records, "history_sample table missing"
        cur.execute("SELECT unix, payload FROM history_sample ORDER BY unix")
        for row in cur.fetchall():
            unix, payload = row["unix"], row["payload"]
            if not _valid_unix(unix) or unix in records:
                raise InvalidEvidence("invalid or duplicate historical timestamp")
            if not isinstance(payload, (bytes, str)) or not payload:
                raise InvalidEvidence("missing historical payload")
            raw_bytes = payload.encode("utf-8") if isinstance(payload, str) else payload
            obj = _decode_json(raw_bytes)
            if not isinstance(obj, dict) or not isinstance(obj.get("header"), dict):
                raise InvalidEvidence("malformed historical payload")
            if type(obj["header"].get("unix")) is not int or obj["header"]["unix"] != unix:
                raise InvalidEvidence("timestamp differs from payload header")
            if type(obj.get("heartRate")) is not int or not isinstance(obj.get("rrIntervalsMS"), list):
                raise InvalidEvidence("required sample fields missing")
            raw_hash = _sha256(raw_bytes)
            semantic_hash = _fingerprint(obj)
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


def _decode_sleep_session(obj: dict[str, Any]) -> SleepSessionRecord:
    if not isinstance(obj, dict):
        raise InvalidEvidence("invalid sleep session")
    source, start, end = (obj.get(k) for k in ("sourceStartUnix", "startUnix", "endUnix"))
    version, edited = obj.get("version"), obj.get("isEdited")
    if not all(_valid_unix(v) for v in (source, start, end)) or end <= start:
        raise InvalidEvidence("invalid sleep boundaries")
    if type(version) is not int or version <= 0 or type(edited) is not bool:
        raise InvalidEvidence("invalid sleep version or edit flag")
    tz = obj.get("timezoneIdentifier")
    if tz is not None and not isinstance(tz, str):
        raise InvalidEvidence("invalid sleep timezone")
    lifecycle = f"{source}-{end}"
    if obj.get("lifecycleID", lifecycle) != lifecycle:
        raise InvalidEvidence("invalid sleep lifecycle identity")
    # Only version is excluded: authorization cannot waive changed stages,
    # source bounds, corrections, heart-rate samples or other content.
    content_hash = _fingerprint({k: v for k, v in obj.items() if k != "version"})
    return SleepSessionRecord(source, start, end, version, edited, tz, lifecycle, content_hash)


def _load_preferences(snapshot_dir: Path):
    prefs = plistlib.loads((snapshot_dir / "persisted-records.plist").read_bytes())
    if not isinstance(prefs, dict):
        raise InvalidEvidence("invalid persisted preferences")
    return {k: _decode_json(v) if isinstance(v, bytes) else v
            for k, v in prefs.items()
            if k in (DAYS_KEY, SUMMARY_KEY, ANALYSIS_KEY, CORRECTIONS_KEY)}


def load_sleep_sessions(snapshot_dir: Path) -> list[SleepSessionRecord]:
    # Actual canonical sessions live in the saved capture summary.
    # The sleep-recovery vault contains replaced caches, not independent nights.
    summary = _load_preferences(snapshot_dir).get(SUMMARY_KEY)
    if summary is None:
        return []
    if not isinstance(summary, dict) or not isinstance(summary.get("sleepSessions"), list):
        raise MissingEvidence("canonical sleep session collection unavailable")
    sessions = [_decode_sleep_session(row) for row in summary["sleepSessions"]]
    if len({s.lifecycle_id for s in sessions}) != len(sessions):
        raise InvalidEvidence("duplicate canonical sleep identity")
    return sorted(sessions, key=lambda s: (s.source_start_unix, s.start_unix))


def load_persisted_metrics(snapshot_dir: Path) -> list[MetricSample]:
    prefs = _load_preferences(snapshot_dir)
    days = prefs.get(DAYS_KEY, [])
    if not isinstance(days, list):
        raise InvalidEvidence("invalid day metrics collection")
    metrics = []
    seen = set()
    for row in days:
        if not isinstance(row, dict) or not isinstance(row.get("dateKey"), str) or not row["dateKey"]:
            raise InvalidEvidence("day metric identity missing")
        day = row["dateKey"]
        if day in seen:
            raise InvalidEvidence("duplicate day metric identity")
        seen.add(day)
        source = row.get("source", row.get("state"))
        if source is not None and not isinstance(source, str):
            raise InvalidEvidence("invalid metric source")
        for key in ("lnRMSSD", "restingHR", "strain", "sleepHours", "sleepPerformancePct"):
            if key in row:
                value = row[key]
                if value is not None and (isinstance(value, bool) or not isinstance(value, (int, float, Decimal)) or not math.isfinite(float(value))):
                    raise InvalidEvidence("invalid persisted metric value")
                metrics.append(MetricSample(key, day, None if value is None else float(value), source,
                                            content_hash=_fingerprint(value)))
        metrics.append(MetricSample("day_record", day, None, source,
                                    content_hash=_fingerprint(row)))
    analysis = prefs.get(ANALYSIS_KEY)
    if analysis is not None:
        if not isinstance(analysis, dict):
            raise InvalidEvidence("invalid saved sleep analysis")
        metrics.append(MetricSample("saved_sleep_analysis", "latest", None, ANALYSIS_KEY,
                                    content_hash=_fingerprint(analysis)))
    return metrics


def _load_auxiliary(snapshot_dir: Path):
    """Preserve additional retained records according to their actual keys."""
    db_path = snapshot_dir / "history.sqlite"
    auxiliary = {}
    device = None
    conn = sqlite3.connect(db_path.resolve().as_uri() + "?mode=ro&immutable=1", uri=True)
    try:
        conn.execute("PRAGMA query_only=ON")
        names = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "history_sync_checkpoint" in names:
            ids = conn.execute("SELECT device_identifier FROM history_sync_checkpoint").fetchall()
            if len(ids) > 1:
                raise InvalidEvidence("duplicate sync checkpoint")
            if ids:
                device = ids[0][0]
                if device is not None and (not isinstance(device, str) or not device.strip()):
                    raise InvalidEvidence("invalid checkpoint device identity")
        for name, query in (
            ("live_rr_record", "SELECT source_id, unix, payload FROM live_rr_record"),
            ("revision_evidence", "SELECT source, revision, epoch, subsec, sequence, payload FROM revision_evidence"),
        ):
            if name not in names:
                continue
            rows = {}
            for row in conn.execute(query):
                payload = row[-1]
                if not isinstance(payload, bytes) or not payload or not isinstance(row[0], str) or not row[0]:
                    raise InvalidEvidence("malformed auxiliary record")
                if name == "live_rr_record":
                    obj = _decode_json(payload)
                    if not _valid_unix(row[1]) or not isinstance(obj, dict) or obj.get("id") != row[0] or not isinstance(obj.get("source"), str) or not isinstance(obj.get("sample"), dict) or obj["sample"].get("unix") != row[1]:
                        raise InvalidEvidence("live RR identity or timestamp mismatch")
                    key, digest = row[0], _fingerprint([row[1], obj])
                else:
                    if not _valid_unix(row[2]) or len(payload) < 13 or (
                        payload[1], int.from_bytes(payload[7:11], "little"),
                        int.from_bytes(payload[11:13], "little"), int.from_bytes(payload[3:7], "little")
                    ) != row[1:5]:
                        raise InvalidEvidence("native revision header mismatch")
                    digest = _sha256(payload)
                    # Payload is part of the actual revision_evidence primary key.
                    key = _fingerprint([*row[:-1], digest])
                if key in rows:
                    raise InvalidEvidence("duplicate auxiliary archive identity")
                rows[key] = digest
            auxiliary[name] = rows
    finally:
        conn.close()
    return auxiliary, device


def load_snapshot(snapshot_dir: Path) -> Snapshot:
    manifest = _load_manifest(snapshot_dir)
    records, err = load_history_records(snapshot_dir)
    if err:
        raise MissingEvidence(err)
    inventory = manifest.get("database")
    if not isinstance(inventory, dict) or type(inventory.get("rows")) is not int:
        raise MissingEvidence("database inventory unavailable")
    if inventory["rows"] != len(records):
        raise InvalidEvidence("database inventory count mismatch")
    prefs = _load_preferences(snapshot_dir)
    sessions = load_sleep_sessions(snapshot_dir)
    metrics = load_persisted_metrics(snapshot_dir)
    auxiliary, device = _load_auxiliary(snapshot_dir)
    auxiliary["sleep-recovery"] = {f["path"]: f["sha256"] for f in manifest["files"]
                                  if f["path"].startswith("sleep-recovery/")}
    corrections = prefs.get(CORRECTIONS_KEY, {})
    if not isinstance(corrections, dict):
        raise InvalidEvidence("invalid manual correction store")
    for key, times in corrections.items():
        if not isinstance(key, str) or not key.isdecimal() or not _valid_unix(int(key)) or not isinstance(times, list) or len(times) != 2 or not all(_valid_unix(v) for v in times) or not 0 < times[1] - times[0] <= 86400:
            raise InvalidEvidence("malformed manual correction")
    exported = parse_exported_identity(manifest)
    if exported is not None:
        # The checkpoint row is independent evidence: the raw identifier stays
        # in history.sqlite even when `checkpointDeviceIdentifierHash` is absent.
        # Always compare it, so an edited exported hash cannot pass unnoticed.
        expected = _band_identity_hash(device, BAND_IDENTITY_HASH_PREFIX) if device else None
        if exported.identity_error is not None:
            # Malformed exported hash: contradictory next to real evidence,
            # otherwise it stays missing evidence (INCONCLUSIVE).
            if expected is not None:
                raise InvalidEvidence(
                    f"{exported.identity_error} conflicts with checkpoint device identity")
        else:
            if exported.band_id_hash and expected and exported.band_id_hash != expected:
                raise InvalidEvidence("exported/checkpoint device identity conflict")
            if exported.checkpoint_device_hash and expected and exported.checkpoint_device_hash != expected:
                raise InvalidEvidence("checkpoint device identity hash conflict")
            if (exported.checkpoint_device_hash and exported.band_id_hash
                    and exported.checkpoint_device_hash != exported.band_id_hash):
                raise InvalidEvidence("exported/checkpoint device identity conflict")
    identities = {manifest[k] for k in DEVICE_ID_KEYS if isinstance(manifest.get(k), str) and manifest[k].strip()}
    if device:
        identities.add(device)
    if len(identities) > 1:
        raise InvalidEvidence("manifest/checkpoint identity conflict")
    issues = []
    if not records:
        issues.append("no historical seconds")
    if not sessions:
        issues.append("no canonical sleep sessions")
    if not any(m.name == "day_record" for m in metrics):
        issues.append("no day metrics")
    if any(s.is_edited and [s.start_unix, s.end_unix] not in corrections.values() for s in sessions):
        issues.append("edited sleep without matching correction evidence")
    if not device and not (exported is not None and exported.band_id_hash):
        issues.append("database device identity unavailable")
    return Snapshot(snapshot_dir, manifest, records, sessions, metrics,
                    corrections, auxiliary, issues, device, exported)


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
    if x.content_hash != y.content_hash:
        reasons.append(("persisted sleep content changed", False))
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
            if (x.value, x.source, x.algorithm_version, x.content_hash) != (y.value, y.source, y.algorithm_version, y.content_hash):
                md.modified.append((x, y))
        diffs.append(md)
    return diffs


# --------------------------------------------------------------------------- #
# Verification
# --------------------------------------------------------------------------- #
def _device_identity(a: Snapshot, b: Snapshot) -> Optional[tuple[str, str]]:
    """Return (status, reason) if device identity is missing or mismatched.

    Prefers the exported hashed identity and falls back to the checkpoint
    `device_identifier` for legacy archives. Raw identifiers are only ever
    compared through the same salted hash, so a mixed pair (one exported, one
    legacy) still compares correctly.

    Missing identity -> INCONCLUSIVE (cannot confirm same source).
    Mismatched identity -> FAIL (unrelated snapshots or conflicting evidence).
    Returns None when identity is present and consistent.
    """
    a_token, a_source = _identity_token(a)
    b_token, b_source = _identity_token(b)
    if not a_token or not b_token:
        return ("INCONCLUSIVE",
                f"missing device identity (a={a_source or 'none'}, b={b_source or 'none'})")
    if a_token != b_token:
        return ("FAIL",
                f"device identity mismatch: {a_source or 'unknown'} vs {b_source or 'unknown'}")
    return None


def verify(snapshot_a_dir: str | Path, snapshot_b_dir: str | Path, *, authorized_migration: Optional[tuple[int, int]] = None) -> VerificationReport:
    a_path = Path(snapshot_a_dir).resolve()
    b_path = Path(snapshot_b_dir).resolve()

    report = VerificationReport(
        snapshot_a=str(a_path), snapshot_b=str(b_path), overall="INCONCLUSIVE", exit_code=EXIT_INCONCLUSIVE
    )

    try:
        a = load_snapshot(a_path)
        b = load_snapshot(b_path)
    except InvalidEvidence as exc:
        report.checks.append(CheckResult("snapshot_evidence", "FAIL", {"error": str(exc)}))
        report.overall, report.exit_code = "FAIL", EXIT_FAIL
        return report
    except (OSError, ValueError, TypeError, OverflowError, sqlite3.Error, plistlib.InvalidFileException) as exc:
        report.checks.append(CheckResult("snapshot_evidence", "INCONCLUSIVE",
            {"reason": str(exc) if isinstance(exc, MissingEvidence) else "unreadable or unsupported snapshot"}))
        return report

    # 1. Reject unrelated / incomplete inputs.
    a_token, a_source = _identity_token(a)
    b_token, b_source = _identity_token(b)
    device_issue = _device_identity(a, b)
    if device_issue is not None:
        status, reason = device_issue
        report.checks.append(
            CheckResult("snapshot_compatibility", status, {
                "reason": reason,
                "identity_hash_a": a_token,
                "identity_hash_b": b_token,
            })
        )
        report.overall = status
        report.exit_code = EXIT_INCONCLUSIVE if status == "INCONCLUSIVE" else EXIT_FAIL
        return report

    a_build = a.manifest.get("build")
    b_build = b.manifest.get("build")
    if a_build and b_build and a_build != b_build:
        # Different builds are expected across an upgrade; allowed.
        pass

    issues = [*("pre: " + i for i in a.issues), *("post: " + i for i in b.issues)]
    report.checks.append(CheckResult("snapshot_completeness", "INCONCLUSIVE" if issues else "PASS",
                                    {"missing_evidence": issues}))

    report.checks.append(
        CheckResult("snapshot_compatibility", "PASS", {
            "device_identity_a": (a.exported_identity.to_dict() if a.exported_identity else None),
            "device_identity_b": (b.exported_identity.to_dict() if b.exported_identity else None),
            "identity_source_a": a_source,
            "identity_source_b": b_source,
            "identity_hash_a": a_token,
            "identity_hash_b": b_token,
        })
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
    version_bump = a_ver is not None and b_ver is not None and b_ver > a_ver
    migration_authorized = version_bump and authorized_migration == (a_ver, b_ver)
    version_transitions_allowed = migration_authorized and all(
        x.version == y.version or (x.version, y.version) == authorized_migration
        for x, y, _ in sleep.matched
    )
    migration_fail = a_ver != b_ver and not migration_authorized
    report.migration = {
        "algorithm_version_a": a_ver,
        "algorithm_version_b": b_ver,
        "version_bump": version_bump,
        "authorized_migration": migration_authorized,
    }

    # Sleep unintended change: boundary/correction changes always fail.
    # Version changes count as unintended only when migration is NOT authorized.
    sleep_version_unauthorized = sleep.version_changes > 0 and not version_transitions_allowed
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
    report.checks.append(CheckResult("algorithm_migration", "FAIL" if migration_fail else "PASS", report.migration))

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

    # 6. Retain correction authority and archived auxiliary evidence.
    correction_fail = a.corrections != b.corrections
    report.checks.append(CheckResult("manual_corrections", "FAIL" if correction_fail else "PASS",
                                     {"pre_count": len(a.corrections), "post_count": len(b.corrections)}))
    auxiliary_fail = False
    for name in sorted(set(a.auxiliary) | set(b.auxiliary) | {"live_rr_record", "revision_evidence"}):
        before, after = a.auxiliary.get(name), b.auxiliary.get(name)
        if before is None:
            issues.append("pre: auxiliary evidence unavailable: " + name)
            status, lost, changed = "INCONCLUSIVE", 0, 0
        else:
            lost = len(set(before) - set(after or {}))
            changed = sum(before[k] != after[k] for k in before.keys() & after.keys()) if after is not None else 0
            status = "FAIL" if after is None or lost or changed else "PASS"
            auxiliary_fail |= status == "FAIL"
        report.checks.append(CheckResult(name, status, {"missing": lost, "changed": changed}))
    if hist_fail or sleep_fail or metrics_fail or migration_fail or correction_fail or auxiliary_fail:
        report.overall, report.exit_code = "FAIL", EXIT_FAIL
    elif issues:
        report.overall, report.exit_code = "INCONCLUSIVE", EXIT_INCONCLUSIVE
    else:
        report.overall, report.exit_code = "PASS", EXIT_PASS

    return report


# --------------------------------------------------------------------------- #
# Reporting
# --------------------------------------------------------------------------- #
def render_json(report: VerificationReport) -> str:
    return json.dumps(report.to_dict(), indent=2, sort_keys=True)


def render_human(report: VerificationReport) -> str:
    lines: list[str] = []
    lines.append("IPA Upgrade Integrity Guardian V1.1 — persisted evidence only")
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
        lines.append(f"  missing in B: {len(s.missing_in_b)}  missing in A: {len(s.missing_in_a)}")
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
    parser = argparse.ArgumentParser(description="IPA Upgrade Integrity Guardian V1.1")
    parser.add_argument("snapshot_a", help="Path to pre-upgrade STRAP snapshot directory")
    parser.add_argument("snapshot_b", help="Path to post-upgrade STRAP snapshot directory")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON report")
    parser.add_argument("--output", help="Write report to file instead of stdout")
    parser.add_argument("--authorize-migration", type=int, nargs=2, metavar=("FROM", "TO"),
                        help="Authorize only this increasing version transition")
    args = parser.parse_args(argv)

    report = verify(args.snapshot_a, args.snapshot_b,
                    authorized_migration=tuple(args.authorize_migration) if args.authorize_migration else None)

    text = render_json(report) if args.json else render_human(report)
    if args.output:
        Path(args.output).write_text(text + "\n", encoding="utf-8")
    else:
        print(text)

    return report.exit_code


if __name__ == "__main__":
    sys.exit(main())
