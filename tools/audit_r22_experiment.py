"""Read-only replay of one guarded MG R22 experiment JSONL.

Verify original CRC-protected command and notification frames. Phase markers
supply boundaries and an estimated band epoch only, never proof of effective
policy. Compare archived bodies and distinct sensor identities across phases.
This tool has no BLE dependency and does not send commands or modify captures.
"""
from __future__ import annotations

import argparse
from collections import Counter
from hashlib import sha256
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
from whoop.framing import FrameReassembler, parse_frame, OUTBOUND_MARKER
from whoop.data_range import decode_data_range_response
from whoop.r22_reference_policy import MASTER_KEY, PIP_KEY, V8_KEY, PREFERENCE_ORDER

SUFFIX = "-cce1-4033-93ce-002d5875f58a"
COMMAND = "fd4b0003" + SUFFIX
DATA = "fd4b0005" + SUFFIX
EVENTS = "fd4b0004" + SUFFIX
KEYS = {key.encode().ljust(32, b"\0"): key for key in (
    MASTER_KEY, PIP_KEY, V8_KEY, *(f"enable_r22_v{v}_packets" for v in PREFERENCE_ORDER))}
MASTER_SEQUENCE = [(128, 2), (120, 1), (128, 1), (120, 2), (128, 2), (128, 2)]


class ExperimentAudit:
    def __init__(self, max_archived=20000):
        if max_archived <= 0:
            raise ValueError("max_archived must be positive")
        self.max_archived = max_archived
        self.stage = "outside"
        self.readers = {}
        self.pending = {}
        self.seen_requests = set()
        self.master_events = []
        self.readbacks = Counter()
        self.problems = Counter()
        self.inbound_frames = 0
        self.archived = {p: [] for p in ("baseline", "enabled")}
        self.types = {p: Counter() for p in self.archived}
        self.records = {p: set() for p in self.archived}
        self.identities = {}
        self.conflicts = set()
        self.cutoff = None
        self.enable_at_window = False
        self.restored_at_marker = False
        # Supplemental wire evidence, not a durable import receipt.
        self.history_generation = Counter()
        self.history_ends = {p: Counter() for p in self.archived}
        self.last_end = {}
        self.end_repeats = Counter()
        self.range_pending = {}
        self.range_seen = set()
        self.ranges = []
        self.range_issues = Counter()
        self.history_result_requests = 0

    def retire(self):
        for reader in self.readers.values():
            if reader.pending:
                self.problems["abandoned_partial_bytes"] += reader.pending
        self.readers.clear()
        if self.range_pending:
            self.range_issues["unanswered_range_requests"] += len(self.range_pending)
            self.range_pending.clear()
        if self.pending:
            self.problems["unanswered_policy_commands"] += len(self.pending)
            self.pending.clear()

    def marker(self, row):
        name, phase = row.get("marker"), row.get("phase")
        if name == "r22_peek_start" and phase in self.archived:
            expected, target = ("preflight", "baseline") if phase == "baseline" else ("wait", "enabled")
        elif name == "r22_peek_end" and phase in self.archived:
            expected, target = ("baseline", "between") if phase == "baseline" else ("enabled", "restore")
        elif name == "session_start":
            expected, target = "outside", "preflight"
        elif name == "r22_enabled_window":
            expected, target = "between", "wait"
            cutoff = row.get("cutoff_estimated_unix")
            if type(cutoff) is int and 1 <= cutoff <= 0xFFFFFFFF:
                self.cutoff = cutoff
            else:
                self.problems["invalid_estimated_cutoff"] += 1
            self.enable_at_window = self.master_events == MASTER_SEQUENCE[:3]
        elif name == "r22_restore_end":
            expected, target = "restore", "restored"
            self.restored_at_marker = self.master_events == MASTER_SEQUENCE
        elif name == "session_end":
            expected, target = "restored", "done"
        else:
            return
        if self.stage != expected:
            self.problems["phase_order"] += 1
        self.retire()
        self.stage = target
        if target == "baseline" and self.master_events != MASTER_SEQUENCE[:1]:
            self.problems["unverified_original_master"] += 1

    def command(self, row):
        try:
            raw = bytes.fromhex(row["frame"])
            inner = parse_frame(raw)
        except (KeyError, TypeError, ValueError):
            inner = None
        if (inner is None or raw[4:6] != OUTBOUND_MARKER or len(inner) < 4
                or inner[0] != 35 or inner[1] != row.get("seq") or inner[2] != row.get("opcode")):
            self.problems["bad_command_frame"] += 1
            return
        op, seq = inner[2], inner[1]
        if op == 23:
            # A nontrimming experiment cannot issue HISTORY_RESULT.
            self.history_result_requests += 1
            self.problems["unexpected_history_result_request"] += 1
            return
        if op == 34:
            if (self.stage in ("outside", "done") or len(inner) != 4 or inner[3] != 0
                    or seq in self.range_seen or len(self.range_seen) >= 32):
                self.range_issues["unqualified_range_request"] += 1
                return
            self.range_seen.add(seq)
            self.range_pending[seq] = self.stage
            return
        if op not in (120, 128):
            return
        key = KEYS.get(inner[4:36])
        value = None
        if op == 120 and len(inner) == 68 and inner[36] in (48, 49, 50) and not any(inner[37:]):
            value = inner[36] - 48
        if (inner[3] != 1 or key is None or (op == 128 and len(inner) != 36)
                or (op == 120 and (key != MASTER_KEY or value is None))):
            self.problems["unqualified_policy_request"] += 1
            return
        token = (op, seq)
        if token in self.seen_requests:
            self.problems["reused_policy_request"] += 1
            return
        self.seen_requests.add(token)
        if (key == MASTER_KEY and self.stage not in ("preflight", "between", "restore")
                or key != MASTER_KEY and self.stage != "preflight"):
            self.problems["policy_request_outside_expected_phase"] += 1
            return
        self.pending[token] = (key, value)

    def range_response(self, inner):
        seq, status = inner[3], inner[4]
        if self.range_pending.get(seq) != self.stage:
            self.range_issues["uncorrelated_range_response"] += 1
            return
        if status == 2:
            return  # PENDING is not a snapshot
        self.range_pending.pop(seq)
        if status != 1:
            self.range_issues["range_not_successful"] += 1
            return
        body = inner[5:]
        decoded = (decode_data_range_response(body)
                   if len(body) == 67 and not any(body[65:]) else None)
        if (decoded is None or decoded.total_pages <= 0 or
                any(p >= decoded.total_pages for p in
                    (decoded.read_page, decoded.write_page, decoded.trim_page))):
            self.range_issues["unqualified_range_body"] += 1
            return
        self.ranges.append({
            "stage": self.stage, "read_page": decoded.read_page,
            "write_page": decoded.write_page, "trim_page": decoded.trim_page,
            "wrap_count": decoded.wrap_count, "total_pages": decoded.total_pages,
            "pages_behind": decoded.pages_behind,
            "newest_at_or_after_estimated_cutoff": None,
            "_newest_unix": decoded.newest_unix,
        })

    def response(self, inner):
        if len(inner) >= 5 and inner[0] in (36, 38) and inner[2] == 34:
            self.range_response(inner)
            return
        if len(inner) < 5 or inner[0] not in (36, 38) or inner[2] not in (120, 128):
            return
        op = inner[2]
        request = self.pending.pop((op, inner[3]), None)
        body = inner[5:]
        if (request is None or inner[4] != 1 or len(body) not in (65, 67)
                or body[0] != 1 or KEYS.get(body[1:33]) != request[0]
                or body[33] not in (48, 49, 50) or any(body[34:])
                or (op == 120 and body[33] - 48 != request[1])):
            self.problems["unqualified_policy_response"] += 1
            return
        key, value = request[0], body[33] - 48
        self.readbacks["get" if op == 128 else "set_ack"] += 1
        if key == MASTER_KEY:
            allowed = {"preflight": {(128, 2)}, "between": {(120, 1), (128, 1)},
                       "restore": {(120, 2), (128, 2)}}
            if (op, value) not in allowed.get(self.stage, set()):
                self.problems["policy_response_outside_expected_phase"] += 1
            self.master_events.append((op, value))

    def data(self, inner):
        phase = self.stage
        if phase not in self.archived:
            return
        self.types[phase][inner[0]] += 1
        if inner[0] == 49 and len(inner) >= 3:
            if inner[2] == 1:
                self.history_generation[phase] += 1
            elif inner[2] == 2:
                if len(inner) < 21:
                    self.problems["short_history_end"] += 1
                    return
                count = int.from_bytes(inner[9:13], "little")
                key = (inner[13:21], count)
                ends = self.history_ends[phase]
                if key not in ends and len(ends) >= self.max_archived:
                    self.problems["history_end_tracking_limit"] += 1
                    return
                ends[key] += 1
                current = (key, self.history_generation[phase])
                if self.last_end.get(phase) == current:
                    self.end_repeats[phase] += 1
                self.last_end[phase] = current
            return
        if inner[0] not in (47, 48, 50):
            return
        self.history_generation[phase] += 1
        if len(self.archived[phase]) >= self.max_archived:
            self.problems["archive_tracking_limit"] += 1
            return
        digest = sha256(inner).digest()
        self.archived[phase].append(digest)
        if inner[0] != 47 or len(inner) < 2 or inner[1] not in (18, 22):
            return
        if len(inner) != (112 if inner[1] == 18 else 176):
            self.problems["invalid_r18_r22_shape"] += 1
            return
        identity = (inner[1], int.from_bytes(inner[3:7], "little"),
                    int.from_bytes(inner[7:11], "little"), int.from_bytes(inner[11:13], "little"))
        if not identity[2] or identity[3] >= 32768:
            self.problems["invalid_r18_r22_identity"] += 1
            return
        self.records[phase].add((identity, digest))
        if self.identities.setdefault(identity, digest) != digest:
            self.conflicts.add(identity)

    def ingest(self, row):
        if "marker" in row:
            self.marker(row)
        elif row.get("type") == "command_tx":
            self.command(row)
        elif "chunk" in row:
            uuid = str(row.get("uuid", "")).lower()
            if uuid not in (COMMAND, DATA, EVENTS):
                return
            try:
                raw = bytes.fromhex(row["chunk"])
            except (TypeError, ValueError):
                self.problems["bad_chunk_hex"] += 1
                self.retire()
                return
            reader = self.readers.setdefault(uuid, FrameReassembler())
            before_bad, before_dropped = reader.bad_frames, reader.dropped_bytes
            frames = reader.feed_with_metadata(raw)
            self.problems["reassembly_bad_frames"] += reader.bad_frames - before_bad
            self.problems["reassembly_dropped_bytes"] += reader.dropped_bytes - before_dropped
            for frame in frames:
                if frame.wire_direction != "inbound":
                    self.problems["non_inbound_wire"] += 1
                    continue
                self.inbound_frames += 1
                if uuid == COMMAND:
                    self.response(frame.inner)
                elif uuid == DATA:
                    self.data(frame.inner)

    def summary(self):
        self.retire()
        issues = {k: v for k, v in self.problems.items() if v}
        complete = (self.stage == "done" and not issues and self.enable_at_window
                    and self.restored_at_marker and self.master_events == MASTER_SEQUENCE)
        fresh = Counter()
        for identity, digest in self.records["enabled"] - self.records["baseline"]:
            if self.cutoff is not None and identity[2] >= self.cutoff and identity not in self.conflicts:
                fresh[identity[0]] += 1
        repeated = bool(self.archived["baseline"]) and self.archived["baseline"] == self.archived["enabled"]
        outcome = ("inconclusive_integrity_or_lifecycle" if not complete else
                   "inconclusive_conflicting_record_identity" if self.conflicts else
                   "r22_observed_after_estimated_cutoff" if fresh[22] else
                   "new_r18_after_estimated_cutoff_no_r22" if fresh[18] else
                   "inconclusive_stale_history_replay" if repeated else
                   "inconclusive_no_new_qualified_r18_r22")
        end_sets = {p: set(v) for p, v in self.history_ends.items()}
        ranges = []
        for snapshot in self.ranges:
            entry = {k: v for k, v in snapshot.items() if k != "_newest_unix"}
            if self.cutoff is not None and snapshot["_newest_unix"] is not None:
                entry["newest_at_or_after_estimated_cutoff"] = snapshot["_newest_unix"] >= self.cutoff
            ranges.append(entry)
        return {"outcome": outcome, "complete_experiment_evidence": complete,
                "stored_master_enable_confirmed": complete and self.enable_at_window,
                "stored_master_restoration_confirmed": complete and self.restored_at_marker,
                "master_control_sequence": self.master_events,
                "verified_policy_responses": dict(self.readbacks), "inbound_frames": self.inbound_frames,
                "archived_observations": {p: len(v) for p, v in self.archived.items()},
                "packet_types_by_phase": {p: dict(v) for p, v in self.types.items()},
                "exact_ordered_archive_replay": repeated,
                "distinct_r18_r22_by_phase": {p: len(v) for p, v in self.records.items()},
                "conflicting_sensor_identities": len(self.conflicts),
                "new_distinct_at_or_after_estimated_cutoff": dict(fresh),
                "estimated_cutoff_present": self.cutoff is not None,
                "band_clock_alignment_verified": False, "effective_policy_verified": False,
                "history_end_by_phase": {p: {
                    "observations": sum(v.values()), "distinct_count_token_pairs": len(v),
                    "declared_counts": sorted({key[1] for key in v}),
                    "repeats_without_intervening_archive_or_start": self.end_repeats[p],
                } for p, v in self.history_ends.items()},
                "same_observed_end_count_token_set": bool(end_sets["baseline"])
                    and end_sets["baseline"] == end_sets["enabled"],
                "history_result_requests": self.history_result_requests,
                "range_snapshots": ranges, "range_issues": dict(self.range_issues),
                "physical_cursor_advancement_verified": False,
                "problems": issues}


def audit_lines(lines, *, max_archived=20000):
    audit = ExperimentAudit(max_archived)
    for line in lines:
        try:
            row = json.loads(line)
        except (ValueError, TypeError):
            row = None
        if not isinstance(row, dict):
            audit.problems["invalid_json_row"] += 1
            audit.retire()
        else:
            audit.ingest(row)
    return audit.summary()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path)
    args = parser.parse_args()
    with args.capture.open(encoding="utf-8") as source:
        print(json.dumps(audit_lines(source), indent=2))


if __name__ == "__main__":
    main()
