#!/usr/bin/env python3
"""Offline capture-to-archive reconciliation. Never assign an unproven device.

The input is a standalone, locally extracted diagnostic SQLite snapshot and
capture tree. Every independently CRC-verified non-V18 sensor or unfamiliar-type frame is stored
byte-for-byte in a NEW private evidence ledger, including unsupported layouts.
Exact archived payloads are compared using the full revision identity. Matching
anchors nominate candidates; they do not authorize attribution of other frames.
No production DB, BLE, or physiological consumer is modified.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import sqlite3
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

from tools.replay_production_archive import validate_revision_frame
from whoop.revision_verification import CaptureReplay, classify_frame

SENSOR_TYPES = frozenset((0x28, 0x2B, 0x2F, 0x33, 0x34))
CONTROL_TYPES = frozenset((0x23, 0x24, 0x25, 0x26, 0x30, 0x31, 0x32, 0x36, 0x38))
SCHEMA = """
CREATE TABLE payload (
  digest TEXT PRIMARY KEY, packet_type INTEGER NOT NULL, selector INTEGER,
  epoch INTEGER, subsec INTEGER, sequence INTEGER, raw BLOB NOT NULL,
  qualified INTEGER NOT NULL, match_state TEXT NOT NULL
) WITHOUT ROWID;
CREATE TABLE occurrence (
  capture_sha256 TEXT NOT NULL, ordinal INTEGER NOT NULL, digest TEXT NOT NULL,
  PRIMARY KEY(capture_sha256, ordinal), FOREIGN KEY(digest) REFERENCES payload(digest)
) WITHOUT ROWID;
CREATE TABLE capture (
  digest TEXT PRIMARY KEY, file_path TEXT NOT NULL, bytes INTEGER NOT NULL,
  registered_source TEXT, candidate_source TEXT, anchor_count INTEGER NOT NULL,
  identity_status TEXT NOT NULL
) WITHOUT ROWID;
CREATE INDEX payload_identity ON payload(selector, epoch, subsec, sequence);
"""


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def identity(inner: bytes) -> tuple[int, int, int, int]:
    return (inner[1], int.from_bytes(inner[7:11], "little"),
            int.from_bytes(inner[11:13], "little"),
            int.from_bytes(inner[3:7], "little"))


def match_payload(inner: bytes, rows: list[tuple[str, bytes]]) -> tuple[str, str | None]:
    """Exact matches are evidence only for the matched record.

    Only V21's documented identical-body live/history copies are equivalent.
    Timestamp/sequence matches without payload equality are not attribution.
    """
    matching = set()
    for source, payload in rows:
        payload = bytes(payload)
        exact = payload == inner
        cross = (len(inner) >= 2 and inner[1] == 21 and len(payload) == len(inner)
                 and {payload[0], inner[0]} == {0x2B, 0x2F}
                 and payload[1:] == inner[1:])
        if source and (exact or cross):
            matching.add(source)
    if len(matching) > 1:
        return "ambiguous_source", None
    if len(matching) == 1:
        source = next(iter(matching))
        # Even with one exact match, a contradictory same-source payload
        # must be visible rather than silently treating the identity as clean.
        for row_source, payload in rows:
            payload = bytes(payload)
            if row_source == source and payload != inner:
                equivalent = (inner[1] == 21 and len(payload) == len(inner)
                              and {payload[0], inner[0]} == {0x2B, 0x2F}
                              and payload[1:] == inner[1:])
                if not equivalent:
                    return "payload_conflict", None
        return "matched", source
    return ("payload_conflict" if rows else "no_archive_identity"), None


def source_candidate(registered: str | None, anchors: dict[str, set],
                     ambiguous: bool) -> tuple[str, str | None]:
    """Do not promote an overlap-based candidate to verified ownership."""
    if ambiguous or len(anchors) > 1:
        return "ambiguous", None
    if registered:
        if anchors and registered not in anchors:
            return "registry_conflict", None
        return "durable_registry", None
    if len(anchors) == 1:
        source, keys = next(iter(anchors.items()))
        if len(keys) >= 3 and len({k[1] for k in keys}) >= 2:
            return "candidate_needs_review", source
    return "unattributed", None


class ByteCensus:
    """All observed positions of bounded sensor layouts; never infer field units.

    The private raw ledger/archive retains full payloads even for shapes that
    exceed the histogram budget. Statistics are occurrence-based.
    """

    def __init__(self):
        self.layouts = {}
        self.offsets = 0
        self.skipped = Counter()
        self.v18_unknown = {str(i): Counter() for i in (24, 26, 27, 32, 97)}
        self.v18_relations = Counter()

    def observe(self, inner: bytes, revision: int | None):
        key = f"0x{inner[0]:02X}/R{revision}/len{len(inner)}"
        if key not in self.layouts:
            if len(self.layouts) >= 128 or self.offsets + len(inner) > 65536:
                self.skipped[key] += 1
                return
            self.layouts[key] = [0, [0] * len(inner)]
            self.offsets += len(inner)
        entry = self.layouts[key]
        entry[0] += 1
        mask = entry[1]
        for i, value in enumerate(inner):
            mask[i] |= 1 << value
        if inner[0] == 0x2F and revision == 18 and len(inner) == 112:
            for offset, counts in self.v18_unknown.items():
                counts[inner[int(offset)]] += 1
            equal = bool(inner[24] & 0x40) == bool(inner[28] & 0x40)
            self.v18_relations[f"inner24_bit6_vs_inner28_bit6:{'equal' if equal else 'different'}"] += 1
            equal = ((inner[27] >> 5) & 3) == ((inner[73] >> 4) & 3)
            self.v18_relations[f"inner27_bits56_vs_inner73_bits45:{'equal' if equal else 'different'}"] += 1
            rr = "rr_declared" if 1 <= inner[15] <= 4 else "rr_not_declared_or_invalid"
            psnr = "both_psnr_sentinel" if inner[100] == 128 and inner[101] == 128 else "other_psnr"
            for offset, group in ((32, inner[32] == 255), (97, inner[97] == 0)):
                self.v18_relations[f"inner{offset}:{int(group)}:{rr}:{psnr}"] += 1

    def report(self, output: Path) -> dict:
        detailed = {}
        summary = {}
        for key, (count, masks) in sorted(self.layouts.items()):
            details = [
                {"offset": i, "min": (m & -m).bit_length() - 1, "max": m.bit_length() - 1,
                 "distinct_values": m.bit_count(), "observed_value_mask_hex": f"{m:064x}"}
                for i, m in enumerate(masks)
            ]
            detailed[key] = {"frames": count, "offsets": details}
            summary[key] = {"frames": count, "positions": len(masks),
                            "constant_positions": sum(m.bit_count() == 1 for m in masks),
                            "varying_positions": sum(m.bit_count() > 1 for m in masks),
                            "all_zero_positions": sum(m == 1 for m in masks)}
        (output / "byte-evidence.json").write_text(
            json.dumps(detailed, separators=(",", ":"), sort_keys=True), encoding="utf-8")
        return {"layouts": summary, "skipped_layout_occurrences": dict(self.skipped),
                "v18_unknown_value_counts": {k: dict(v) for k, v in self.v18_unknown.items()},
                "v18_relationship_counts": dict(self.v18_relations),
                "semantics_inferred": False}


def audit(archive: Path, capture_root: Path, output: Path) -> dict:
    archive = archive.resolve(strict=True)
    capture_root = capture_root.resolve(strict=True)
    output = output.resolve()
    if output == archive or output.is_relative_to(capture_root) or output.exists():
        raise ValueError("Use a NEW output directory outside the input capture tree.")
    if any(Path(str(archive) + suffix).exists() for suffix in ("-wal", "-shm")):
        raise ValueError("Provide a standalone SQLite snapshot without sidecars.")
    files = sorted(p for p in capture_root.rglob("*.jsonl")
                   if p.is_file() and not p.is_symlink() and p.stat().st_size)
    if not files:
        raise ValueError("No nonempty captures.")
    names = Counter(p.name for p in files)
    before = sha256_file(archive)
    output.mkdir(parents=True, exist_ok=False)
    db = sqlite3.connect(archive.as_uri() + "?mode=ro&immutable=1", uri=True)
    ledger = sqlite3.connect(str(output / "raw-evidence.sqlite"))
    try:
        db.execute("PRAGMA query_only=ON")
        ledger.executescript(SCHEMA)
        tables = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        if "revision_evidence" not in tables:
            raise ValueError("Snapshot does not contain revision_evidence.")
        registry = {}
        if "capture_inventory" in tables:
            registry = dict(db.execute("SELECT filename,source FROM capture_inventory WHERE source IS NOT NULL"))
        packets = Counter()
        byte_census = ByteCensus()
        provenance = Counter()
        selectors = Counter()
        capture_status = Counter()
        match_counts = Counter()
        rejection = Counter()
        unknown_shapes = Counter()
        read_errors = 0
        repeated_files = 0
        crc_failures = 0
        dropped_bytes = 0
        corrupt_lines = 0
        seen_files = set()
        for number, file in enumerate(files, 1):
            file_sha = sha256_file(file)
            if file_sha in seen_files:
                repeated_files += 1
                continue
            seen_files.add(file_sha)
            replay = CaptureReplay()
            try:
                replay.ingest_file(file)
            except OSError:
                read_errors += 1
                continue
            crc_failures += replay.crc_rejected_frames + replay.bad_frames()
            dropped_bytes += replay.dropped_bytes()
            corrupt_lines += replay.corrupt_lines + replay.bad_hex_lines
            anchors = defaultdict(set)
            ambiguous = False
            registered = registry.get(file.name) if names[file.name] == 1 else None
            with ledger:
                for ordinal, frame in enumerate(replay.frames):
                    if frame.synthetic or not frame.crc_validated or not frame.crc_verified:
                        label = "synthetic" if frame.synthetic else ("asserted_only" if frame.crc_validated else "rejected")
                        provenance[label] += 1
                        continue
                    inner = frame.inner
                    provenance["wire_crc_verified"] += 1
                    if not inner:
                        packets["empty"] += 1
                        continue
                    packet = inner[0]
                    packets[f"0x{packet:02X}"] += 1
                    rev, spec, reason = classify_frame(inner)
                    if rev is not None:
                        selectors[f"0x{packet:02X}/R{rev}"] += 1
                    # Known control/event families remain in the raw archive;
                    # preserve unfamiliar packet types as opaque evidence too.
                    if packet in CONTROL_TYPES:
                        continue
                    byte_census.observe(inner, rev)
                    # V18 already has a dedicated 1 Hz table. All V18 bytes
                    # remain in the original capture; this ledger covers the
                    # other sensor layouts, including unknown revisions.
                    if packet == 0x2F and rev == 18 and len(inner) == 112:
                        continue
                    qualified = False
                    state = "opaque_unqualified"
                    key = (None, None, None, None)
                    if packet in (0x2B, 0x2F) and len(inner) >= 13:
                        valid, why = validate_revision_frame(inner)
                        if valid and rev is not None:
                            qualified = True
                            key = identity(inner)
                            rows = db.execute(
                                "SELECT source,payload FROM revision_evidence "
                                "WHERE revision=? AND epoch=? AND subsec=? AND sequence=?", key
                            ).fetchall()
                            state, source = match_payload(inner, rows)
                            if source:
                                anchors[source].add(key)
                            if state in ("ambiguous_source", "payload_conflict"):
                                ambiguous = True
                        else:
                            rejection[why or "unqualified"] += 1
                    if not qualified:
                        unknown_shapes[f"0x{packet:02X}/R{rev}/len{len(inner)}"] += 1
                    digest = hashlib.sha256(inner).hexdigest()
                    ledger.execute(
                        "INSERT OR IGNORE INTO payload VALUES(?,?,?,?,?,?,?,?,?)",
                        (digest, packet, rev, key[1], key[2], key[3], inner, int(qualified), state))
                    ledger.execute("INSERT INTO occurrence VALUES(?,?,?)", (file_sha, ordinal, digest))
                    match_counts[state] += 1
                status, candidate = source_candidate(registered, anchors, ambiguous)
                ledger.execute("INSERT INTO capture VALUES(?,?,?,?,?,?,?)",
                               (file_sha, str(file.relative_to(capture_root)), file.stat().st_size,
                                registered, candidate, sum(map(len, anchors.values())), status))
                capture_status[status] += 1
            if number % 250 == 0:
                print(f"Processed {number}/{len(files)} capture files", flush=True)
        rows = {}
        for revision, status, count in ledger.execute(
                "SELECT selector,match_state,COUNT(*) FROM payload WHERE qualified=1 "
                "GROUP BY selector,match_state"):
            rows.setdefault(str(revision), {})[status] = count
        identity_rows = {}
        for revision, total, no_match, conflict in ledger.execute("""
            SELECT selector, COUNT(*), SUM(matched=0 AND conflicted=0), SUM(conflicted>0)
            FROM (
              SELECT selector,epoch,subsec,sequence,
                MAX(match_state='matched') AS matched,
                MAX(match_state IN ('ambiguous_source','payload_conflict')) AS conflicted
              FROM payload WHERE qualified=1 GROUP BY selector,epoch,subsec,sequence
            ) GROUP BY selector
        """):
            identity_rows[str(revision)] = {"distinct_identities_ignoring_source": total,
                "identities_without_archive_match": no_match,
                "identities_with_ambiguity_or_conflict": conflict}
        report = {
            "mode": "private_raw_evidence_and_identity_audit",
            "files_examined": len(files), "duplicate_capture_files": repeated_files,
            "read_errors": read_errors, "crc_or_reassembly_failures": crc_failures,
            "dropped_bytes": dropped_bytes, "corrupt_lines": corrupt_lines,
            "packet_types_wire_verified": {**{"0x33": 0, "0x34": 0}, **dict(packets)},
            "crc_provenance": dict(provenance), "revision_selectors": dict(selectors),
            "capture_identity_status": dict(capture_status),
            "frame_match_status": dict(match_counts),
            "revision_validation_rejections": dict(rejection),
            "unique_payloads_by_revision": rows, "identity_coverage": identity_rows,
            "unqualified_or_nonrevision_shapes": dict(unknown_shapes),
            "retained_unique_sensor_payloads": ledger.execute("SELECT COUNT(*) FROM payload").fetchone()[0],
            "retained_sensor_occurrences": ledger.execute("SELECT COUNT(*) FROM occurrence").fetchone()[0],
            "source_attribution_promoted": 0,
            "byte_census": byte_census.report(output),
            "native_backfill_or_consumer_execution": False,
            "original_database_unchanged": sha256_file(archive) == before,
        }
        if not report["original_database_unchanged"]:
            raise RuntimeError("Input snapshot changed during audit.")
        (output / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True), encoding="utf-8")
        return report
    finally:
        ledger.close()
        db.close()


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--archive", type=Path, required=True)
    p.add_argument("--capture-root", type=Path, required=True)
    p.add_argument("--out-dir", type=Path, required=True)
    args = p.parse_args()
    report = audit(args.archive, args.capture_root, args.out_dir)
    print(json.dumps(report, indent=2, sort_keys=True))
    return int(bool(report["read_errors"]))


if __name__ == "__main__":
    raise SystemExit(main())
