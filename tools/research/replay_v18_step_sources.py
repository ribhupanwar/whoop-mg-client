"""Aggregate-only counter comparisons on verified Gen5 V18 wire occurrences.

The reference writer defines two layouts. Each ZIP member and BLE route is
independent. No reconstruction across resets, source switches or missing time.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import struct
import zipfile

from tools.v18_relationship_audit import INCOMPLETE_KEYS, decode_history_start_wire, read_member


def source(marker, alternate):
    if marker == 0x10:
        return "software_primary"
    if marker == 0:
        return "hardware_primary" if alternate == 0 else "inconsistent"
    return "unsupported"


def gait(code):
    return {0: "unknown", 1: "walk", 2: "run", 255: "sentinel"}.get(code, "other")


class Comparison:
    def __init__(self):
        self.previous = {}
        self.counts = Counter()

    def observe(self, route, inner):
        if len(inner) != 112 or inner[:2] != b"\x2f\x12":
            raise ValueError("Expected a verified V18 record")
        index, second = struct.unpack_from("<II", inner, 3)
        primary, period, alternate, code, marker = struct.unpack_from("<HHHBB", inner, 49)
        mode = source(marker, alternate)
        out = self.counts
        out["records"] += 1
        out["records_" + mode] += 1
        if mode in ("inconsistent", "unsupported"):
            self.previous.pop(route, None)
            return
        out[mode + "_gait_" + gait(code)] += 1
        if mode == "software_primary" and alternate == 0:
            out["software_alternate_zero"] += 1

        before = self.previous.get(route)
        self.previous[route] = (index, second, mode, primary, alternate, code, period)
        if before is None:
            return
        i, t, prev_mode, p, a, prev_code, prev_period = before
        if index != i + 1 or second != t + 1:
            out["discontinuities"] += 1
            return
        if mode != prev_mode:
            out["source_switches"] += 1
            return
        dp, da = primary - p, alternate - a
        if dp < 0 or da < 0:
            out[mode + "_decreases"] += 1
            return
        out[mode + "_pairs"] += 1
        if dp > 6:
            out[mode + "_above_six"] += 1
        if code == prev_code == 0 and period == prev_period and 0 < period <= 255 and dp == da == 0:
            out[mode + "_flat_unknown_same_period"] += 1
        if mode != "software_primary":
            return
        if da > 6:
            out["software_alternate_above_six"] += 1
        if dp == da:
            group = "same_delta"
        elif dp == 0:
            group = "hardware_only_increased"
        elif da == 0:
            group = "software_only_increased"
        else:
            group = "both_increased_unequally"
        out[group] += 1
        out[group + "_end_" + gait(code)] += 1


class Member:
    """Keep member-level counts separate from same-route, bounded transfers."""
    def __init__(self):
        self.all_rows = Comparison()
        self.active = {}
        self.completed = {}

    def observe(self, route, inner):
        if inner[:1] == b"\x31":
            previous = self.active.pop(route, None)
            header = decode_history_start_wire(inner)
            if header:
                self.active[route] = (header["firmware"], Comparison())
            elif previous and len(inner) == 24 and inner[2] == 2:
                firmware, comparison = previous
                out = self.completed.setdefault(firmware, Counter())
                out["closed_transfers"] += 1
                out.update(comparison.counts)
        elif len(inner) == 112 and inner[:2] == b"\x2f\x12":
            self.all_rows.observe(route, inner)
            if route in self.active:
                self.active[route][1].observe(route, inner)


def audit(path):
    totals = Counter()
    wire = Counter()
    cohorts = {}
    closed = {}
    with zipfile.ZipFile(path) as archive:
        members = [i for i in archive.infolist() if not i.is_dir() and i.file_size
                   and Path(i.filename).suffix.lower() in (".strapcap", ".jsonl")]
        if len({i.filename for i in members}) != len(members):
            raise ValueError("Duplicate capture member")
        if sum(i.file_size for i in members) > 16 * 1024**3:
            raise ValueError("Input exceeds audit limit")
        for info in members:
            member = Member()
            comparison = member.all_rows
            with archive.open(info) as stream:
                result = read_member(stream, Path(info.filename).suffix.lower(),
                                     wire_observer=member.observe)
            if any(result.counts[k] for k in INCOMPLETE_KEYS):
                raise ValueError("Incomplete capture or invalid wire data")
            if result.counts["v18_occurrences"] != comparison.counts["records"]:
                raise ValueError("Inconsistent V18 record accounting")
            wire.update(result.counts)
            for version, counts in member.completed.items():
                closed.setdefault(version, Counter()).update(counts)
            if comparison.counts:
                totals.update(comparison.counts)
                cohorts.setdefault(result.cohort, Counter()).update(comparison.counts)
    if not totals["records"]:
        raise ValueError("No verified V18 records")
    unscoped = totals["records"] - sum(c["records"] for c in closed.values())
    return {"capture_members_read": len(members), "wire_crc_verified": wire["wire_crc_verified"],
            "bad_wire_frames": wire["bad_wire_frames"], "occurrences": dict(totals),
            "by_member_cohort": {k: dict(v) for k, v in cohorts.items()},
            "by_closed_transfer_firmware": {k: dict(v) for k, v in closed.items()},
            "records_outside_closed_transfers": unscoped,
            "deduplicated": False, "sport_assignment": False}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("zip_path")
    print(json.dumps(audit(parser.parse_args().zip_path), indent=2, sort_keys=True))
