"""Passive per-layer pipeline diagnostics and Type 51/52 raw IMU parity inspector.

Monitors every stage cleanly from raw BLE notification chunks -> Gen5 frame
reassembly/CRC -> parsed inner -> raw JSONL persistence -> versioned decoder
outcomes (0x2B, 0x33, 0x34, 0x2F v18/v20/v21/v22/v26), reporting which stage
dropped or omitted frames without recording identifying device fields.
"""

from __future__ import annotations

import json
import struct
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable

from .accuracy.v18_reference_sideband import ReferenceSidebandAudit
from .framing import GEN5_PROFILE, FrameReassembler, parse_frame
from .records import (
    V18,
    V20,
    V21,
    V22,
    V26,
    decode_r16,
    decode_r17,
    decode_v18,
    decode_live_v20,
    decode_v20,
    decode_v21,
    decode_v21_with_reason,
    decode_v22,
    decode_v26,
)

SHORT_UUID_MAP = {
    "fd4b0003-cce1-4033-93ce-002d5875f58a": "fd4b0003_cmd",
    "fd4b0004-cce1-4033-93ce-002d5875f58a": "fd4b0004_evt",
    "fd4b0005-cce1-4033-93ce-002d5875f58a": "fd4b0005_data",
    "fd4b0007-cce1-4033-93ce-002d5875f58a": "fd4b0007_memfault",
    "2a37": "2a37_hr",
    "00002a37-0000-1000-8000-00805f9b34fb": "2a37_hr",
}


def short_characteristic_name(uuid_str: str) -> str:
    lower = (uuid_str or "").lower()
    if lower in SHORT_UUID_MAP:
        return SHORT_UUID_MAP[lower]
    return lower[:8] if len(lower) >= 8 else (lower or "unknown")


@dataclass(frozen=True)
class DedicatedIMURevisionOne:
    """Binary-backed 5.83.0 revision-one header, not calibrated sensor units."""

    flags: int
    reserved: int
    epoch_seconds_raw: int
    epoch_subseconds_raw: int
    metric_sequence: int
    sub_sequence: int
    acceleration_range_raw: int
    gyro_range_raw: int
    sample_rate_raw: int

    @property
    def timestamp_seconds(self) -> float:
        """Binary-confirmed Unix epoch with Q15 fractional seconds."""
        return self.epoch_seconds_raw + self.epoch_subseconds_raw / 32768.0


@dataclass(frozen=True)
class DedicatedIMURawRecord:
    """Raw Type 51/52 packet; revision one uses the 24-byte header."""

    packet_type: int
    accelerometer: list[list[int]]
    gyroscope: list[list[int]]
    alignment_bytes: bytes
    revision_one: DedicatedIMURevisionOne | None = None

    @property
    def signed_accelerometer(self) -> list[list[int]] | None:
        if self.revision_one is None:
            return None
        return [[v - 65536 if v >= 32768 else v for v in axis] for axis in self.accelerometer]

    @property
    def signed_gyroscope(self) -> list[list[int]] | None:
        if self.revision_one is None:
            return None
        return [[v - 65536 if v >= 32768 else v for v in axis] for axis in self.gyroscope]


def decode_dedicated_imu_raw(inner: bytes) -> DedicatedIMURawRecord | None:
    """Match Swift ingress; never fall back from revision one to legacy geometry."""
    if len(inner) < 20 or len(inner) > 65520 or inner[0] not in (51, 52):
        return None
    revision_one = inner[1] == 1
    header_size = 24 if revision_one else 20
    if len(inner) < header_size:
        return None
    a, g = struct.unpack_from("<HH", inner, header_size - 4)
    if a == 0 and g == 0:
        return None
    payload_words_bytes = len(inner) - header_size
    if a > payload_words_bytes // 6 or g > (payload_words_bytes - 6 * a) // 6:
        return None
    gyro_start = header_size + 6 * a
    end = gyro_start + 6 * g
    aligned = ((end + 3) // 4) * 4
    if aligned != len(inner) or (revision_one and any(inner[end:aligned])):
        return None

    def axes(start: int, count: int) -> list[list[int]]:
        return [
            [
                struct.unpack_from("<H", inner, start + 2 * (axis * count + j))[0]
                for j in range(count)
            ]
            for axis in range(3)
        ]

    metadata = None
    if revision_one:
        seconds, subseconds, sequence, subsequence, accel_range, gyro_range, rate = (
            struct.unpack_from("<IHIHBBH", inner, 4)
        )
        metadata = DedicatedIMURevisionOne(
            inner[2], inner[3], seconds, subseconds, sequence, subsequence,
            accel_range, gyro_range, rate,
        )

    return DedicatedIMURawRecord(
        packet_type=inner[0],
        accelerometer=axes(header_size, a),
        gyroscope=axes(gyro_start, g),
        alignment_bytes=bytes(inner[end:aligned]),
        revision_one=metadata,
    )

def decode_dedicated_imu_frame(frame: bytes) -> DedicatedIMURawRecord | None:
    """Validate Gen5 Puffin CRC16/CRC32 before revision-specific Type 51/52 decoding."""
    inner = parse_frame(frame, GEN5_PROFILE)
    if inner is None:
        return None
    return decode_dedicated_imu_raw(inner)


@dataclass
class RawPipelineAudit:
    firmware_revision: str | None = None
    session_tag: str = "audit-1"
    notification_chunks_by_char: Counter[str] = field(default_factory=Counter)
    notification_bytes_by_char: Counter[str] = field(default_factory=Counter)
    reassembled_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_dropped_bytes_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_bad_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_quarantined_format2_frames_by_char: Counter[str] = field(default_factory=Counter)
    reassembly_quarantined_format2_bytes_by_char: Counter[str] = field(default_factory=Counter)
    parsed_inner_groups: Counter[str] = field(default_factory=Counter)
    parsed_packet_types: Counter[str] = field(default_factory=Counter)
    parsed_historical_versions: Counter[int] = field(default_factory=Counter)
    parsed_live_versions: Counter[int] = field(default_factory=Counter)
    parsed_payload_lengths: Counter[int] = field(default_factory=Counter)
    jsonl_chunks: int = 0
    jsonl_frames: int = 0
    jsonl_mirrored_frames: int = 0
    jsonl_unmatched_frames: int = 0
    reassembly_pending_bytes_by_char: Counter[str] = field(default_factory=Counter)
    markers: list[str] = field(default_factory=list)
    decoded_by_route: Counter[str] = field(default_factory=Counter)
    rejected_by_route: Counter[str] = field(default_factory=Counter)
    v18_reference_sideband: ReferenceSidebandAudit = field(default_factory=ReferenceSidebandAudit, repr=False)

    def _classify_inner(self, inner: bytes) -> tuple[str | None, str | None]:
        if not inner:
            return None, "empty_inner"
        pkt = inner[0]
        if pkt == 0x28:
            return "type40", None
        if pkt == 0x30:
            return "hardware_event", None
        if pkt == 0x31:
            return "history_meta", None
        if pkt in (0x24, 0x26):
            return "command_response", None
        if pkt in (0x33, 0x34):
            rec = decode_dedicated_imu_raw(inner)
            if rec is not None:
                return ("type51_raw" if pkt == 0x33 else "type52_raw"), None
            return None, ("type51_invalid" if pkt == 0x33 else "type52_invalid")
        if pkt in (0x2B, 0x2F) and len(inner) >= 2 and inner[1] in (16, 17):
            revision = inner[1]
            live = pkt == 0x2B
            route = ("type43_r" if live else "hist_r") + str(revision)
            # Match the native strict, fixed-layout decoder contract rather
            # than accepting variable-length forensic buffers as valid wire data.
            if revision == 16:
                record = decode_r16(inner) if len(inner) == 1572 and inner[1571] == 0 else None
            else:
                record = decode_r17(inner) if len(inner) == 228 and inner[226:228] == b"\x00\x00" else None
            if record is None:
                return None, route + "_invalid"
            codes = tuple(sample.code for sample in record.samples) if revision == 16 else record.samples
            shape = "empty" if not codes else ("varying" if any(code != codes[0] for code in codes) else "flatline")
            return route + "_" + shape, None
        if pkt == 0x2B:
            if len(inner) >= 2 and inner[1] == V20:
                return ("type43_v20", None) if decode_live_v20(inner) is not None else (None, "type43_v20_invalid")
            buf, reason = decode_v21_with_reason(inner)
            if buf is not None:
                return "type43_imu", None
            return None, f"type43_{reason[4:]}" if reason and reason.startswith("v21_") else "type43_unrecognized"
        if pkt == 0x2F:
            if len(inner) < 2:
                return None, "historical_truncated"
            ver = inner[1]
            if ver == V18:
                return ("v18", None) if decode_v18(inner) is not None else (None, "v18_invalid")
            if ver == V20:
                return ("v20", None) if decode_v20(inner) is not None else (None, "v20_invalid")
            if ver == V21:
                buf, reason = decode_v21_with_reason(inner)
                if buf is not None:
                    return "v21_hist", None
                return None, reason or "v21_invalid"
            if ver == V22:
                rec = decode_v22(inner)
                if rec is None:
                    return None, "v22_invalid"
                return ("v22_known" if rec.has_known_layout else "v22_unknown"), None
            if ver == V26:
                return ("v26", None) if decode_v26(inner) is not None else (None, "v26_invalid")
            return None, f"v{ver}_unsupported"
        return None, f"type_0x{pkt:02X}_unrecognized"

    def ingest_inner(self, char_key: str, inner: bytes, from_jsonl_frame: bool = False) -> None:
        if not inner:
            return
        pkt = inner[0]
        type_hex = f"0x{pkt:02X}"
        ver = inner[1] if (pkt == 0x2F and len(inner) > 1) else None
        ver_str = f"v{ver}" if ver is not None else "-"
        group = f"{char_key}|{type_hex}|{ver_str}|len={len(inner)}"
        self.parsed_inner_groups[group] += 1
        self.parsed_packet_types[type_hex] += 1
        if ver is not None:
            self.parsed_historical_versions[ver] += 1
        if pkt == 0x2B and len(inner) > 1:
            self.parsed_live_versions[inner[1]] += 1
        self.parsed_payload_lengths[len(inner)] += 1
        if from_jsonl_frame:
            self.jsonl_frames += 1

        decoded, rejected = self._classify_inner(inner)
        if decoded is not None:
            self.decoded_by_route[decoded] += 1
        if rejected is not None:
            self.rejected_by_route[rejected] += 1

    def missing_stage(self) -> str:
        imu_decoded = (
            self.decoded_by_route["type43_imu"]
            + self.decoded_by_route["type51_raw"]
            + self.decoded_by_route["type52_raw"]
            + self.decoded_by_route["v21_hist"]
        )
        if imu_decoded > 0:
            return "observed"
        if (
            self.parsed_packet_types["0x33"]
            + self.parsed_packet_types["0x34"]
            + self.parsed_historical_versions[21]
            + self.parsed_live_versions[21]
            > 0
        ):
            return "decoder_unsupported_or_malformed"
        if (
            self.notification_chunks_by_char["fd4b0005_data"] > 0
            and (
                self.reassembly_dropped_bytes_by_char["fd4b0005_data"]
                + self.reassembly_bad_frames_by_char["fd4b0005_data"]
                > 0
            )
        ):
            return "transport_reassembly_or_crc_drop"
        return "not_transmitted"

    def to_summary(self) -> dict:
        return {
            "session_tag": self.session_tag,
            "firmware_revision": self.firmware_revision,
            "missing_stage": self.missing_stage(),
            "notification_chunks_by_char": dict(self.notification_chunks_by_char),
            "notification_bytes_by_char": dict(self.notification_bytes_by_char),
            "reassembled_frames_by_char": dict(self.reassembled_frames_by_char),
            "reassembly_dropped_bytes_by_char": dict(self.reassembly_dropped_bytes_by_char),
            "reassembly_bad_frames_by_char": dict(self.reassembly_bad_frames_by_char),
            "reassembly_quarantined_format2_frames_by_char": dict(self.reassembly_quarantined_format2_frames_by_char),
            "reassembly_quarantined_format2_bytes_by_char": dict(self.reassembly_quarantined_format2_bytes_by_char),
            "parsed_packet_types": dict(self.parsed_packet_types),
            "parsed_historical_versions": dict(self.parsed_historical_versions),
            "parsed_live_versions": dict(self.parsed_live_versions),
            "parsed_payload_lengths": dict(self.parsed_payload_lengths),
            "parsed_inner_groups": dict(self.parsed_inner_groups),
            "jsonl_chunks": self.jsonl_chunks,
            "jsonl_frames": self.jsonl_frames,
            "jsonl_mirrored_frames": self.jsonl_mirrored_frames,
            "jsonl_unmatched_frames": self.jsonl_unmatched_frames,
            "reassembly_pending_bytes_by_char": dict(self.reassembly_pending_bytes_by_char),
            "decoded_by_route": dict(self.decoded_by_route),
            "rejected_by_route": dict(self.rejected_by_route),
            "v18_reference_sideband": self.v18_reference_sideband.summary(),
        }


def audit_capture_lines(
    lines: Iterable[str], firmware_revision: str | None = None
) -> RawPipelineAudit:
    """Stream raw observations and suppress only adjacent notification mirrors.

    A raw CRC-valid frame is counted immediately, even when its JSONL mirror
    is missing. Explicit inner-only rows remain compatible with legacy logs,
    but unmatched rows are counted separately: they are not wire CRC proof.
    Mirror state is bounded by a single notification, not capture length.
    """
    audit = RawPipelineAudit(firmware_revision=firmware_revision)
    reassemblers: dict[str, FrameReassembler] = {}
    mirror_uuid: str | None = None
    mirror_time = None
    mirrors: Counter[bytes] = Counter()

    def non_protocol(char_key: str) -> bool:
        return char_key in ("fd4b0007_memfault", "2a37_hr")

    def retire_partial(uuid: str | None = None, reason: str = "capture_boundary") -> None:
        if uuid is None or short_characteristic_name(uuid) == "fd4b0005_data":
            audit.v18_reference_sideband.interrupt(reason)
        # A missing/corrupt chunk or session boundary cannot supply the rest
        # of a partial frame. Report abandoned bytes without claiming CRC failure.
        keys = list(reassemblers) if uuid is None else [uuid]
        for key in keys:
            reassembler = reassemblers.pop(key, None)
            if reassembler is not None and reassembler.pending:
                audit.reassembly_pending_bytes_by_char[short_characteristic_name(key)] += reassembler.pending

    for raw_line in lines:
        line = raw_line.strip()
        if not line:
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError:
            audit.rejected_by_route["jsonl_corrupt_line"] += 1
            mirrors.clear()
            mirror_uuid = None
            retire_partial(reason="corrupt_json")
            continue
        if not isinstance(obj, dict):
            continue
        if "marker" in obj:
            marker = str(obj["marker"])
            audit.markers.append(marker)
            if not audit.firmware_revision and obj.get("firmware"):
                audit.firmware_revision = str(obj["firmware"])
            if marker in ("session_start", "session_end"):
                mirrors.clear()
                mirror_uuid = None
                retire_partial(reason="session_boundary")
            continue
        if obj.get("type") == "command_tx":
            continue
        if "chunk" in obj:
            audit.jsonl_chunks += 1
            uuid = str(obj.get("uuid") or "").lower()
            char_key = short_characteristic_name(uuid)
            mirror_uuid = uuid
            mirror_time = obj.get("t")
            mirrors.clear()
            try:
                if not isinstance(obj["chunk"], str):
                    raise ValueError("expected chunk hex string")
                raw_bytes = bytes.fromhex(obj["chunk"])
            except ValueError:
                audit.rejected_by_route["jsonl_bad_chunk_hex"] += 1
                retire_partial(uuid, reason="bad_chunk_hex")
                continue
            audit.notification_chunks_by_char[char_key] += 1
            audit.notification_bytes_by_char[char_key] += len(raw_bytes)
            if non_protocol(char_key):
                continue
            r = reassemblers.setdefault(uuid, FrameReassembler(GEN5_PROFILE))
            before_drop = r.dropped_bytes
            before_bad = r.bad_frames
            before_quarantine = r.quarantined_format2_frames
            before_quarantine_bytes = r.quarantined_format2_bytes
            frames = r.feed(raw_bytes)
            audit.reassembly_quarantined_format2_frames_by_char[char_key] += r.quarantined_format2_frames - before_quarantine
            audit.reassembly_quarantined_format2_bytes_by_char[char_key] += r.quarantined_format2_bytes - before_quarantine_bytes
            audit.reassembly_dropped_bytes_by_char[char_key] += r.dropped_bytes - before_drop
            audit.reassembly_bad_frames_by_char[char_key] += r.bad_frames - before_bad
            audit.reassembled_frames_by_char[char_key] += len(frames)
            # The existing reassembler validates Format-1 CRCs. Only raw data
            # notifications feed this reference comparison, never inner-only
            # mirrors. Error order within a notification is unknown; skip
            # the entire damaged batch for sideband continuity alone.
            data_notification = char_key == "fd4b0005_data"
            damaged_batch = r.dropped_bytes != before_drop or r.bad_frames != before_bad
            if data_notification and damaged_batch:
                audit.v18_reference_sideband.interrupt("damaged_notification")
            for inner in frames:
                audit.ingest_inner(char_key, inner)
                if data_notification and not damaged_batch:
                    audit.v18_reference_sideband.observe(inner)
                mirrors[inner] += 1
        elif "frame" in obj and isinstance(obj["frame"], dict):
            f = obj["frame"]
            uuid = str(f.get("uuid") or obj.get("uuid") or "").lower()
            char_key = short_characteristic_name(uuid)
            if non_protocol(char_key):
                continue
            try:
                if not isinstance(f.get("inner"), str):
                    raise ValueError("expected frame hex string")
                inner = bytes.fromhex(f["inner"])
                if not inner:
                    raise ValueError("empty inner")
            except ValueError:
                audit.rejected_by_route["jsonl_bad_frame_hex"] += 1
                if char_key == "fd4b0005_data":
                    audit.v18_reference_sideband.interrupt("bad_explicit_frame")
                continue
            frame_time = f.get("t", obj.get("t"))
            if uuid == mirror_uuid and frame_time is not None and frame_time == mirror_time and mirrors[inner] > 0:
                audit.jsonl_frames += 1
                audit.jsonl_mirrored_frames += 1
                mirrors[inner] -= 1
                if mirrors[inner] == 0:
                    del mirrors[inner]
                continue
            # An independent explicit observation (legacy or missing wire row).
            # Never infer CRC validity from the decoded payload alone.
            audit.jsonl_unmatched_frames += 1
            if char_key == "fd4b0005_data":
                audit.v18_reference_sideband.interrupt("unverified_explicit_frame")
            audit.ingest_inner(char_key, inner, from_jsonl_frame=True)

    retire_partial(reason="capture_end")
    return audit

def audit_capture_file(path: str | Path) -> RawPipelineAudit:
    with open(path, "r", encoding="utf-8", errors="replace") as fh:
        return audit_capture_lines(fh)


if __name__ == "__main__":
    import sys

    if len(sys.argv) < 2:
        print("Usage: python -m whoop.raw_pipeline_diagnostics <capture.jsonl>")
        raise SystemExit(2)
    report = audit_capture_file(sys.argv[1]).to_summary()
    print(json.dumps(report, indent=2, sort_keys=True))
