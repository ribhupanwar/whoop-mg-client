"""Read-only V18 relationship audit of retained diagnostic ZIPs.

Reads capture members directly, never extracts them or writes to SQLite.
Only raw-wire, independently CRC-validated Format-1 frames contribute.
Statistics describe occurrences, not unique measurements or authenticated
sensor origin. Direction counts preserve inbound, outbound and unknown evidence
separately. Compare archives separately; member-level firmware cohorts disclose
conflicting capture markers and inbound wire-reported identity.
No physiological units, validity rule, or scoring behavior is inferred.
"""
from __future__ import annotations

import argparse
from collections import Counter
import io
import json
from pathlib import Path
import re
import sys
import zipfile

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from whoop import compact_capture
from whoop.framing import FrameReassembler, GEN5_PROFILE
from whoop.v18_spectral_reference import count_v18_spectral_source
from whoop.v18_spectral_fit_evidence import count_r28_candidate, count_v18_spectral_fit
from whoop.reference_motion_source import count_reference_motion_source
from whoop.reference_record_layout import count_reference_record_layout, reference_layout_metadata
from whoop.reference_ipa_revision_groups import count_ipa_revision_group, ipa_revision_group_metadata
from whoop.reference_ipa_packet_registry import (
    count_ipa_legacy_type, ipa_legacy_type_metadata,
    count_ipa_extended_type, ipa_extended_type_metadata,
)
from whoop.reference_ipa_imu_layout import count_reference_imu_shape, ipa_imu_layout_metadata
from whoop.reference_ipa_realtime_steps import count_realtime_steps_shape, realtime_steps_metadata
from whoop.reference_ipa_sensor_dispatch import count_reference_sensor_dispatch, sensor_dispatch_metadata
from whoop.reference_config_summary import (
    count_reference_config_summary, reference_config_summary_metadata,
)
from whoop.reference_spectral_frequency import (
    count_reference_spectral_gait, reference_grid_metadata,
)
from whoop.accuracy.v18_writer_evidence import SOURCE_IMAGE_SHA256, accumulate_writer_evidence

# Full fixed-layout census; unlabelled bytes remain opaque.
OFFSETS = tuple(range(112))
MAX_ROUTES = 32
MAX_CHUNK_BYTES = 1_048_576
HISTORY_START_INNER_LEN = 40


def decode_history_start_wire(inner: bytes) -> dict | None:
    """Decode CRC-verified 40-byte HISTORY_START (0x31/0x01) wire metadata.

    Layout verified against WHOOP 5.83.0 `HistoryStartEventPacket`
    (`@0x10a9794c4`) and physical 50.44.1.0 capture (`post-firmware-research.log`):
      [0]=0x31, [1]=seq, [2]=0x01, [3:7]=epoch u32 LE, [7:9]=subsec u16 LE,
      [9:13]=hardwareFamily u32 LE, [13:17]=pcbaRevision u32 LE,
      [17:21]=opticalRevision u32 LE, [21:25]=fwMajor u32 LE,
      [25:29]=fwMinor u32 LE, [29:33]=fwPoint u32 LE, [33:37]=fwExtra u32 LE,
      [37]=sigprocMajor u8, [38]=sigprocMinor u8, [39]=sigprocPatch u8.
    """
    if len(inner) != HISTORY_START_INNER_LEN or inner[0] != 0x31 or inner[2] != 0x01:
        return None
    hw_family = int.from_bytes(inner[9:13], "little")
    pcba_rev = int.from_bytes(inner[13:17], "little")
    opt_rev = int.from_bytes(inner[17:21], "little")
    fw_major = int.from_bytes(inner[21:25], "little")
    fw_minor = int.from_bytes(inner[25:29], "little")
    fw_point = int.from_bytes(inner[29:33], "little")
    fw_extra = int.from_bytes(inner[33:37], "little")
    if fw_major > 999 or fw_minor > 999 or fw_point > 999 or fw_extra > 999_999:
        return None
    sp_major, sp_minor, sp_patch = inner[37], inner[38], inner[39]
    return {
        "hardware_family": hw_family,
        "pcba_revision": pcba_rev,
        "optical_revision": opt_rev,
        "firmware": f"{fw_major}.{fw_minor}.{fw_point}.{fw_extra}",
        "sigproc": f"{sp_major}.{sp_minor}.{sp_patch}",
    }


def relationship_counts(inner: bytes, counts: Counter) -> None:
    """Accumulate only structural relationships on exact V18 payloads."""
    if len(inner) != 112 or inner[:2] != b"\x2f\x12":
        return
    counts["v18_occurrences"] += 1
    count_v18_spectral_source(inner, counts)
    count_v18_spectral_fit(inner, counts)
    count_reference_spectral_gait(inner, counts)
    accumulate_writer_evidence(inner, counts)
    for name, a, b in (
        ("b24_b28_bit6", (inner[24] >> 6) & 1, (inner[28] >> 6) & 1),
        ("b25_b73_bit0", inner[25] & 1, inner[73] & 1),
        ("b27_b73_state", (inner[27] >> 5) & 3, (inner[73] >> 4) & 3),
    ):
        counts[name + "_trials"] += 1
        counts[name + "_matches"] += int(a == b)
        counts[name + "_active_trials"] += int(bool(a or b))
        counts[name + "_active_matches"] += int(bool(a or b) and a == b)
    counts["b27_bit4_set"] += int(bool((inner[27] >> 4) & 1))
    counts["b27_bit7_set"] += int(bool((inner[27] >> 7) & 1))
    spo2_raw = inner[74]
    if spo2_raw == 0:
        counts["spo2_b74_absent"] += 1
    elif 70 <= spo2_raw <= 100:
        counts["spo2_b74_pct"] += 1
    elif spo2_raw & 0x80:
        counts["spo2_b74_saturated"] += 1
    else:
        counts["spo2_b74_diagnostic"] += 1
    declared = inner[15]
    # This is a raw structural observation, not a physiological RR validity test.
    rr = 1 <= declared <= 4 and any(
        int.from_bytes(inner[16 + 2 * i:18 + 2 * i], "little") > 0
        for i in range(declared)
    )
    group = "b32_255" if inner[32] == 255 else "b32_other"
    counts[group + "_trials"] += 1
    counts[group + "_positive_declared_rr"] += int(rr)
    group = "b97_zero" if inner[97] == 0 else "b97_nonzero"
    counts[group + "_trials"] += 1
    counts[group + "_any_psnr_80"] += int(128 in inner[100:102])
    counts[group + "_both_psnr_80"] += int(inner[100:102] == b"\x80\x80")
    counts[group + "_b74_in_70_100"] += int(70 <= inner[74] <= 100)
    counts[group + "_neither_psnr_80"] += int(128 not in inner[100:102])
    # Reference-described optical status words, not a new optical quality gate.
    # Keep bits 2-3: real captures contain 0x0c06 in the third word.
    words = [int.from_bytes(inner[i:i+2], "little") for i in (67, 69, 71)]
    upper_bits = [bool(word & 0xf000) for word in words]
    counts["status_word_trials"] += 1
    counts["status_word_channel_012_matches"] += int(
        [word & 3 for word in words] == [0, 1, 2]
    )
    for slot, word in enumerate(words):
        counts[f"status{slot}_bits2_3_nonzero"] += int(bool(word & 0x000c))
        counts[f"status{slot}_upper_nibble_nonzero"] += int(upper_bits[slot])
    counts["status_any_upper_nibble_nonzero"] += int(any(upper_bits))
    counts["status_first_two_only_upper_nibble_nonzero"] += int(
        any(upper_bits[:2]) and not upper_bits[2]
    )
    counts["status_upper_pattern_" + "".join(str(int(bit)) for bit in upper_bits)] += 1
    state = inner[56]
    group = "step_override_" + ("00" if state == 0 else "10" if state == 16 else "other")
    counts[group + "_trials"] += 1
    counts[group + "_alternate_nonzero"] += int(inner[53:55] != b"\x00\x00")
    counts[group + "_counters_equal"] += int(inner[49:51] == inner[53:55])


class MemberAudit:
    def __init__(self, *, wire_observer=None, wire_frame_observer=None):
        # Legacy observers receive every CRC-valid occurrence, including unknown
        # direction. New consumers can inspect the same verified frame metadata.
        self.wire_observer = wire_observer
        self.wire_frame_observer = wire_frame_observer
        self.counts = Counter()
        self.histograms = {offset: Counter() for offset in OFFSETS}
        self.reassemblers = {}
        self.firmware = set()
        self.wire_history_starts = set()
        self.inbound_wire_history_starts = set()
        self.unverified_direction_wire_history_starts = set()
        self.outbound_wire_history_starts = set()

    def marker(self, obj):
        if "marker" in obj and not isinstance(obj["marker"], str):
            self.corrupt_record()
            return
        if obj.get("marker") in ("session_start", "session_end"):
            self.counts["session_boundary_markers"] += 1
            self.retire_routes("session_boundary")
        value = obj.get("firmware")
        if isinstance(value, str) and re.fullmatch(r"\d{1,3}(?:\.\d{1,6}){2,3}", value):
            self.firmware.add(value)

    @staticmethod
    def wire_versions(identities):
        return {identity.split("/sp", 1)[0] for identity in identities}

    @property
    def cohort(self):
        inbound = self.wire_versions(self.inbound_wire_history_starts)
        unverified = self.wire_versions(self.unverified_direction_wire_history_starts)
        # A member may span several firmware identities. Neither an unverified
        # direction nor an outbound packet certifies band-reported firmware.
        if self.firmware:
            if inbound - self.firmware:
                return "conflicting_marker_wire_firmware"
            if unverified - self.firmware:
                return "unverified_marker_wire_firmware_conflict"
            if len(self.firmware) > 1:
                return "mixed_markers"
            if len(self.inbound_wire_history_starts) > 1:
                return "mixed_wire_history_start"
            return "marker:" + next(iter(self.firmware))
        if self.inbound_wire_history_starts:
            if len(self.inbound_wire_history_starts) > 1:
                return "mixed_wire_history_start"
            if unverified - inbound:
                return "mixed_or_unverified_wire_history_start"
            return "wire_history_start:" + next(iter(self.inbound_wire_history_starts))
        if self.unverified_direction_wire_history_starts:
            return "unverified_direction_history_start"
        if self.outbound_wire_history_starts:
            return "unverified_outbound_history_start"
        return "unlabelled"

    def discard_route(self, route, reason=None):
        # Preserve error counters and abandoned incomplete bytes once. An
        # interrupted partial is not automatically a failed CRC.
        previous = self.reassemblers.pop(route, None)
        if previous is not None:
            self.counts["bad_wire_frames"] += previous.bad_frames
            self.counts["dropped_wire_bytes"] += previous.dropped_bytes
            self.counts["partial_wire_bytes"] += previous.pending
            if reason and previous.pending:
                self.counts[f"partial_bytes_retired_{reason}"] += previous.pending
                self.counts[f"partial_routes_retired_{reason}"] += 1

    def retire_routes(self, reason=None):
        for route in list(self.reassemblers):
            self.discard_route(route, reason)

    def corrupt_record(self):
        self.counts["corrupt_lines"] += 1
        # Its missing route or content cannot supply any pending fragment.
        self.retire_routes("corrupt_record")

    def chunk(self, channel, payload):
        self.counts["raw_chunks"] += 1
        if not isinstance(channel, str) or not channel or len(channel) > 128:
            self.counts["missing_or_invalid_route"] += 1
            self.retire_routes("unknown_route")
            return
        route = channel.lower()
        if (route.startswith(("fd4b0007", "00002a37", "00002a19"))
                or route in ("2a37", "2a19", "2a37_hr", "2a19_battery")):
            self.counts["non_protocol_chunks"] += 1
            return
        if not isinstance(payload, bytes) or len(payload) > MAX_CHUNK_BYTES:
            self.counts["bad_chunk"] += 1
            self.discard_route(route, "bad_chunk")
            return
        if route not in self.reassemblers:
            if len(self.reassemblers) >= MAX_ROUTES:
                self.counts["route_limit_rejections"] += 1
                return
            self.reassemblers[route] = FrameReassembler(GEN5_PROFILE)
        for frame in self.reassemblers[route].feed_with_metadata(payload):
            inner = frame.inner
            direction = frame.wire_direction
            self.counts["wire_crc_verified"] += 1
            self.counts[f"wire_crc_verified_{direction}"] += 1
            count_r28_candidate(inner, self.counts)
            count_reference_motion_source(inner, self.counts)
            count_reference_record_layout(inner, self.counts)
            count_ipa_revision_group(inner, self.counts)
            count_ipa_legacy_type(inner, self.counts)
            count_ipa_extended_type(inner, self.counts)
            count_reference_imu_shape(inner, self.counts)
            count_realtime_steps_shape(inner, self.counts)
            count_reference_sensor_dispatch(inner, self.counts)
            count_reference_config_summary(inner, self.counts)
            if self.wire_observer is not None:
                self.wire_observer(route, inner)
            if self.wire_frame_observer is not None:
                self.wire_frame_observer(route, frame)
            hs = decode_history_start_wire(inner)
            if hs is not None:
                self.counts["history_start_wire_frames"] += 1
                identity = (
                    f"{hs['firmware']}/sp{hs['sigproc']}/hw{hs['hardware_family']}"
                    f"-pcba{hs['pcba_revision']}-opt{hs['optical_revision']}"
                )
                self.wire_history_starts.add(identity)
                self.counts[f"history_start_wire_frames_{direction}"] += 1
                if direction == "inbound":
                    self.inbound_wire_history_starts.add(identity)
                elif direction == "outbound":
                    self.outbound_wire_history_starts.add(identity)
                else:
                    self.unverified_direction_wire_history_starts.add(identity)
            if len(inner) == 112 and inner[:2] == b"\x2f\x12":
                relationship_counts(inner, self.counts)
                for offset in OFFSETS:
                    self.histograms[offset][inner[offset]] += 1
            elif len(inner) == 76 and inner[:2] == b"\x2f\x1a":
                self.counts["v26_occurrences"] += 1
            elif len(inner) == 2128 and inner[0] in (0x2F, 0x2B) and inner[1] == 20:
                self.counts["v20_occurrences"] += 1
            elif len(inner) == 1232 and inner[0] in (0x2F, 0x2B) and inner[1] == 21:
                self.counts["v21_occurrences"] += 1
            elif len(inner) == 176 and inner[:2] == b"\x2f\x16":
                self.counts["v22_occurrences"] += 1
            elif len(inner) >= 13 and inner[0] == 0x2B and inner[1] in (16, 17):
                self.counts[f"r{inner[1]}_ecg_occurrences"] += 1

    def json_record(self, obj):
        if not isinstance(obj, dict):
            self.corrupt_record()
            return
        if "marker" in obj or obj.get("type") == "marker":
            self.marker(obj)
            return
        if obj.get("type") == "command_tx":
            return
        if "chunk" in obj or obj.get("event") == "notify":
            value = obj.get("chunk") if "chunk" in obj else obj.get("hex")
            route = obj.get("uuid") or obj.get("char")
            try:
                if not isinstance(value, str) or len(value) > 2 * MAX_CHUNK_BYTES:
                    raise ValueError("invalid raw hex")
                payload = bytes.fromhex(value)
            except ValueError:
                self.counts["bad_chunk"] += 1
                if isinstance(route, str) and route and len(route) <= 128:
                    self.discard_route(route.lower(), "bad_chunk")
                else:
                    self.retire_routes("unknown_route")
                return
            self.chunk(route, payload)
        elif "frame" in obj or obj.get("event") == "frame":
            # These may be mirrors or assertion-only records, never wire proof.
            self.counts["explicit_frame_rows_ignored"] += 1

    def finish(self):
        # Idempotent retirement, including errors and remaining fragments.
        self.retire_routes("capture_end")
        if "conflict" in self.cohort or self.cohort == "mixed_or_unverified_wire_history_start":
            self.counts["firmware_provenance_conflicted_members"] = 1


def read_member(stream, suffix, *, wire_observer=None, wire_frame_observer=None):
    """Read one independent capture member.

    wire_observer(route, inner) retains its legacy all-CRC-occurrence contract.
    wire_frame_observer(route, ReassembledFrame) includes checked envelope
    direction metadata. Count only inbound as inbound—not as peer authentication.
    Unknown/outbound observations remain available for forensic compatibility.
    Neither observer receives assertion-only frame mirrors.
    """
    audit = MemberAudit(wire_observer=wire_observer,
                       wire_frame_observer=wire_frame_observer)
    if suffix == ".strapcap":
        for kind, channel, _, payload in compact_capture.records_from_stream(stream, strict=True):
            if kind == compact_capture.CHUNK:
                audit.chunk(channel, payload)
            elif kind == compact_capture.FRAME:
                audit.counts["explicit_frame_rows_ignored"] += 1
            elif kind == compact_capture.MARKER:
                try:
                    obj = json.loads(payload)
                    if isinstance(obj, dict):
                        audit.marker(obj)
                    else:
                        audit.corrupt_record()
                except (ValueError, UnicodeError):
                    audit.corrupt_record()
    else:
        # No temporary output files. The ZIP member's CRC is checked on EOF.
        with io.TextIOWrapper(stream, encoding="utf-8", errors="strict") as lines:
            for line in lines:
                if not line.strip():
                    continue
                try:
                    obj = json.loads(line)
                except ValueError:
                    audit.corrupt_record()
                    continue
                audit.json_record(obj)
    audit.finish()
    return audit


INCOMPLETE_KEYS = (
    "read_errors", "corrupt_lines", "bad_chunk", "missing_or_invalid_route",
    "route_limit_rejections", "bad_wire_frames", "dropped_wire_bytes",
    "partial_wire_bytes",
)


def summarize_offset_histograms(histograms):
    """Compute per-offset bit masks, bit frequencies, and constancy class.

    Classifies each offset strictly by observed wire distribution without
    assigning physiological or protocol semantics to opaque bytes.
    """
    summaries = {}
    for offset, counts in histograms.items():
        if not counts:
            summaries[str(offset)] = {
                "classification": "empty",
                "distinct_count": 0,
                "min": None,
                "max": None,
                "or_mask": 0,
                "and_mask": 0,
                "varying_bits": 0,
                "bit_counts": [0] * 8,
            }
            continue
        or_mask = 0
        and_mask = 0xFF
        bit_counts = [0] * 8
        for value, freq in counts.items():
            or_mask |= value
            and_mask &= value
            for bit in range(8):
                if (value >> bit) & 1:
                    bit_counts[bit] += freq
        if len(counts) == 1:
            only_val = next(iter(counts))
            classification = "constant_zero" if only_val == 0 else "constant_nonzero"
        else:
            classification = "variable"
        summaries[str(offset)] = {
            "classification": classification,
            "distinct_count": len(counts),
            "min": min(counts),
            "max": max(counts),
            "or_mask": or_mask,
            "and_mask": and_mask,
            "varying_bits": or_mask ^ and_mask,
            "bit_counts": bit_counts,
        }
    return summaries


def audit_archive(path):
    totals = Counter()
    cohorts = {}
    histograms = {offset: Counter() for offset in OFFSETS}
    with zipfile.ZipFile(path, "r") as archive:
        for info in archive.infolist():
            suffix = Path(info.filename).suffix.lower()
            if info.is_dir() or suffix not in (".jsonl", ".strapcap"):
                continue
            totals["capture_members"] += 1
            if not info.file_size:
                totals["empty_members"] += 1
                continue
            try:
                with archive.open(info, "r") as stream:
                    result = read_member(stream, suffix)
            except (OSError, ValueError, UnicodeError, RuntimeError, zipfile.BadZipFile):
                # Do not merge partial results from an unreadable member.
                totals["read_errors"] += 1
                continue
            totals["members_read"] += 1
            totals.update(result.counts)
            cohort = cohorts.setdefault(result.cohort, Counter())
            cohort["members_read"] += 1
            cohort.update(result.counts)
            for offset in OFFSETS:
                histograms[offset].update(result.histograms[offset])
    return {
        "scope": "ZIP JSONL and compact members; CRC-verified wire occurrences of all directions, not authenticated band origin",
        "static_writer_reference": {"firmware": "50.41.1.0", "sha256": SOURCE_IMAGE_SHA256,
                                    "comparison_only": True, "record_provenance_verified": False},
        "reference_spectral_grid": reference_grid_metadata(),
        "reference_record_layout": reference_layout_metadata(),
        "reference_ipa_revision_groups": ipa_revision_group_metadata(),
        "reference_ipa_legacy_types": ipa_legacy_type_metadata(),
        "reference_ipa_extended_types": ipa_extended_type_metadata(),
        "reference_ipa_imu_layout": ipa_imu_layout_metadata(),
        "reference_ipa_realtime_steps": realtime_steps_metadata(),
        "reference_ipa_sensor_dispatch": sensor_dispatch_metadata(),
        "reference_config_summary": reference_config_summary_metadata(),
        "totals": dict(totals),
        "firmware_marker_cohorts": {key: dict(value) for key, value in sorted(cohorts.items())},
        "target_byte_histograms": {str(k): dict(v) for k, v in histograms.items()},
        "offset_bit_summaries": summarize_offset_histograms(histograms),
        "complete": not any(totals[k] for k in INCOMPLETE_KEYS),
        "has_firmware_provenance_conflicts": totals["firmware_provenance_conflicted_members"] > 0,
        "has_v18_evidence": totals["v18_occurrences"] > 0,
    }


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archives", nargs="+", type=Path)
    args = parser.parse_args(argv)
    results = []
    for path in dict.fromkeys(p.resolve() for p in args.archives):
        try:
            report = audit_archive(path)
        except (OSError, ValueError, zipfile.BadZipFile) as exc:
            report = {"complete": False, "has_v18_evidence": False, "error": type(exc).__name__}
        results.append({"archive": path.name, **report})
    print(json.dumps(results, indent=2, sort_keys=True))
    return 0 if all(r["complete"] and r["has_v18_evidence"] for r in results) else 2


if __name__ == "__main__":
    raise SystemExit(main())
