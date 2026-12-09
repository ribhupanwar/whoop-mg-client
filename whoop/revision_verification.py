"""Independent local verification and replay harness for WHOOP Gen5 revisions.

The harness audits a retained capture *end to end* for every known historical
record revision:

    Received -> CRC validated -> correctly identified -> decoded -> persisted
             -> hydrated -> production consumer

It reuses the production protocol decoders (``whoop.framing``,
``whoop.raw_pipeline_diagnostics``, ``whoop.records``) instead of re-deriving
wire layouts. For each revision it reports whether the whole chain is proven
on real bytes, and separates that from synthetic fixtures and from assumptions
that have no retained frame behind them.

Design rules
------------
* Never fabricate a record to make a revision look "observed". ``synthetic``
  fixtures are tagged as such and never count as hardware evidence.
* Never present a vendor alias (e.g. Rev24) as a distinct on-wire layout.
* Never claim a scored physiological consumer exists when the revision is
  diagnostics-only.
* Duplicate frames, timestamp discontinuities, missing fields, discarded
  validated records and cross-source contamination are first-class findings.

This module is pure standard-library and imports no Bluetooth dependency, so it
runs on every CI runner.
"""

from __future__ import annotations

import json
import struct
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Iterator

from .framing import GEN5_PROFILE, FrameReassembler, parse_frame
from .raw_pipeline_diagnostics import decode_dedicated_imu_raw, short_characteristic_name
from .records import V18Sample
from .revision_registry import (
    REGISTRY,
    RevisionSpec,
    consumers_for,
    registry_rows,
    resolve,
    spec_for,
)

MIN_PLAUSIBLE_UNIX = 1_700_000_000
MAX_PLAUSIBLE_UNIX = 4_102_444_800

STAGE_RECEIVED = "received"
STAGE_CRC = "crc_validated"
STAGE_IDENTIFIED = "identified"
STAGE_DECODED = "decoded"
STAGE_PERSISTED = "persisted"
STAGE_HYDRATED = "hydrated"
STAGE_CONSUMER = "consumer"

STAGES = (
    STAGE_RECEIVED,
    STAGE_CRC,
    STAGE_IDENTIFIED,
    STAGE_DECODED,
    STAGE_PERSISTED,
    STAGE_HYDRATED,
    STAGE_CONSUMER,
)

# v18 fields that a persisted record must carry to be a complete 1 Hz sample.
REQUIRED_V18_FIELDS = ("heart_rate", "unix", "record_index")
OPTIONAL_V18_FIELDS = (
    "rr_intervals_ms",
    "dynamic_accel_g",
    "gravity_g",
    "skin_temp_c",
    "step_motion_counter",
    "sleep_state",
)


@dataclass(frozen=True)
class CapturedFrame:
    """One CRC-validated inner frame with the characteristic it arrived on."""

    characteristic: str
    inner: bytes
    source: str = "capture"
    synthetic: bool = False


@dataclass
class RevisionChain:
    """Observed evidence for one revision's full pipeline chain."""

    revision: int
    label: str
    frames_received: int = 0
    frames_crc_valid: int = 0
    frames_identified: int = 0
    frames_decoded: int = 0
    frames_persisted: int = 0
    frames_hydrated: int = 0
    frames_consumed: int = 0
    decode_failures: int = 0
    duplicate_frames: int = 0
    timestamp_discontinuities: int = 0
    missing_fields: Counter = field(default_factory=Counter)
    ordered_unix: list[int] = field(default_factory=list)
    observed_unix: set = field(default_factory=set)

    def mark(self, stage: str) -> None:
        if stage == STAGE_RECEIVED:
            self.frames_received += 1
        elif stage == STAGE_CRC:
            self.frames_crc_valid += 1
        elif stage == STAGE_IDENTIFIED:
            self.frames_identified += 1
        elif stage == STAGE_DECODED:
            self.frames_decoded += 1
        elif stage == STAGE_PERSISTED:
            self.frames_persisted += 1
        elif stage == STAGE_HYDRATED:
            self.frames_hydrated += 1
        elif stage == STAGE_CONSUMER:
            self.frames_consumed += 1

    def note_timestamp(self, unix: int | None, *, one_per_second: bool = True) -> None:
        """Track cross-record time integrity with the revision's own cadence.

        ``one_per_second`` is true only for 1 Hz summaries (v18/R24), where a
        repeated unix is a true duplicate. High-rate families (v20 five blocks,
        v21 six IMU blocks, v26 waveform) legitimately emit many frames per
        second, so repeats are expected and out-of-order seconds are the only
        discontinuity signal.
        """
        if unix is None or not (MIN_PLAUSIBLE_UNIX <= unix <= MAX_PLAUSIBLE_UNIX):
            return
        newest = self.ordered_unix[-1] if self.ordered_unix else None
        if one_per_second:
            if unix in self.observed_unix:
                self.duplicate_frames += 1
                return
            self.observed_unix.add(unix)
            if newest is not None and unix < newest:
                self.timestamp_discontinuities += 1
            self.ordered_unix.append(unix)
            return
        # High-rate: only a brand-new second updates the frontier; an earlier
        # second arriving after a later one is an out-of-order discontinuity.
        if unix in self.observed_unix:
            return
        self.observed_unix.add(unix)
        if newest is not None and unix < newest:
            self.timestamp_discontinuities += 1
        else:
            self.ordered_unix.append(unix)

    def note_duplicate_timestamp(self, unix: int | None) -> None:
        """Count a repeated timestamp seen by a *different* importer."""
        if unix is not None and unix in self.observed_unix:
            self.duplicate_frames += 1

    def stage_reached(self) -> str:
        for stage in reversed(STAGES):
            if getattr(self, f"frames_{_stage_attr(stage)}") > 0:
                return stage
        return "none"

    def failures(self) -> list[str]:
        spec = spec_for(self.revision)
        issues: list[str] = []
        if self.frames_crc_valid and not self.frames_identified:
            issues.append("crc_valid_frames_not_identified")
        if self.frames_identified and not self.frames_decoded and spec and spec.is_implemented:
            issues.append("identified_frames_failed_decode")
        if self.frames_decoded and not self.frames_persisted and spec and spec.is_scored:
            issues.append("decoded_scored_frames_not_persisted")
        if self.frames_persisted and not self.frames_hydrated:
            issues.append("persisted_frames_not_hydrated")
        if self.duplicate_frames:
            issues.append(f"duplicate_frames={self.duplicate_frames}")
        if self.timestamp_discontinuities:
            issues.append(f"timestamp_discontinuities={self.timestamp_discontinuities}")
        if sum(self.missing_fields.values()):
            issues.append("missing_fields=" + ",".join(sorted(self.missing_fields)))
        return issues

    def to_dict(self) -> dict:
        return {
            "revision": self.revision,
            "label": self.label,
            "stage_reached": self.stage_reached(),
            "frames_received": self.frames_received,
            "frames_crc_valid": self.frames_crc_valid,
            "frames_identified": self.frames_identified,
            "frames_decoded": self.frames_decoded,
            "frames_persisted": self.frames_persisted,
            "frames_hydrated": self.frames_hydrated,
            "frames_consumed": self.frames_consumed,
            "decode_failures": self.decode_failures,
            "duplicate_frames": self.duplicate_frames,
            "timestamp_discontinuities": self.timestamp_discontinuities,
            "missing_field_counts": dict(self.missing_fields),
            "issues": self.failures(),
        }


def _stage_attr(stage: str) -> str:
    return {
        STAGE_RECEIVED: "received",
        STAGE_CRC: "crc_valid",
        STAGE_IDENTIFIED: "identified",
        STAGE_DECODED: "decoded",
        STAGE_PERSISTED: "persisted",
        STAGE_HYDRATED: "hydrated",
        STAGE_CONSUMER: "consumed",
    }[stage]


def _audit_v18_fields(sample: V18Sample, chain: RevisionChain) -> None:
    """Flag structurally missing fields, not physiologically absent ones.

    ``heart_rate == 0`` is the documented "absent / off-skin" value, and a
    ``record_index`` of 0 can occur at the start of a band epoch. Only flag a
    field that a well-formed v18 record must always carry: an out-of-window
    unix or a score-relevant field that is ``None`` when HR is present.
    """
    if not (MIN_PLAUSIBLE_UNIX <= sample.unix <= MAX_PLAUSIBLE_UNIX):
        chain.missing_fields["unix"] += 1
    if sample.heart_rate and sample.dynamic_accel_g is None:
        chain.missing_fields["dynamic_accel_g"] += 1
    if sample.heart_rate and sample.rr_intervals_ms is None:
        chain.missing_fields["rr_intervals_ms"] += 1


def _decoded_unix(decoded: object) -> int | None:
    if isinstance(decoded, V18Sample):
        return decoded.unix
    header = getattr(decoded, "header", None)
    if header is not None and getattr(header, "unix", None):
        return int(header.unix)
    unix = getattr(decoded, "unix", None)
    return int(unix) if unix else None


class CaptureReplay:
    """Reassemble one capture file and attribute frames to revisions."""

    def __init__(self) -> None:
        self._reassemblers: dict[str, FrameReassembler] = {}
        self.chunk_counts: Counter = Counter()
        self.bad_hex_lines = 0
        self.corrupt_lines = 0
        self.chunk_frames: list[CapturedFrame] = []
        self.explicit_frames: list[CapturedFrame] = []
        self.markers: list[dict] = []
        self.firmware: str | None = None
        self._jsonl_frame_paths: set[str] = set()

    @property
    def frames(self) -> list[CapturedFrame]:
        """Canonical frame stream: reassembled chunks, else explicit frames.

        Production capture writers emit both a ``chunk`` and a ``frame`` line
        per notification. Counting both would double every record and create
        phantom duplicates, so the reassembled chunk stream is authoritative
        when it exists (it also exercises CRC); explicit frames are the fallback
        for captures that logged only the post-CRC frame.
        """
        return self.chunk_frames if self.chunk_frames else self.explicit_frames

    def feed_chunk(self, characteristic: str, raw: bytes) -> list[bytes]:
        self.chunk_counts[characteristic] += 1
        if characteristic == "fd4b0007_memfault":
            return []
        reassembler = self._reassemblers.setdefault(characteristic, FrameReassembler(GEN5_PROFILE))
        return reassembler.feed(raw)

    def ingest_lines(self, lines: Iterable[str]) -> None:
        for raw_line in lines:
            line = raw_line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                self.corrupt_lines += 1
                continue
            if not isinstance(obj, dict):
                continue
            if "marker" in obj:
                self.markers.append(obj)
                if self.firmware is None and obj.get("firmware"):
                    self.firmware = str(obj["firmware"])
                continue
            if "chunk" in obj:
                characteristic = short_characteristic_name(str(obj.get("uuid", "")))
                try:
                    raw = bytes.fromhex(str(obj["chunk"]))
                except ValueError:
                    self.bad_hex_lines += 1
                    continue
                for inner in self.feed_chunk(characteristic, raw):
                    self.chunk_frames.append(CapturedFrame(characteristic, inner, source="chunk"))
                continue
            if isinstance(obj.get("frame"), dict):
                frame = obj["frame"]
                characteristic = short_characteristic_name(str(frame.get("uuid", "")))
                try:
                    inner = bytes.fromhex(str(frame.get("inner", "")))
                except ValueError:
                    self.bad_hex_lines += 1
                    continue
                self._jsonl_frame_paths.add(characteristic)
                self.explicit_frames.append(CapturedFrame(characteristic, inner, source="jsonl_frame"))

    def ingest_file(self, path: str | Path) -> None:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            self.ingest_lines(handle)

    def dropped_bytes(self) -> int:
        return sum(r.dropped_bytes for r in self._reassemblers.values())

    def bad_frames(self) -> int:
        return sum(r.bad_frames for r in self._reassemblers.values())


def iter_frames(frames: Iterable[CapturedFrame]) -> Iterator[CapturedFrame]:
    yield from frames


def classify_frame(inner: bytes) -> tuple[int | None, RevisionSpec | None, str | None]:
    """Return ``(revision, spec, rejection)`` for one CRC-validated inner frame."""
    if not inner:
        return None, None, "empty_inner"
    packet_type = inner[0]
    if packet_type not in (0x2F, 0x28, 0x2B):
        return None, None, f"packet_type_0x{packet_type:02X}_not_revision_bearing"
    if len(inner) < 2:
        return None, None, "truncated_revision_byte"
    revision = inner[1]
    spec = spec_for(revision)
    if spec is None:
        return revision, None, f"revision_{revision}_unregistered"
    if packet_type not in spec.transport_packet_types and spec.transport_packet_types:
        if not (packet_type == 0x2B and spec.revision in (10, 16, 17, 21)):
            return revision, spec, f"packet_type_0x{packet_type:02X}_unexpected_for_revision_{revision}"
    return revision, spec, None


def _decode_imu_or_v21(inner: bytes, spec: RevisionSpec) -> object:
    """v21 arrives on both 0x2F and 0x2B; the dedicated 51/52 raw is separate."""
    if inner[0] in (0x33, 0x34):
        return decode_dedicated_imu_raw(inner)
    return spec.decode(inner)


def verify_frames(
    frames: Iterable[CapturedFrame],
    *,
    registry: dict[int, RevisionSpec] | None = None,
) -> dict[int, RevisionChain]:
    """Run the identify -> decode stages for every frame and tally per revision.

    ``Received`` is counted before CRC validation; the harness is fed only
    frames that already passed CRC when reading a retained capture, so
    ``frames_received == frames_crc_valid`` for capture-sourced frames and
    ``frames_crc_valid == 0`` for synthetic frames that were not framed.
    """
    registry = registry or REGISTRY
    chains: dict[int, RevisionChain] = {}
    for frame in frames:
        revision, spec, rejection = classify_frame(frame.inner)
        if revision is None:
            continue
        chain = chains.get(revision)
        if chain is None:
            chain = RevisionChain(revision, spec.label if spec else f"revision {revision}")
            chains[revision] = chain
        chain.mark(STAGE_RECEIVED)
        if not frame.synthetic:
            chain.mark(STAGE_CRC)
        if rejection is not None or spec is None:
            continue
        chain.mark(STAGE_IDENTIFIED)
        if spec.decode is None:
            continue
        try:
            decoded = _decode_imu_or_v21(frame.inner, spec)
        except Exception:  # noqa: BLE001 - a decoder crash is a finding, not a stop
            chain.decode_failures += 1
            continue
        if decoded is None:
            chain.decode_failures += 1
            continue
        chain.mark(STAGE_DECODED)
        # v18/R24 are the 1 Hz summaries; v26 is exactly one optical waveform
        # per second. v20 (five optical blocks) and v21 (six IMU blocks) emit
        # several records per second, so repeats are expected for them only.
        chain.note_timestamp(
            _decoded_unix(decoded),
            one_per_second=revision in (18, 24, 26),
        )
        if isinstance(decoded, V18Sample):
            _audit_v18_fields(decoded, chain)
    return chains


@dataclass
class PersistedAudit:
    """Reconcile decoded revisions against what an on-disk archive holds."""

    archive_path: str
    sample_rows: int = 0
    live_rr_rows: int = 0
    history_meta: dict[str, str] = field(default_factory=dict)
    sample_layout: str = "unknown"
    sample_payload_keys: Counter = field(default_factory=Counter)
    duplicate_unix: int = 0
    timestamp_discontinuities: int = 0
    noncontiguous_gaps: int = 0
    invalid_payload_rows: int = 0
    hydrated_v18: int = 0
    sources: Counter = field(default_factory=Counter)
    source_contamination: int = 0
    live_rr_sources: Counter = field(default_factory=Counter)
    revision_tagged_rows: Counter = field(default_factory=Counter)
    revision_evidence_by_revision: Counter = field(default_factory=Counter)

    def to_dict(self) -> dict:
        return {
            "archive_path": self.archive_path,
            "sample_rows": self.sample_rows,
            "live_rr_rows": self.live_rr_rows,
            "sample_layout": self.sample_layout,
            "sample_payload_keys": dict(self.sample_payload_keys),
            "duplicate_unix": self.duplicate_unix,
            "timestamp_discontinuities": self.timestamp_discontinuities,
            "noncontiguous_gaps": self.noncontiguous_gaps,
            "invalid_payload_rows": self.invalid_payload_rows,
            "hydrated_v18": self.hydrated_v18,
            "sources": dict(self.sources),
            "source_contamination": self.source_contamination,
            "live_rr_sources": dict(self.live_rr_sources),
            "revision_tagged_rows": {
                str(k): v for k, v in sorted(self.revision_tagged_rows.items())
            },
            "revision_evidence_by_revision": {
                str(k): v for k, v in sorted(self.revision_evidence_by_revision.items())
            },
            "history_meta": self.history_meta,
        }


def _sample_layout(payload: bytes) -> tuple[str, dict | None]:
    try:
        obj = json.loads(payload)
    except (ValueError, UnicodeDecodeError):
        return "unparseable", None
    if not isinstance(obj, dict):
        return "non_object", None
    header = obj.get("header")
    if isinstance(header, dict) and "recordIndex" in header:
        return "json-header-revision-tagged", obj
    if "heartRate" in obj and "unix" in obj:
        return "json-flat", obj
    return "json-unknown", obj


def audit_archive(path: str | Path) -> PersistedAudit:
    """Read a retained SQLite history archive read-only and audit persistence."""
    import sqlite3

    path = Path(path)
    audit = PersistedAudit(archive_path=str(path))
    connection = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        tables = {
            row[0]
            for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")
        }
        if "history_meta" in tables:
            for key, value in connection.execute("SELECT key, value FROM history_meta"):
                audit.history_meta[str(key)] = str(value)

        if "history_sample" in tables:
            previous_unix: int | None = None
            layouts: Counter = Counter()
            for unix, payload in connection.execute(
                "SELECT unix, payload FROM history_sample ORDER BY unix"
            ):
                audit.sample_rows += 1
                layout, obj = _sample_layout(payload)
                layouts[layout] += 1
                if obj is not None:
                    for key in obj:
                        audit.sample_payload_keys[key] += 1
                    header = obj.get("header")
                    if isinstance(header, dict):
                        version = header.get("version")
                        if version is not None:
                            audit.revision_tagged_rows[version] += 1
                if layout in ("json-header-revision-tagged", "json-flat"):
                    audit.hydrated_v18 += 1
                else:
                    audit.invalid_payload_rows += 1
                if previous_unix is not None:
                    if unix == previous_unix:
                        audit.duplicate_unix += 1
                    elif unix < previous_unix:
                        audit.timestamp_discontinuities += 1
                    elif unix - previous_unix > 1:
                        audit.noncontiguous_gaps += unix - previous_unix - 1
                previous_unix = unix
            audit.sample_layout = layouts.most_common(1)[0][0] if layouts else "empty"

        if "live_rr_record" in tables:
            live_seconds: dict[int, set[str]] = {}
            live_transports = {"WHOOP Type-40", "Bluetooth 2A37"}
            for source_id, unix, payload in connection.execute(
                "SELECT source_id, unix, payload FROM live_rr_record"
            ):
                audit.live_rr_rows += 1
                try:
                    obj = json.loads(payload)
                except (ValueError, UnicodeDecodeError):
                    audit.invalid_payload_rows += 1
                    continue
                source = obj.get("source") if isinstance(obj, dict) else None
                if not source:
                    source = "legacy" if str(source_id).startswith("legacy:") else "unknown"
                audit.live_rr_sources[str(source)] += 1
                live_seconds.setdefault(int(unix), set()).add(source)
            audit.sources = Counter(audit.live_rr_sources)
            # True contamination: one beat second claimed by both a live
            # transport and a non-live/legacy source. Coexistence of the two
            # source families across *different* seconds is expected archive
            # composition and is not contamination.
            for sources in live_seconds.values():
                if sources & live_transports and sources - live_transports:
                    audit.source_contamination += 1

        if "revision_evidence" in tables:
            for revision, count in connection.execute(
                "SELECT revision, COUNT(*) FROM revision_evidence GROUP BY revision"
            ):
                audit.revision_evidence_by_revision[int(revision)] += count
    finally:
        connection.close()
    return audit


def audit_revision_coverage(
    chains: dict[int, RevisionChain],
    *,
    revisions: Iterable[int] | None = None,
) -> list[dict]:
    """One coverage row per registry revision, joined with observed chains."""
    wanted = sorted(revisions if revisions is not None else REGISTRY.keys())
    rows: list[dict] = []
    for revision in wanted:
        spec = REGISTRY[revision]
        chain = chains.get(revision)
        observed = chain is not None and chain.frames_crc_valid > 0
        rows.append(
            {
                "revision": revision,
                "label": spec.label,
                "family": spec.family,
                "evidence": spec.evidence,
                "support": spec.support,
                "scored": spec.is_scored,
                "implemented": spec.is_implemented,
                "observed_in_capture": observed,
                "hardware_evidence": spec.evidence == "observed_hardware" and observed,
                "stage_reached": chain.stage_reached() if chain else "none",
                "frames_decoded": chain.frames_decoded if chain else 0,
                "issues": chain.failures() if chain else [],
                "availability": list(spec.availability),
                "consumers": list(consumers_for(revision)),
                "notes": spec.notes,
            }
        )
    return rows


def verify_capture(
    path: str | Path,
    *,
    archive: str | Path | None = None,
) -> dict:
    """Full end-to-end audit of one capture (+ optional archive) file."""
    replay = CaptureReplay()
    replay.ingest_file(path)
    chains = verify_frames(replay.frames)
    persisted = audit_archive(archive) if archive is not None else None

    # Promote the v18 chain to persistence/hydration/consumer only when the
    # archive actually carries hydrated v18 rows for an observed v18 stream.
    if persisted is not None and 18 in chains and persisted.hydrated_v18 > 0:
        chains[18].mark(STAGE_PERSISTED)
        chains[18].mark(STAGE_HYDRATED)
        chains[18].mark(STAGE_CONSUMER)

    contamination: list[str] = []
    if persisted is not None and persisted.source_contamination:
        contamination.append(f"live_rr_non_live_sources={persisted.source_contamination}")

    return {
        "capture_path": str(path),
        "firmware": replay.firmware,
        "markers": [m.get("marker") for m in replay.markers],
        "chunks_by_characteristic": dict(replay.chunk_counts),
        "jsonl_explicit_frames": sorted(replay._jsonl_frame_paths),
        "reassembler_dropped_bytes": replay.dropped_bytes(),
        "reassembler_bad_frames": replay.bad_frames(),
        "corrupt_lines": replay.corrupt_lines,
        "bad_hex_lines": replay.bad_hex_lines,
        "revisions": audit_revision_coverage(chains),
        "chains": {str(k): v.to_dict() for k, v in sorted(chains.items())},
        "persisted": persisted.to_dict() if persisted else None,
        "source_contamination": contamination,
        "registry": registry_rows(),
    }


def render_markdown(report: dict) -> str:
    """Render a verification report without printing any raw biometric value."""
    lines: list[str] = []
    lines.append("# Sensor revision verification report")
    lines.append("")
    if report.get("firmware"):
        lines.append(f"- Firmware: `{report['firmware']}`")
    lines.append(f"- Capture: `{Path(report['capture_path']).name}`")
    lines.append(f"- Reassembly bad frames: `{report['reassembler_bad_frames']}`")
    lines.append(f"- Reassembler dropped bytes: `{report['reassembler_dropped_bytes']}`")
    lines.append("")
    lines.append("| Rev | Evidence | Support | Observed | Stage | Decoded | Issues |")
    lines.append("|---|---|---|---|---|---|---|")
    for row in report["revisions"]:
        observed = "yes" if row["observed_in_capture"] else "no"
        issues = ", ".join(row["issues"]) if row["issues"] else "clean"
        lines.append(
            f"| {row['revision']} | {row['evidence']} | {row['support']} | {observed} "
            f"| {row['stage_reached']} | {row['frames_decoded']} | {issues} |"
        )
    persisted = report.get("persisted")
    if persisted:
        lines.append("")
        lines.append("## Persistence / hydration")
        lines.append(f"- Rows: `{persisted['sample_rows']}`")
        lines.append(f"- Layout: `{persisted['sample_layout']}`")
        lines.append(f"- Hydrated v18 rows: `{persisted['hydrated_v18']}`")
        lines.append(f"- Duplicate unix: `{persisted['duplicate_unix']}`")
        lines.append(f"- Timestamp discontinuities: `{persisted['timestamp_discontinuities']}`")
        lines.append(f"- Non-contiguous gap seconds: `{persisted['noncontiguous_gaps']}`")
        lines.append(f"- Invalid payload rows: `{persisted['invalid_payload_rows']}`")
        lines.append(f"- Live-RR sources: `{json.dumps(persisted['live_rr_sources'])}`")
        lines.append(
            f"- Source contamination: `{persisted['source_contamination']}`"
        )
        if persisted["revision_evidence_by_revision"]:
            lines.append(
                f"- Raw revision evidence: `{json.dumps(persisted['revision_evidence_by_revision'])}`"
            )
    if report.get("source_contamination"):
        lines.append("")
        lines.append("## Cross-source contamination")
        for item in report["source_contamination"]:
            lines.append(f"- `{item}`")
    return "\n".join(lines) + "\n"


__all__ = [
    "CaptureReplay",
    "CapturedFrame",
    "PersistedAudit",
    "RevisionChain",
    "STAGES",
    "audit_archive",
    "audit_revision_coverage",
    "classify_frame",
    "registry_rows",
    "render_markdown",
    "resolve",
    "verify_capture",
    "verify_frames",
]
