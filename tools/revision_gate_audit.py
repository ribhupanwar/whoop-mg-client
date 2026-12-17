"""Audit the native revision write predicate without claiming persistence.

Mirrors HistoryDatabase.validateRevisionFrame (source pinned in the companion
research report). Only independently CRC-verified, non-synthetic observations with the
Gen5 inbound marker enter the primary gate totals. Explicit-only mirrors and rejected CRC rows
are reported separately. Non-V18 revision-bearing routes are the audit scope;
non-revision packet types must never be interpreted as revision selectors.

Usage:
    python tools/revision_gate_audit.py --capture-root DIR [--capture-root DIR...] --recursive
"""

from __future__ import annotations

import argparse
import json
import sys
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

# Match the native switch. Inclusion is write-predicate eligibility only;
# particularly R24 does not establish a verified sensor decoder.
PERSISTABLE_REVISIONS = frozenset({16, 17, 18, 20, 21, 22, 24, 26})
LIVE_PERSISTABLE_REVISIONS = frozenset({16, 17, 21})


def gate(inner: bytes) -> str | None:
    """Return None for native structural acceptance, otherwise native reason."""
    size = len(inner)
    if not 13 <= size <= 4096:
        return f"invalid_length_{size}"

    def u16(offset: int) -> int:
        return int.from_bytes(inner[offset:offset + 2], "little")

    packet, revision = inner[:2]
    epoch = int.from_bytes(inner[7:11], "little")
    subsec = u16(11)
    if subsec >= 32768:
        return f"invalid_subsec_{subsec}"
    if packet == 0x2B:
        if revision not in LIVE_PERSISTABLE_REVISIONS:
            return f"unsupported_live_revision_{revision}"
    elif packet == 0x2F:
        if revision not in PERSISTABLE_REVISIONS:
            return f"unsupported_historical_revision_{revision}"
    else:
        return f"unsupported_packet_type_0x{packet:02X}"

    if revision == 16:
        if size != 1572 or inner[1571] != 0 or u16(24) > 500 or inner[1526] > 11:
            return "r16_invalid_structure"
    elif revision == 17:
        if size != 228 or inner[226] != 0 or inner[227] != 0 or u16(24) > 100:
            return "r17_invalid_structure"
        if packet == 0x2B:
            return None if epoch > 0 or u16(24) > 0 else "r17_control_or_zero_timestamp"
    elif revision == 18:
        if size != 112:
            return f"v18_bad_length_{size}"
    elif revision == 20:
        if size != 2128:
            return f"v20_bad_length_{size}"
        if any(inner[18 + index * 422] > 50 for index in range(5)):
            return "v20_invalid_structure"
    elif revision == 21:
        if size != 1232:
            return f"v21_bad_length_{size}"
        accel, gyro = u16(16), u16(622)
        if accel > 100:
            return f"v21_accel_count_gt_100_{accel}"
        if gyro > 100:
            return f"v21_gyro_count_gt_100_{gyro}"
        if accel == 0 and gyro == 0:
            return "v21_both_counts_zero"
    elif revision == 22:
        if size != 176:
            return f"v22_bad_length_{size}"
    elif revision == 24:
        if size not in (24, 112):
            return f"v24_bad_length_{size}"
    elif revision == 26:
        if size != 76:
            return f"v26_bad_length_{size}"
    if epoch == 0:
        prefix = "r" if revision in (16, 17) else "v"
        return f"{prefix}{revision}_zero_timestamp"
    return None


def dedicated_imu_layout_comparison(inner: bytes) -> dict[str, str] | None:
    """Compare two unqualified count spans; never choose a sensor decoder.

    The input is an already CRC-validated padded Gen5 inner. A shape match
    requires nonzero total counts and exactly the expected four-byte alignment.
    A longer opaque tail is distinct from an exact match, not invalid wire data.
    No sample words, inferred units or timestamps are returned.
    """
    if not inner or inner[0] not in (0x33, 0x34):
        return None
    result = {}
    for count_offset in (16, 20):
        start = count_offset + 4
        name = f"inner_count_{count_offset}_{count_offset + 2}"
        if len(inner) < start:
            result[name] = "truncated_header"
            continue
        if len(inner) > 65520 or len(inner) % 4:
            result[name] = "invalid_padded_length"
            continue
        accel = int.from_bytes(inner[count_offset:count_offset + 2], "little")
        gyro = int.from_bytes(inner[count_offset + 2:start], "little")
        if not (accel or gyro):
            result[name] = "zero_counts"
            continue
        end = start + 6 * (accel + gyro)
        aligned = (end + 3) & ~3
        result[name] = ("exact_span" if aligned == len(inner) else
                        "span_overflow" if aligned > len(inner) else "opaque_suffix")
    return result


class GateAudit:
    """Observation census, not unique seconds, source attribution or DB rows."""

    def __init__(self, minimum_band_epoch: int | None = None):
        if minimum_band_epoch is not None and not 1 <= minimum_band_epoch <= 0xFFFFFFFF:
            raise ValueError("minimum_band_epoch must be a positive UInt32 band epoch")
        self.minimum_band_epoch = minimum_band_epoch
        self.r22_window_counts = defaultdict(Counter)
        self.r22_tag_shapes = Counter()
        self.r22_window_exclusions = defaultdict(Counter)
        self.abandoned_partial_bytes = 0
        self.abandoned_partial_by_reason = Counter()
        self.accepted = Counter()
        self.rejected = Counter()
        self.reasons = defaultdict(Counter)
        self.subsec_max = defaultdict(int)
        self.subsec_over = Counter()
        self.inner_types = defaultdict(Counter)
        self.non_revision_transports = Counter()
        self.provenance = Counter()
        self.excluded_revision_provenance = defaultdict(Counter)
        self.verified_by_route = Counter()
        self.verified_wire_directions = Counter()
        self.excluded_revision_direction = defaultdict(Counter)
        self.v18_excluded = 0
        self.missing_revision_selector = 0
        self.dedicated_imu_shapes = defaultdict(Counter)
        self.dedicated_imu_layout_results = defaultdict(Counter)
        self.dedicated_imu_exclusions = defaultdict(Counter)

    def _observe_r22_window(self, frame, provenance: str, direction: str) -> None:
        inner = frame.inner
        if len(inner) < 2 or inner[0] != 0x2F or inner[1] not in (18, 22):
            return
        revision = inner[1]
        excluded = self.r22_window_exclusions[revision]
        if provenance != "independently_crc_verified":
            excluded[provenance] += 1
            return
        if direction != "inbound":
            excluded[f"direction_{direction}"] += 1
            return
        if getattr(frame, "characteristic", None) != "fd4b0005_data":
            excluded["non_data_characteristic"] += 1
            return
        reason = gate(inner)
        if reason is not None:
            excluded[reason] += 1
            return
        counts = self.r22_window_counts[revision]
        counts["structurally_accepted_observations"] += 1
        if self.minimum_band_epoch is None:
            window = "cutoff_not_supplied"
        elif int.from_bytes(inner[7:11], "little") < self.minimum_band_epoch:
            window = "before_cutoff"
        else:
            window = "at_or_after_cutoff"
        counts[window] += 1
        if revision == 22:
            self.r22_tag_shapes[f"tag_{inner[13]}/subversion_{inner[14]}/{window}"] += 1

    def observe(self, frame):
        inner = frame.inner
        if frame.synthetic:
            provenance = "synthetic"
        elif not frame.crc_validated:
            provenance = "crc_rejected"
        elif not frame.crc_verified:
            provenance = "asserted_only"
        else:
            provenance = "independently_crc_verified"
        self.provenance[provenance] += 1
        direction = getattr(frame, "wire_direction", None) or "unavailable"
        if provenance == "independently_crc_verified":
            self.verified_wire_directions[direction] += 1
        self._observe_r22_window(frame, provenance, direction)
        if inner and inner[0] in (0x33, 0x34):
            packet = f"0x{inner[0]:02X}"
            if provenance != "independently_crc_verified":
                self.dedicated_imu_exclusions[packet][provenance] += 1
            elif direction != "inbound":
                self.dedicated_imu_exclusions[packet][f"direction_{direction}"] += 1
            elif getattr(frame, "characteristic", None) != "fd4b0005_data":
                self.dedicated_imu_exclusions[packet]["non_data_characteristic"] += 1
            else:
                comparison = dedicated_imu_layout_comparison(inner)
                exact = [name for name, status in comparison.items() if status == "exact_span"]
                shape = "both" if len(exact) == 2 else exact[0] + "_only" if exact else "neither"
                self.dedicated_imu_shapes[packet][shape] += 1
                for name, status in comparison.items():
                    self.dedicated_imu_layout_results[packet][f"{name}:{status}"] += 1
        if not inner or inner[0] not in (0x2F, 0x2B):
            if inner and provenance == "independently_crc_verified" and direction == "inbound":
                self.non_revision_transports[f"0x{inner[0]:02X}"] += 1
            return
        if len(inner) < 2:
            self.missing_revision_selector += 1
            return
        revision = inner[1]
        if provenance != "independently_crc_verified":
            self.excluded_revision_provenance[revision][provenance] += 1
            return
        if direction != "inbound":
            self.excluded_revision_direction[revision][direction] += 1
            return
        if revision == 18:
            self.v18_excluded += 1
            return
        packet = f"0x{inner[0]:02X}"
        self.inner_types[revision][packet] += 1
        self.verified_by_route[f"{packet}/R{revision}/{len(inner)}"] += 1
        if len(inner) >= 13:
            subsec = int.from_bytes(inner[11:13], "little")
            self.subsec_max[revision] = max(self.subsec_max[revision], subsec)
            if subsec >= 32768:
                self.subsec_over[revision] += 1
        reason = gate(inner)
        if reason is None:
            self.accepted[revision] += 1
        else:
            self.rejected[revision] += 1
            self.reasons[revision][reason] += 1

    def summary(self, *, files: int, files_read: int) -> dict:
        return {
            "scope": "non-V18 revision observations; native write predicate only, not actual persistence",
            "files": files,
            "files_read": files_read,
            "files_unreadable": files - files_read,
            "accepted": dict(self.accepted),
            "rejected": dict(self.rejected),
            "reasons": {k: dict(v) for k, v in self.reasons.items()},
            "maxSubsec": dict(self.subsec_max),
            "subsec_over": dict(self.subsec_over),
            "innerTypes": {k: dict(v) for k, v in self.inner_types.items()},
            "frame_provenance": dict(self.provenance),
            "excluded_revision_provenance": {k: dict(v) for k, v in self.excluded_revision_provenance.items()},
            "verified_revision_shapes": dict(self.verified_by_route),
            "verified_wire_directions": dict(self.verified_wire_directions),
            "excluded_revision_direction": {k: dict(v) for k, v in self.excluded_revision_direction.items()},
            "non_revision_transports": dict(self.non_revision_transports),
            "verified_v18_excluded": self.v18_excluded,
            "missing_revision_selector": self.missing_revision_selector,
            "abandoned_partial_bytes": self.abandoned_partial_bytes,
            "abandoned_partial_by_reason": dict(self.abandoned_partial_by_reason),
            "r22_window_evidence": {
                "scope": "inbound CRC-verified historical data observations; not unique records",
                "minimum_band_epoch": self.minimum_band_epoch,
                "band_clock_alignment_verified": False,
                "effective_policy_verified": False,
                "by_revision": {r: dict(c) for r, c in self.r22_window_counts.items()},
                "r22_tag_subversion_by_window": dict(self.r22_tag_shapes),
                "excluded_observations": {r: dict(c) for r, c in self.r22_window_exclusions.items() if c},
            },
            "dedicated_imu_layout_comparison": {
                "body_schema_verified": False,
                "scope": "CRC-verified inbound data-characteristic observations; shape only",
                "exact_span_matches": {k: dict(v) for k, v in self.dedicated_imu_shapes.items()},
                "layout_results": {k: dict(v) for k, v in self.dedicated_imu_layout_results.items()},
                "excluded_observations": {k: dict(v) for k, v in self.dedicated_imu_exclusions.items()},
            },
        }


def discover(roots, recursive):
    files = []
    for root in roots:
        base = Path(root)
        if base.is_file():
            files.append(base)
        elif base.is_dir():
            files.extend(sorted(base.rglob("*.jsonl") if recursive else base.glob("*.jsonl")))
    return list(dict.fromkeys(f.resolve() for f in files if f.is_file() and f.stat().st_size > 0))


def main(argv=None) -> int:
    from whoop.revision_verification import CaptureReplay

    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--capture-root", action="append", required=True)
    parser.add_argument("--recursive", action="store_true")
    parser.add_argument("--out", default=None)
    parser.add_argument("--minimum-band-epoch", type=int, default=None,
                        help="Explicit band-time cutoff for R18/R22 coverage, not phone receive time")
    args = parser.parse_args(argv)
    files = discover(args.capture_root, args.recursive)
    if args.minimum_band_epoch is not None and not 1 <= args.minimum_band_epoch <= 0xFFFFFFFF:
        parser.error("--minimum-band-epoch must be a positive UInt32 band epoch")
    audit = GateAudit(minimum_band_epoch=args.minimum_band_epoch)
    files_read = 0
    for path in files:
        replay = CaptureReplay()
        try:
            replay.ingest_file(path)
        except OSError:
            continue
        files_read += 1
        audit.abandoned_partial_bytes += replay.abandoned_partial_bytes
        audit.abandoned_partial_by_reason.update(replay.abandoned_partial_by_reason)
        for frame in replay.frames:
            audit.observe(frame)
    result = audit.summary(files=len(files), files_read=files_read)
    print(f"files={len(files)} read={files_read} unreadable={len(files) - files_read}")
    print("CRC-verified inbound native write-predicate results (not persisted rows)")
    print(f"{'rev':>4} {'accepted':>9} {'rejected':>9} {'maxSubsec':>10} {'over':>7}  innerTypes")
    for revision in sorted(set(audit.accepted) | set(audit.rejected)):
        print(f"{revision:>4} {audit.accepted[revision]:>9} {audit.rejected[revision]:>9} "
              f"{audit.subsec_max.get(revision, 0):>10} {audit.subsec_over[revision]:>7}  "
              f"{dict(audit.inner_types[revision])}")
    print("\nrejection reasons")
    for revision in sorted(audit.reasons):
        print(f"  rev {revision}: {dict(audit.reasons[revision])}")
    print(f"\nframe provenance: {result['frame_provenance']}")
    print(f"excluded revision provenance: {result['excluded_revision_provenance']}")
    print(f"verified wire directions: {result['verified_wire_directions']}")
    print(f"excluded revision direction: {result['excluded_revision_direction']}")
    print(f"non-revision-bearing transports (excluded): {result['non_revision_transports']}")
    print(f"R18/R22 window evidence: {result['r22_window_evidence']}")
    print(f"abandoned partial bytes: {result['abandoned_partial_bytes']}")
    print(f"dedicated IMU shape comparison: {result['dedicated_imu_layout_comparison']}")
    if args.out:
        Path(args.out).write_text(json.dumps(result, indent=2), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
