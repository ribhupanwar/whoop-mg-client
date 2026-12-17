"""Independent local verification and replay for WHOOP Gen5 record revisions.

The harness audits retained captures and SQLite archives through:

    received -> CRC validated -> identified -> decoded -> persisted -> hydrated
             -> production/diagnostic consumer

It uses the production framing and record decoders. It does not invent layouts,
promote synthetic fixtures to hardware evidence, or treat an unrelated archive
row as proof that a captured record survived. Reports contain counts and
availability flags, not raw physiological measurements or device identifiers.
"""

from __future__ import annotations

import base64
import binascii
import hashlib
import json
import math
import sqlite3
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Iterator

from .accuracy.v18_oxygen_writer import classify_v18_oxygen_writer, v18_oxygen_writer_flags
from .framing import GEN5_PROFILE, FrameReassembler, pad_inner
from .raw_pipeline_diagnostics import RawPipelineAudit, short_characteristic_name
from .records import (
    RecordHeader,
    V18Sample,
    V20DrainQuality,
)
from .revision_registry import (
    ARCHIVE_REVISIONS,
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


def _digest(payload: bytes) -> bytes:
    return hashlib.blake2b(payload, digest_size=16).digest()


def _u16(payload: bytes, offset: int) -> int:
    return int.from_bytes(payload[offset : offset + 2], "little")


def _u32(payload: bytes, offset: int) -> int:
    return int.from_bytes(payload[offset : offset + 4], "little")


def _raw_identity(inner: bytes) -> tuple[int, int, int, int, bytes] | None:
    """Return the exact identity used by ``revision_evidence``.

    Tuple order is revision, epoch, subsecond, sequence, payload digest.
    Mirrors HistoryDatabase.validateRevisionFrame transport support (0x2B for
    live R16/R17/V21 and 0x2F for historical revisions in ARCHIVE_REVISIONS).
    """
    if len(inner) < 13 or inner[0] not in (0x2B, 0x2F) or inner[1] not in ARCHIVE_REVISIONS:
        return None
    if inner[0] == 0x2B and inner[1] not in (16, 17, 21):
        return None
    return (inner[1], _u32(inner, 7), _u16(inner, 11), _u32(inner, 3), _digest(inner))


def _header_identity(inner: bytes) -> tuple[int, int, int, int, int] | None:
    """Return packet type, revision, epoch, subsecond and sequence.

    The packet type is part of the identity because the same sensor record is
    delivered on two different transports: live Type-43 (0x2B) and historical
    Type-47 (0x2F). On retained WHOOP 5.0 data the two copies of a V21 buffer
    are byte-identical apart from offset 0, so omitting the packet type reports
    1,763 false ``conflicting_frame_identities`` findings for revision 21 and
    hides genuine same-transport conflicts among the noise.
    """
    if len(inner) < 13 or inner[0] not in (0x2B, 0x2F):
        return None
    return (inner[0], inner[1], _u32(inner, 7), _u16(inner, 11), _u32(inner, 3))


@dataclass(frozen=True)
class CapturedFrame:
    """One inner frame and its integrity provenance.

    ``source`` describes the capture encoding, not the sensor or device.
    ``crc_validated`` is true when a CRC assertion exists (reassembly passed
    or explicit capture CRC OK). ``crc_verified`` is true only after raw-wire
    CRC was independently verified via frame reassembly.
    ``synthetic`` fixtures exercise decoders but never become hardware evidence.
    ``wire_direction`` is observed only from a CRC-verified Gen5 envelope;
    explicit inner-only rows have no direction evidence.
    """

    characteristic: str
    inner: bytes
    source: str = "capture"
    synthetic: bool = False
    crc_validated: bool = True
    crc_verified: bool = True
    wire_direction: str | None = None


@dataclass(frozen=True)
class DecodedFrame:
    frame: CapturedFrame
    revision: int
    record: object


@dataclass
class RevisionChain:
    revision: int
    label: str
    frames_received: int = 0
    frames_crc_valid: int = 0
    frames_crc_verified: int = 0
    frames_identified: int = 0
    frames_decoded: int = 0
    frames_persisted: int = 0
    frames_hydrated: int = 0
    frames_consumed: int = 0
    synthetic_frames: int = 0
    crc_rejected: int = 0
    unsupported_frames: int = 0
    decode_failures: int = 0
    duplicate_frames: int = 0
    timestamp_discontinuities: int = 0
    timestamp_gap_events: int = 0
    timestamp_gap_seconds: int = 0
    missing_fields: Counter = field(default_factory=Counter)
    empty_signals: Counter = field(default_factory=Counter)
    sensor_samples: Counter = field(default_factory=Counter)
    consumer_errors: Counter = field(default_factory=Counter)
    consumer_results: dict = field(default_factory=dict)
    consumer_kind: str = "none"
    native_consumer_executed: bool = False
    archive_checked: bool = False
    ordered_unix: list[int] = field(default_factory=list)
    observed_unix: set[int] = field(default_factory=set)
    _digests: set[bytes] = field(default_factory=set, repr=False)
    _identities: dict[tuple[int, int, int, int, int], set[bytes]] = field(
        default_factory=lambda: defaultdict(set), repr=False
    )
    _timestamp_counts: Counter = field(default_factory=Counter, repr=False)
    _last_time: float | None = field(default=None, repr=False)

    def mark(self, stage: str) -> None:
        attribute = {
            STAGE_RECEIVED: "frames_received",
            STAGE_CRC: "frames_crc_valid",
            STAGE_IDENTIFIED: "frames_identified",
            STAGE_DECODED: "frames_decoded",
            STAGE_PERSISTED: "frames_persisted",
            STAGE_HYDRATED: "frames_hydrated",
            STAGE_CONSUMER: "frames_consumed",
        }[stage]
        setattr(self, attribute, getattr(self, attribute) + 1)

    def note_crc_verified(self) -> None:
        self.frames_crc_verified += 1

    def note_validated(self, inner: bytes) -> None:
        digest = _digest(inner)
        if digest in self._digests:
            self.duplicate_frames += 1
        else:
            self._digests.add(digest)
        identity = _header_identity(inner)
        if identity is not None:
            self._identities[identity].add(digest)

    @property
    def conflicting_frames(self) -> int:
        """Same revision/time/sequence identity carrying different bytes."""
        return sum(len(digests) - 1 for digests in self._identities.values() if len(digests) > 1)

    @property
    def duplicate_timestamps(self) -> int:
        """Repeated seconds in the 1 Hz V18/V26 streams.

        V20/V21 legitimately carry several buffers per second and therefore do
        not contribute to this counter.
        """
        return sum(count - 1 for count in self._timestamp_counts.values() if count > 1)

    @property
    def discarded_validated_records(self) -> int:
        if not self.archive_checked:
            return 0
        return max(0, self.frames_decoded - self.frames_persisted)

    def note_decoded(self, decoded: object, inner: bytes) -> None:
        unix = _decoded_unix(decoded)
        if unix is not None:
            self.observed_unix.add(unix)
            if self.revision in (18, 26):
                self._timestamp_counts[unix] += 1
            subsec = _u16(inner, 11) if len(inner) >= 13 else 0
            current = unix + subsec / 32768.0
            if self._last_time is not None:
                if current < self._last_time:
                    self.timestamp_discontinuities += 1
                elif self.revision in (18, 26):
                    gap = int(current - self._last_time)
                    if gap > 1:
                        self.timestamp_gap_events += 1
                        self.timestamp_gap_seconds += gap - 1
            self._last_time = current
            self.ordered_unix.append(unix)
            if not MIN_PLAUSIBLE_UNIX <= unix <= MAX_PLAUSIBLE_UNIX:
                self.missing_fields["plausible_unix"] += 1
        if len(inner) >= 13 and _u16(inner, 11) >= 32768:
            self.missing_fields["valid_subsec_q15"] += 1
        _audit_sensor_availability(self, decoded)

    def merge(self, other: "RevisionChain") -> None:
        """Merge independent capture chains without inventing inter-file gaps."""
        for digest in other._digests:
            if digest in self._digests:
                self.duplicate_frames += 1
            else:
                self._digests.add(digest)
        for identity, digests in other._identities.items():
            self._identities[identity].update(digests)
        for name in (
            "frames_received",
            "frames_crc_valid",
            "frames_crc_verified",
            "frames_identified",
            "frames_decoded",
            "frames_persisted",
            "frames_hydrated",
            "frames_consumed",
            "synthetic_frames",
            "crc_rejected",
            "unsupported_frames",
            "decode_failures",
            "timestamp_discontinuities",
            "timestamp_gap_events",
            "timestamp_gap_seconds",
        ):
            setattr(self, name, getattr(self, name) + getattr(other, name))
        for counter_name in (
            "missing_fields",
            "empty_signals",
            "sensor_samples",
            "consumer_errors",
        ):
            getattr(self, counter_name).update(getattr(other, counter_name))
        self._timestamp_counts.update(other._timestamp_counts)
        self.observed_unix.update(other.observed_unix)
        self.ordered_unix.extend(other.ordered_unix)
        self.archive_checked = self.archive_checked or other.archive_checked
        self.native_consumer_executed = self.native_consumer_executed or other.native_consumer_executed
        if self.consumer_kind == "none":
            self.consumer_kind = other.consumer_kind
        for key, value in other.consumer_results.items():
            if key.endswith("_frames") or key.endswith("_beats") or key.endswith("_calls"):
                self.consumer_results[key] = self.consumer_results.get(key, 0) + value
            else:
                self.consumer_results[key] = self.consumer_results.get(key, False) or value

    def stage_reached(self) -> str:
        for stage in reversed(STAGES):
            attribute = {
                STAGE_RECEIVED: "frames_received",
                STAGE_CRC: "frames_crc_valid",
                STAGE_IDENTIFIED: "frames_identified",
                STAGE_DECODED: "frames_decoded",
                STAGE_PERSISTED: "frames_persisted",
                STAGE_HYDRATED: "frames_hydrated",
                STAGE_CONSUMER: "frames_consumed",
            }[stage]
            if getattr(self, attribute) > 0:
                return stage
        return "none"

    def failures(self) -> list[str]:
        spec = spec_for(self.revision)
        issues: list[str] = []
        if self.frames_crc_valid and not self.frames_identified:
            issues.append("crc_valid_frames_not_identified")
        if self.frames_identified and not self.frames_decoded and spec and spec.is_implemented:
            issues.append("identified_frames_failed_decode")
        if self.decode_failures:
            issues.append(f"decode_failures={self.decode_failures}")
        if self.discarded_validated_records:
            issues.append(f"decoded_records_not_in_archive={self.discarded_validated_records}")
        if self.frames_persisted > self.frames_hydrated:
            issues.append(f"persisted_not_hydrated={self.frames_persisted - self.frames_hydrated}")
        if self.duplicate_frames:
            issues.append(f"duplicate_frames={self.duplicate_frames}")
        if self.duplicate_timestamps:
            issues.append(f"duplicate_timestamps={self.duplicate_timestamps}")
        if self.conflicting_frames:
            issues.append(f"conflicting_frame_identities={self.conflicting_frames}")
        if self.timestamp_discontinuities:
            issues.append(f"timestamp_discontinuities={self.timestamp_discontinuities}")
        if self.timestamp_gap_events:
            issues.append(
                f"timestamp_gaps={self.timestamp_gap_events},seconds={self.timestamp_gap_seconds}"
            )
        if sum(self.missing_fields.values()):
            issues.append("missing_fields=" + ",".join(sorted(self.missing_fields)))
        if self.unsupported_frames:
            issues.append(f"unsupported_or_unexpected_frames={self.unsupported_frames}")
        if self.consumer_errors:
            issues.append("consumer_errors=" + ",".join(sorted(self.consumer_errors)))
        return issues

    def to_dict(self) -> dict:
        return {
            "revision": self.revision,
            "label": self.label,
            "stage_reached": self.stage_reached(),
            "frames_received": self.frames_received,
            "frames_crc_valid": self.frames_crc_valid,
            "frames_crc_verified": self.frames_crc_verified,
            "frames_identified": self.frames_identified,
            "frames_decoded": self.frames_decoded,
            "frames_persisted": self.frames_persisted,
            "frames_hydrated": self.frames_hydrated,
            "frames_consumed": self.frames_consumed,
            "synthetic_frames": self.synthetic_frames,
            "crc_rejected": self.crc_rejected,
            "unsupported_frames": self.unsupported_frames,
            "decode_failures": self.decode_failures,
            "duplicate_frames": self.duplicate_frames,
            "duplicate_timestamps": self.duplicate_timestamps,
            "conflicting_frames": self.conflicting_frames,
            "timestamp_discontinuities": self.timestamp_discontinuities,
            "timestamp_gap_events": self.timestamp_gap_events,
            "timestamp_gap_seconds": self.timestamp_gap_seconds,
            "discarded_validated_records": self.discarded_validated_records,
            "archive_checked": self.archive_checked,
            "missing_field_counts": dict(self.missing_fields),
            "empty_signal_counts": dict(self.empty_signals),
            "observed_sensor_samples": dict(self.sensor_samples),
            "consumer_kind": self.consumer_kind,
            "native_consumer_executed": self.native_consumer_executed,
            "consumer_errors": dict(self.consumer_errors),
            "consumer_results": self.consumer_results,
            "issues": self.failures(),
        }


def _decoded_unix(decoded: object) -> int | None:
    header = getattr(decoded, "header", None)
    if header is not None and getattr(header, "unix", None) is not None:
        return int(header.unix)
    unix = getattr(decoded, "unix", None)
    return int(unix) if unix is not None else None


def _audit_sensor_availability(chain: RevisionChain, decoded: object) -> None:
    """Count real decoded samples; never equate a layout label with a signal."""
    revision = chain.revision
    if isinstance(decoded, V18Sample):
        if decoded.heart_rate > 0:
            chain.sensor_samples["optical_summary_records"] += 1
        if decoded.rr_intervals_ms:
            chain.sensor_samples["rr_intervals"] += len(decoded.rr_intervals_ms)
        else:
            chain.empty_signals["rr_intervals"] += 1
        if decoded.dynamic_accel_g is not None or decoded.gravity_g is not None:
            chain.sensor_samples["motion_summary_records"] += 1
        if decoded.native_resp_rate_rpm is not None:
            chain.sensor_samples["native_respiratory_rate_values"] += 1
        if decoded.spo2_candidate_pct is not None:
            chain.sensor_samples["spo2_candidates_unvalidated"] += 1
        # Occurrence counts, including replay; not native unique-second counts.
        writer_kind = classify_v18_oxygen_writer(decoded.spo2_candidate_raw)
        chain.sensor_samples[f"r18_oxygen_writer_occurrences_{writer_kind}"] += 1
        for flag in v18_oxygen_writer_flags(decoded.spo2_candidate_raw):
            chain.sensor_samples[f"r18_oxygen_writer_occurrences_{flag}"] += 1
        return
    if revision == 16:
        samples = getattr(decoded, "samples", ())
        chain.sensor_samples["ecg_raw_codes"] += len(samples)
        chain.sensor_samples["ecg_nonzero_codes"] += sum(
            getattr(sample, "code", 0) != 0 for sample in samples
        )
        chain.sensor_samples["ecg_lead_i_samples"] += len(getattr(decoded, "lead_i", ()))
        chain.sensor_samples["ecg_lead_q_samples"] += len(getattr(decoded, "lead_q", ()))
        if not samples:
            chain.empty_signals["ecg_samples"] += 1
        return
    if revision == 17:
        samples = getattr(decoded, "samples", ())
        if samples:
            chain.sensor_samples["ecg_filtered_samples"] += len(samples)
            chain.sensor_samples["ecg_nonzero_samples"] += sum(sample != 0 for sample in samples)
        if not samples:
            chain.empty_signals["ecg_samples"] += 1
        elif not any(samples):
            chain.empty_signals["flatline_ecg_frames"] += 1
        return
    if revision == 20:
        for block in getattr(decoded, "blocks", ()):
            for detector in (block.detector_a, block.detector_b):
                chain.sensor_samples["optical_adc_samples"] += sum(
                    sample is not None for sample in detector.samples
                )
        return
    if revision == 21:
        chain.sensor_samples["accelerometer_samples"] += len(getattr(decoded, "accel_g", ()))
        chain.sensor_samples["gyroscope_samples"] += len(getattr(decoded, "gyro_dps", ()))
        return
    if revision == 22:
        queued = getattr(decoded, "queued_optical", None)
        if queued is not None:
            chain.sensor_samples["optical_delta_samples"] += len(queued.sample_bits)
        tagged = getattr(decoded, "tagged_fields", None)
        if tagged is not None:
            for window in getattr(tagged, "windows", ()):
                chain.sensor_samples["optical_delta_samples"] += len(window.approximate_codes)
            axes = getattr(tagged, "acceleration_axes_g", None)
            if axes is not None:
                chain.sensor_samples["accelerometer_samples"] += len(axes[0]) if axes else 0
        return
    if revision == 26:
        chain.sensor_samples["optical_adc_samples"] += len(getattr(decoded, "samples", ()))
        if getattr(decoded, "dynamic_accel_g", None) is not None:
            chain.sensor_samples["motion_summary_records"] += 1


class CaptureReplay:
    """Read both retained JSONL formats without counting mirror records twice.

    Supported inputs:
    * ``{"uuid": ..., "chunk": <hex>}`` plus optional ``{"frame": {...}}``
    * ``{"event": "notify", "hex": <hex>}`` plus optional
      ``{"event": "frame", "crc_ok": true, "inner_hex": <hex>}``

    The ECG probes use the second format. A frame logged after a notification is
    a persistence mirror of that notification, not another sensor observation.
    Explicit frames without a matching notification are retained, which avoids
    dropping event-only records when a capture mixes formats.
    """

    def __init__(self) -> None:
        self._reassemblers: dict[str, FrameReassembler] = {}
        self._frames: list[CapturedFrame] = []
        self._mirror_pending: dict[str, list[bytes]] = defaultdict(list)
        self.chunk_counts: Counter = Counter()
        self.source_counts: Counter = Counter()
        self.bad_hex_lines = 0
        self.corrupt_lines = 0
        self.crc_rejected_frames = 0
        self.mirrored_frames = 0
        self.abandoned_partial_bytes = 0
        self.abandoned_partial_by_reason: Counter = Counter()
        self._retired_dropped_bytes = 0
        self._retired_bad_frames = 0
        self.markers: list[dict] = []
        self.firmware: str | None = None

    @property
    def frames(self) -> list[CapturedFrame]:
        return self._frames

    def _retire_transport(self, reason: str, characteristic: str | None = None) -> None:
        # An unreadable chunk or capture/session boundary cannot complete a
        # preceding fragment. Keep historical counters, but never splice it.
        keys = list(self._reassemblers) if characteristic is None else [characteristic]
        for key in keys:
            reader = self._reassemblers.pop(key, None)
            if reader is not None:
                self._retired_dropped_bytes += reader.dropped_bytes
                self._retired_bad_frames += reader.bad_frames
                if reader.pending:
                    self.abandoned_partial_bytes += reader.pending
                    self.abandoned_partial_by_reason[reason] += reader.pending
        if characteristic is None:
            self._mirror_pending.clear()
        else:
            self._mirror_pending.pop(characteristic, None)

    def _feed_transport(self, characteristic: str, raw: bytes, source: str) -> None:
        self.chunk_counts[characteristic] += 1
        if characteristic == "fd4b0007_memfault":
            return
        reassembler = self._reassemblers.setdefault(characteristic, FrameReassembler(GEN5_PROFILE))
        for frame in reassembler.feed_with_metadata(raw):
            self._frames.append(CapturedFrame(characteristic, frame.inner, source=source,
                                              crc_verified=True, wire_direction=frame.wire_direction))
            self._mirror_pending[characteristic].append(frame.inner)
            self.source_counts[source] += 1

    def _feed_explicit(
        self,
        characteristic: str,
        inner: bytes,
        *,
        source: str,
        crc_validated: bool,
        crc_verified: bool = True,
    ) -> None:
        if not crc_validated:
            self.crc_rejected_frames += 1
            self._frames.append(
                CapturedFrame(characteristic, inner, source=source, crc_validated=False, crc_verified=False)
            )
            self.source_counts[source] += 1
            return
        pending = self._mirror_pending[characteristic]
        padded = pad_inner(inner)
        try:
            index = next(
                index for index, candidate in enumerate(pending)
                if candidate == inner or candidate == padded
            )
        except StopIteration:
            self._frames.append(CapturedFrame(characteristic, inner, source=source, crc_verified=crc_verified))
            self.source_counts[source] += 1
        else:
            del pending[index]
            self.mirrored_frames += 1

    @staticmethod
    def _hex(value: object) -> bytes | None:
        if isinstance(value, bytes):
            return value
        try:
            return bytes.fromhex(str(value))
        except (ValueError, TypeError):
            return None

    def ingest_lines(self, lines: Iterable[str]) -> None:
        for raw_line in lines:
            line = raw_line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except json.JSONDecodeError:
                self.corrupt_lines += 1
                self._retire_transport("corrupt_json")
                continue
            if isinstance(obj, dict):
                self.ingest_record(obj)
            else:
                self.corrupt_lines += 1
                self._retire_transport("invalid_json_object")

    def ingest_record(self, obj: dict) -> None:
        if "marker" in obj:
            if obj.get("marker") in ("session_start", "session_end"):
                self._retire_transport("session_boundary")
            self.markers.append(obj)
            if self.firmware is None and obj.get("firmware"):
                self.firmware = str(obj["firmware"])
            return
        if "chunk" in obj:
            uuid = str(obj.get("uuid") or "")
            characteristic = short_characteristic_name(uuid)
            raw = self._hex(obj.get("chunk"))
            if raw is None:
                self.bad_hex_lines += 1
                self._retire_transport("bad_chunk_hex", characteristic if uuid else None)
                return
            self._feed_transport(characteristic, raw, "chunk")
            return
        if obj.get("event") == "notify" and "hex" in obj:
            uuid = str(obj.get("uuid") or "")
            characteristic = short_characteristic_name(uuid)
            raw = self._hex(obj.get("hex"))
            if raw is None:
                self.bad_hex_lines += 1
                self._retire_transport("bad_chunk_hex", characteristic if uuid else None)
                return
            self._feed_transport(characteristic, raw, "event_notify")
            return
        if isinstance(obj.get("frame"), dict):
            frame = obj["frame"]
            inner = self._hex(frame.get("inner"))
            if inner is None:
                self.bad_hex_lines += 1
                return
            characteristic = short_characteristic_name(str(frame.get("uuid", "")))
            self._feed_explicit(characteristic, inner, source="jsonl_frame", crc_validated=True, crc_verified=False)
            return
        if obj.get("event") == "frame" and "inner_hex" in obj:
            inner = self._hex(obj.get("inner_hex"))
            if inner is None:
                self.bad_hex_lines += 1
                return
            characteristic = short_characteristic_name(str(obj.get("uuid", "")))
            self._feed_explicit(
                characteristic,
                inner,
                source="event_frame_crc" if obj.get("crc_ok") is True else "event_frame_crc_failed",
                crc_validated=obj.get("crc_ok") is True,
                crc_verified=False,
            )

    def ingest_file(self, path: str | Path) -> None:
        self._retire_transport("capture_boundary")
        try:
            if Path(path).suffix.lower() == ".strapcap":
                from tools.capture_reader import read_capture
                for obj in read_capture(path):
                    if "chunk" in obj:
                        self._mirror_pending.clear()
                    self.ingest_record(obj)
                return
            with open(path, "r", encoding="utf-8", errors="replace") as handle:
                self.ingest_lines(handle)
        finally:
            self._retire_transport("capture_end")

    def dropped_bytes(self) -> int:
        return self._retired_dropped_bytes + sum(
            reassembler.dropped_bytes for reassembler in self._reassemblers.values())

    def bad_frames(self) -> int:
        return self._retired_bad_frames + sum(
            reassembler.bad_frames for reassembler in self._reassemblers.values())


def iter_frames(frames: Iterable[CapturedFrame]) -> Iterator[CapturedFrame]:
    yield from frames


def classify_frame(inner: bytes) -> tuple[int | None, RevisionSpec | None, str | None]:
    """Return revision, registry spec and structural rejection for one inner.

    Type-40 live HR is not a historical revision stream. Its revision byte is
    considered only for the narrowly documented 1932-byte R10 candidate.
    """
    if not inner:
        return None, None, "empty_inner"
    packet_type = inner[0]
    if len(inner) < 2:
        return None, None, "truncated_revision_byte"
    revision = inner[1]
    if packet_type == 0x28 and not (revision == 10 and len(inner) == 1932):
        return None, None, "type40_not_revision_bearing"
    if packet_type not in (0x28, 0x2B, 0x2F):
        return None, None, f"packet_type_0x{packet_type:02X}_not_revision_bearing"
    spec = spec_for(revision)
    if spec is None:
        return revision, None, f"revision_{revision}_unregistered"
    if spec.parent_revision is not None:
        return revision, spec, f"revision_{revision}_is_nested_not_top_level"
    if packet_type not in spec.transport_packet_types:
        return revision, spec, f"packet_type_0x{packet_type:02X}_unexpected_for_revision_{revision}"
    return revision, spec, None


def decode_frames(
    frames: Iterable[CapturedFrame],
    *,
    registry: dict[int, RevisionSpec] | None = None,
) -> tuple[dict[int, RevisionChain], list[DecodedFrame]]:
    registry = registry or REGISTRY
    chains: dict[int, RevisionChain] = {}
    decoded_frames: list[DecodedFrame] = []
    for frame in frames:
        revision, spec, rejection = classify_frame(frame.inner)
        if revision is None:
            continue
        chain = chains.get(revision)
        if chain is None:
            chain = RevisionChain(revision, spec.label if spec else f"revision {revision}")
            chains[revision] = chain
        chain.mark(STAGE_RECEIVED)
        if frame.synthetic:
            chain.synthetic_frames += 1
        elif not frame.crc_validated:
            chain.crc_rejected += 1
            continue
        else:
            chain.mark(STAGE_CRC)
            chain.note_validated(frame.inner)
            if frame.crc_verified:
                chain.note_crc_verified()
        if rejection is not None or spec is None:
            chain.unsupported_frames += 1
            continue
        chain.mark(STAGE_IDENTIFIED)
        if spec.decode is None:
            chain.unsupported_frames += 1
            continue
        try:
            decoded = spec.decode(frame.inner)
        except Exception:  # a decoder crash is evidence, not a replay stop
            chain.decode_failures += 1
            continue
        if decoded is None:
            chain.decode_failures += 1
            continue
        chain.mark(STAGE_DECODED)
        chain.note_decoded(decoded, frame.inner)
        decoded_frames.append(DecodedFrame(frame, revision, decoded))
    return chains, decoded_frames


def verify_frames(
    frames: Iterable[CapturedFrame],
    *,
    registry: dict[int, RevisionSpec] | None = None,
) -> dict[int, RevisionChain]:
    """Compatibility wrapper returning only the per-revision stage chains."""
    return decode_frames(frames, registry=registry)[0]


def _required_int(obj: dict, key: str) -> int | None:
    value = obj.get(key)
    return value if type(value) is int else None


def _optional_number(obj: dict, key: str) -> float | int | None:
    value = obj.get(key)
    if type(value) not in (int, float) or not math.isfinite(value):
        return None
    return value


def _v18_identity(obj: object, row_unix: int) -> tuple[int, int] | None:
    if not isinstance(obj, dict) or not isinstance(obj.get("header"), dict):
        return None
    header = obj["header"]
    if header.get("version") != 18:
        return None
    record_index = _required_int(header, "recordIndex")
    unix = _required_int(header, "unix")
    if record_index is None or unix is None or unix != row_unix:
        return None
    return record_index, unix


def _hydrate_v18_auxiliary(raw: object) -> tuple[int, ...] | None:
    """Restore the exact 12-byte Swift V18AuxiliaryDiagnostics Data encoding.

    JSONEncoder stores Data as base64. Older archives may omit the field.
    Malformed or future layouts must stay unavailable, not become zero-filled
    or guessed sensor values. This diagnostic field never gates hydration of
    the rest of an otherwise valid V18 sample.
    """
    # Twelve bytes have exactly sixteen base64 characters, with no padding.
    if not isinstance(raw, str) or len(raw) != 16:
        return None
    try:
        data = base64.b64decode(raw, validate=True)
    except (ValueError, binascii.Error):
        return None
    return tuple(data) if len(data) == 12 else None


def hydrate_v18_payload(obj: object, row_unix: int) -> V18Sample | None:
    """Hydrate the Swift ``V18Sample`` JSON shape into the Python production type."""
    identity = _v18_identity(obj, row_unix)
    if identity is None or not isinstance(obj, dict):
        return None
    header_obj = obj["header"]
    required = [_required_int(header_obj, key) for key in ("flags", "recordIndex", "unix", "subsecQ15")]
    heart_rate = _required_int(obj, "heartRate")
    if any(value is None for value in required) or heart_rate is None:
        return None
    rr = obj.get("rrIntervalsMS", [])
    if not isinstance(rr, list) or any(type(value) is not int for value in rr):
        return None
    header = RecordHeader(
        version=18,
        flags=required[0],
        record_index=required[1],
        unix=required[2],
        subsec_q15=required[3],
    )
    gravity_values = [_optional_number(obj, key) for key in ("gravityXG", "gravityYG", "gravityZG")]
    gravity = tuple(gravity_values) if all(value is not None for value in gravity_values) else None
    return V18Sample(
        header=header,
        heart_rate=heart_rate,
        rr_intervals_ms=list(rr),
        rr_padding_valid=obj.get("rrPaddingValid", True) is True,
        dynamic_accel_g=_optional_number(obj, "dynamicAccelG"),
        gravity_g=gravity,
        step_motion_counter=_required_int(obj, "stepCounter"),
        step_cadence=_required_int(obj, "stepCadence"),
        activity_class=_required_int(obj, "activityClass"),
        skin_temp_c=_optional_number(obj, "skinTempC"),
        temp_aux1_c=_optional_number(obj, "tempAux1C"),
        temp_aux2_c=_optional_number(obj, "tempAux2C"),
        sleep_state_byte=_required_int(obj, "sleepStateByte"),
        sleep_state=_required_int(obj, "sleepState"),
        cardiac_flags=_required_int(obj, "cardiacFlags"),
        hr_quality_flags=_required_int(obj, "hrQualityFlags"),
        spo2_candidate_raw=_required_int(obj, "spo2CandidateRaw"),
        spo2_candidate_pct=_required_int(obj, "spo2CandidatePct"),
        spo2_candidate_status=obj.get("spo2CandidateKind"),
        signal_quality_log_variance=_optional_number(obj, "signalQualityLogVariance"),
        psnr_b=_required_int(obj, "psnrB"),
        psnr_a=_required_int(obj, "psnrA"),
        native_resp_rate_rpm=_required_int(obj, "nativeRespRateRPM"),
        heart_rate_alt=_required_int(obj, "heartRateAlt"),
        status_word=_required_int(obj, "statusWord"),
        status_word_1=_required_int(obj, "statusWord1"),
        status_word_2=_required_int(obj, "statusWord2"),
        auxiliary_diagnostic_bytes=_hydrate_v18_auxiliary(obj.get("auxiliaryDiagnostics")),
    )


@dataclass
class PersistedAudit:
    archive_path: str
    sample_rows: int = 0
    live_rr_rows: int = 0
    history_meta: dict[str, str] = field(default_factory=dict)
    sample_layout: str = "unknown"
    sample_payload_keys: Counter = field(default_factory=Counter)
    duplicate_unix: int = 0
    timestamp_discontinuities: int = 0
    noncontiguous_gaps: int = 0
    payload_unix_mismatches: int = 0
    invalid_payload_rows: int = 0
    hydrated_v18: int = 0
    v18_auxiliary_present: int = 0
    v18_auxiliary_absent: int = 0
    v18_auxiliary_invalid: int = 0
    sources: Counter = field(default_factory=Counter)
    source_contamination: int = 0
    live_rr_sources: Counter = field(default_factory=Counter)
    revision_tagged_rows: Counter = field(default_factory=Counter)
    revision_evidence_by_revision: Counter = field(default_factory=Counter)
    invalid_revision_rows: int = 0
    revision_identity_conflicts: int = 0
    cross_source_revision_conflicts: int = 0
    matched_v18_keys: set[tuple[int, int]] = field(default_factory=set)
    matched_revision_keys: set[tuple[int, int, int, int, bytes]] = field(default_factory=set)
    matched_revisions: Counter = field(default_factory=Counter)
    v18_samples: dict[tuple[int, int], V18Sample] = field(default_factory=dict)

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
            "payload_unix_mismatches": self.payload_unix_mismatches,
            "invalid_payload_rows": self.invalid_payload_rows,
            "hydrated_v18": self.hydrated_v18,
            "v18_auxiliary_present": self.v18_auxiliary_present,
            "v18_auxiliary_absent": self.v18_auxiliary_absent,
            "v18_auxiliary_invalid": self.v18_auxiliary_invalid,
            "sources": dict(self.sources),
            "source_contamination": self.source_contamination,
            "live_rr_sources": dict(self.live_rr_sources),
            "revision_tagged_rows": {str(key): value for key, value in sorted(self.revision_tagged_rows.items())},
            "revision_evidence_by_revision": {
                str(key): value for key, value in sorted(self.revision_evidence_by_revision.items())
            },
            "invalid_revision_rows": self.invalid_revision_rows,
            "revision_identity_conflicts": self.revision_identity_conflicts,
            "cross_source_revision_conflicts": self.cross_source_revision_conflicts,
            "matched_v18_rows": len(self.matched_v18_keys),
            "matched_revision_rows": dict(self.matched_revisions),
            "history_meta_keys": sorted(self.history_meta),
        }


def _sample_layout(payload: bytes) -> tuple[str, dict | None]:
    try:
        obj = json.loads(payload)
    except (ValueError, UnicodeDecodeError):
        return "unparseable", None
    if not isinstance(obj, dict):
        return "non_object", None
    if isinstance(obj.get("header"), dict) and "recordIndex" in obj["header"]:
        return "json-header-revision-tagged", obj
    if "heartRate" in obj and "unix" in obj:
        return "json-flat", obj
    return "json-unknown", obj


def wanted_archive_identities(
    decoded_frames: Iterable[DecodedFrame],
) -> tuple[set[tuple[int, int]], set[tuple[int, int, int, int, bytes]]]:
    v18_keys: set[tuple[int, int]] = set()
    raw_keys: set[tuple[int, int, int, int, bytes]] = set()
    for item in decoded_frames:
        if item.revision == 18 and isinstance(item.record, V18Sample):
            v18_keys.add((item.record.header.record_index, item.record.unix))
        identity = _raw_identity(item.frame.inner)
        if identity is not None:
            raw_keys.add(identity)
    return v18_keys, raw_keys


def audit_archive(
    path: str | Path,
    *,
    wanted_v18: set[tuple[int, int]] | None = None,
    wanted_raw: set[tuple[int, int, int, int, bytes]] | None = None,
) -> PersistedAudit:
    """Audit a SQLite archive read-only and match exact requested identities."""
    path = Path(path)
    wanted_v18 = wanted_v18 or set()
    wanted_raw = wanted_raw or set()
    audit = PersistedAudit(archive_path=str(path))
    connection = sqlite3.connect(f"{path.resolve().as_uri()}?mode=ro", uri=True)
    try:
        tables = {row[0] for row in connection.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "history_meta" in tables:
            for key, value in connection.execute("SELECT key, value FROM history_meta"):
                audit.history_meta[str(key)] = str(value)
        if "history_sample" in tables:
            previous_unix: int | None = None
            layouts: Counter = Counter()
            for row_unix, payload in connection.execute("SELECT unix, payload FROM history_sample ORDER BY unix"):
                audit.sample_rows += 1
                layout, obj = _sample_layout(payload)
                layouts[layout] += 1
                if obj is not None:
                    for key in obj:
                        audit.sample_payload_keys[key] += 1
                sample = hydrate_v18_payload(obj, int(row_unix))
                if sample is None:
                    audit.invalid_payload_rows += 1
                    if obj is not None and isinstance(obj.get("header"), dict):
                        header_unix = obj["header"].get("unix")
                        if type(header_unix) is int and header_unix != int(row_unix):
                            audit.payload_unix_mismatches += 1
                else:
                    audit.hydrated_v18 += 1
                    if sample.auxiliary_diagnostic_bytes is not None:
                        audit.v18_auxiliary_present += 1
                    elif obj.get("auxiliaryDiagnostics") is None:
                        audit.v18_auxiliary_absent += 1
                    else:
                        audit.v18_auxiliary_invalid += 1
                    audit.revision_tagged_rows[18] += 1
                    key = (sample.header.record_index, sample.unix)
                    if key in wanted_v18:
                        audit.matched_v18_keys.add(key)
                        audit.v18_samples[key] = sample
                if previous_unix is not None:
                    if row_unix == previous_unix:
                        audit.duplicate_unix += 1
                    elif row_unix < previous_unix:
                        audit.timestamp_discontinuities += 1
                    elif row_unix - previous_unix > 1:
                        audit.noncontiguous_gaps += row_unix - previous_unix - 1
                previous_unix = int(row_unix)
            audit.sample_layout = layouts.most_common(1)[0][0] if layouts else "empty"
        if "live_rr_record" in tables:
            live_seconds: dict[int, set[str]] = {}
            live_transports = {"WHOOP Type-40", "Bluetooth 2A37"}
            for source_id, unix, payload in connection.execute("SELECT source_id, unix, payload FROM live_rr_record"):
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
                live_seconds.setdefault(int(unix), set()).add(str(source))
            audit.sources = Counter(audit.live_rr_sources)
            for sources in live_seconds.values():
                if sources & live_transports and sources - live_transports:
                    audit.source_contamination += 1
        if "revision_evidence" in tables:
            local_identities: dict[tuple, bytes] = {}
            cross_source_identities: dict[tuple, bytes] = {}
            for source, revision, epoch, subsec, sequence, payload in connection.execute(
                "SELECT source, revision, epoch, subsec, sequence, payload FROM revision_evidence"
            ):
                revision = int(revision)
                audit.revision_evidence_by_revision[revision] += 1
                payload = bytes(payload)
                identity = _raw_identity(payload)
                if (
                    identity is None
                    or identity[:4] != (revision, int(epoch), int(subsec), int(sequence))
                ):
                    audit.invalid_revision_rows += 1
                    continue
                # Compare body digest excluding transport packet-type byte (payload[0])
                # so dual-transport copies (0x2B + 0x2F) are recognized as equivalent
                # while genuine payload divergences still count as identity conflicts.
                body_digest = _digest(payload[1:])
                local_key = (str(source),) + identity[:4]
                if local_key in local_identities and local_identities[local_key] != body_digest:
                    audit.revision_identity_conflicts += 1
                local_identities[local_key] = body_digest
                cross_key = identity[:4]
                if cross_key in cross_source_identities and cross_source_identities[cross_key] != body_digest:
                    audit.cross_source_revision_conflicts += 1
                cross_source_identities[cross_key] = body_digest
                if identity in wanted_raw:
                    audit.matched_revision_keys.add(identity)
                    audit.matched_revisions[revision] += 1
        if "revision_evidence_conflict" in tables:
            conflict_rows = connection.execute("SELECT COUNT(*) FROM revision_evidence_conflict").fetchone()
            if conflict_rows:
                audit.revision_identity_conflicts += int(conflict_rows[0])
    finally:
        connection.close()
    return audit


def reconcile_archive(
    chains: dict[int, RevisionChain],
    decoded_frames: list[DecodedFrame],
    persisted: PersistedAudit,
) -> None:
    """Advance stages only for exact archive matches, then invoke real consumers."""
    for chain in chains.values():
        chain.archive_checked = True
    v18_samples: list[V18Sample] = []
    for item in decoded_frames:
        chain = chains[item.revision]
        history_matched = False
        if item.revision == 18 and isinstance(item.record, V18Sample):
            key = (item.record.header.record_index, item.record.unix)
            if key in persisted.matched_v18_keys:
                chain.mark(STAGE_PERSISTED)
                chain.mark(STAGE_HYDRATED)
                v18_samples.append(persisted.v18_samples[key])
                history_matched = True
        identity = _raw_identity(item.frame.inner)
        raw_matched = identity is not None and identity in persisted.matched_revision_keys
        if raw_matched and not history_matched:
            # Exact raw bytes are hydrated by decoding the stored payload again.
            spec = spec_for(item.revision)
            if spec and spec.decode and spec.decode(item.frame.inner) is not None:
                chain.mark(STAGE_PERSISTED)
                chain.mark(STAGE_HYDRATED)
        if raw_matched and item.revision == 20:
            try:
                quality = V20DrainQuality()
                quality.record(item.record)
            except Exception:
                chain.consumer_errors["V20DrainQuality"] += 1
            else:
                chain.mark(STAGE_CONSUMER)
                chain.consumer_kind = "diagnostic"
                chain.consumer_results["V20DrainQuality_calls"] = (
                    chain.consumer_results.get("V20DrainQuality_calls", 0) + 1
                )
        if raw_matched and item.revision == 21:
            try:
                consumer = RawPipelineAudit()
                consumer.ingest_inner("archive", item.frame.inner, from_jsonl_frame=True)
                if not consumer.decoded_by_route:
                    raise ValueError("diagnostic route did not hydrate V21")
            except Exception:
                chain.consumer_errors["RawPipelineAudit"] += 1
            else:
                chain.mark(STAGE_CONSUMER)
                chain.consumer_kind = "diagnostic"
                chain.consumer_results["RawPipelineAudit_calls"] = (
                    chain.consumer_results.get("RawPipelineAudit_calls", 0) + 1
                )
    if v18_samples:
        chain = chains[18]
        from .health import resp_rate_from_rr
        from .metrics import hrv, resting_heart_rate
        from .steps import step_total

        try:
            hrv_result = hrv(v18_samples)
            resting_heart_rate(v18_samples)
            steps_result = step_total(v18_samples)
            respiration = resp_rate_from_rr(v18_samples)
        except Exception:
            chain.consumer_errors["v18_production_consumers"] += 1
        else:
            chain.frames_consumed = len(v18_samples)
            chain.consumer_kind = "python"
            chain.consumer_results.update(
                {
                    "hrv_consumer_frames": len(v18_samples),
                    "hrv_input_beats": hrv_result.beats,
                    "hrv_value_available": hrv_result.rmssd_ms is not None,
                    "step_counter_available": steps_result is not None,
                    "respiratory_input_beats": respiration.beats,
                    "respiratory_rate_available": respiration.available,
                    "consumers": [
                        "whoop.metrics.hrv",
                        "whoop.metrics.resting_heart_rate",
                        "whoop.steps.step_total",
                        "whoop.health.resp_rate_from_rr",
                    ],
                }
            )


def audit_revision_coverage(
    chains: dict[int, RevisionChain],
    *,
    revisions: Iterable[int] | None = None,
) -> list[dict]:
    wanted = sorted(revisions if revisions is not None else REGISTRY.keys())
    rows: list[dict] = []
    for revision in wanted:
        spec = REGISTRY[revision]
        chain = chains.get(revision)
        verified = chain is not None and chain.frames_crc_verified > 0
        decoded = chain is not None and chain.frames_decoded > 0
        rows.append(
            {
                "revision": revision,
                "label": spec.label,
                "family": spec.family,
                "evidence": "observed_hardware" if verified else spec.evidence,
                "declared_evidence": spec.evidence,
                "support": spec.support,
                "scored": spec.is_scored,
                "implemented": spec.is_implemented,
                "observed_in_capture": verified,
                "hardware_evidence": verified and decoded,
                "synthetic_frames": chain.synthetic_frames if chain else 0,
                "stage_reached": chain.stage_reached() if chain else "none",
                "frames_received": chain.frames_received if chain else 0,
                "frames_crc_valid": chain.frames_crc_valid if chain else 0,
                "frames_crc_verified": chain.frames_crc_verified if chain else 0,
                "frames_identified": chain.frames_identified if chain else 0,
                "frames_decoded": chain.frames_decoded if chain else 0,
                "frames_persisted": chain.frames_persisted if chain else 0,
                "frames_hydrated": chain.frames_hydrated if chain else 0,
                "frames_consumed": chain.frames_consumed if chain else 0,
                "discarded_validated_records": chain.discarded_validated_records if chain else 0,
                "archive_checked": chain.archive_checked if chain else False,
                "consumer_kind": chain.consumer_kind if chain else "none",
                "native_consumer_executed": chain.native_consumer_executed if chain else False,
                "observed_sensor_samples": dict(chain.sensor_samples) if chain else {},
                "empty_signal_counts": dict(chain.empty_signals) if chain else {},
                "consumer_results": chain.consumer_results if chain else {},
                "issues": chain.failures() if chain else [],
                "declared_availability": list(spec.availability),
                "consumers": list(consumers_for(revision)),
                "alias_of": spec.alias_of,
                "parent_revision": spec.parent_revision,
                "notes": spec.notes,
            }
        )
    return rows


def verify_capture(path: str | Path, *, archive: str | Path | None = None) -> dict:
    replay = CaptureReplay()
    replay.ingest_file(path)
    chains, decoded_frames = decode_frames(replay.frames)
    persisted = None
    if archive is not None:
        wanted_v18, wanted_raw = wanted_archive_identities(decoded_frames)
        persisted = audit_archive(archive, wanted_v18=wanted_v18, wanted_raw=wanted_raw)
        reconcile_archive(chains, decoded_frames, persisted)
    contamination: list[str] = []
    if persisted is not None:
        if persisted.source_contamination:
            contamination.append(f"live_rr_non_live_sources={persisted.source_contamination}")
        if persisted.revision_identity_conflicts:
            contamination.append(f"revision_identity_conflicts={persisted.revision_identity_conflicts}")
        if persisted.cross_source_revision_conflicts:
            contamination.append(f"cross_source_revision_conflicts={persisted.cross_source_revision_conflicts}")
    return {
        "capture_path": str(path),
        "firmware": replay.firmware,
        "markers": [marker.get("marker") for marker in replay.markers],
        "chunks_by_characteristic": dict(replay.chunk_counts),
        "capture_sources": dict(replay.source_counts),
        "mirrored_frames": replay.mirrored_frames,
        "crc_rejected_frames": replay.crc_rejected_frames,
        "reassembler_dropped_bytes": replay.dropped_bytes(),
        "reassembler_bad_frames": replay.bad_frames(),
        "corrupt_lines": replay.corrupt_lines,
        "bad_hex_lines": replay.bad_hex_lines,
        "revisions": audit_revision_coverage(chains),
        "chains": {str(key): value.to_dict() for key, value in sorted(chains.items())},
        "persisted": persisted.to_dict() if persisted else None,
        "source_contamination": contamination,
        "registry": registry_rows(),
    }


def render_markdown(report: dict) -> str:
    """Render counts and availability without raw biometric measurements."""
    lines = ["# Sensor revision verification report", ""]
    if report.get("firmware"):
        lines.append(f"- Firmware: `{report['firmware']}`")
    if report.get("capture_path"):
        lines.append(f"- Capture: `{Path(report['capture_path']).name}`")
    lines.append(f"- Reassembly bad frames: `{report.get('reassembler_bad_frames', 0)}`")
    lines.append(f"- Reassembler dropped bytes: `{report.get('reassembler_dropped_bytes', 0)}`")
    lines.append("")
    lines.append("| Rev | Evidence | Support | Received / CRC | Decoded | Persisted | Hydrated | Consumer | Findings |")
    lines.append("|---|---|---|---|---|---|---|---|---|")
    for row in report["revisions"]:
        stage = row["consumer_kind"] if row["frames_consumed"] else "-"
        findings = ", ".join(row["issues"]) if row["issues"] else (
            "clean" if row["observed_in_capture"] else "no retained packet"
        )
        lines.append(
            f"| {row['revision']} | {row['evidence']} | {row['support']} "
            f"| {row['frames_received']} / {row['frames_crc_valid']} | {row['frames_decoded']} "
            f"| {row['frames_persisted']} | {row['frames_hydrated']} | {stage} | {findings} |"
        )
    availability = [
        (row["revision"], row["observed_sensor_samples"], row["empty_signal_counts"])
        for row in report["revisions"]
        if row["observed_sensor_samples"] or row["empty_signal_counts"]
    ]
    if availability:
        lines.extend(["", "## Observed sensor availability", ""])
        for revision, samples, empty in availability:
            lines.append(f"- V{revision}: `{json.dumps(samples, sort_keys=True)}`; empty: `{json.dumps(empty, sort_keys=True)}`")
    persisted = report.get("persisted")
    if persisted:
        lines.extend(
            [
                "",
                "## Production archive audit",
                f"- V18 rows / valid hydrated rows: `{persisted['sample_rows']} / {persisted['hydrated_v18']}`",
                f"- V18 auxiliary bytes present / absent / invalid: `{persisted['v18_auxiliary_present']} / {persisted['v18_auxiliary_absent']} / {persisted['v18_auxiliary_invalid']}`",
                f"- Invalid payloads / row-time mismatches: `{persisted['invalid_payload_rows']} / {persisted['payload_unix_mismatches']}`",
                f"- Gap seconds (not packet-loss proof): `{persisted['noncontiguous_gaps']}`",
                f"- Raw revision evidence: `{json.dumps(persisted['revision_evidence_by_revision'], sort_keys=True)}`",
                f"- Exact V18 matches: `{persisted['matched_v18_rows']}`",
                f"- Exact raw matches: `{json.dumps(persisted['matched_revision_rows'], sort_keys=True)}`",
                f"- Source contamination: `{persisted['source_contamination']}`",
                f"- Revision identity conflicts: `{persisted['revision_identity_conflicts']} local, {persisted['cross_source_revision_conflicts']} cross-source`",
            ]
        )
    if report.get("source_contamination"):
        lines.extend(["", "## Cross-source contamination"])
        lines.extend(f"- `{item}`" for item in report["source_contamination"])
    if report.get("findings"):
        lines.extend(["", "## Actionable findings"])
        lines.extend(f"- `{item}`" for item in report["findings"])
    if report.get("blockers"):
        lines.extend(["", "## Integrity blockers"])
        lines.extend(f"- `{item}`" for item in report["blockers"])
    return "\n".join(lines) + "\n"


__all__ = [
    "CaptureReplay",
    "CapturedFrame",
    "DecodedFrame",
    "PersistedAudit",
    "RevisionChain",
    "STAGES",
    "audit_archive",
    "audit_revision_coverage",
    "classify_frame",
    "decode_frames",
    "hydrate_v18_payload",
    "reconcile_archive",
    "registry_rows",
    "render_markdown",
    "resolve",
    "verify_capture",
    "verify_frames",
    "wanted_archive_identities",
]
