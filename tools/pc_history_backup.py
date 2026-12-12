"""Offline, read-only PC history backup preflight for STRAP Gen5.

Reads original Windows Bridge notification bytes, NOT decoded mirrors.
Verifies complete START/END windows and stores every scoped archived frame.
Creates a durable raw log copy, a SQLite research archive, and a chunk-only
JSONL export for future native import validation. Never transmits BLE commands
or authorizes trim; a successful backup is NOT an iOS database import receipt.
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys

sys.path.insert(0, str(Path.cwd()))
from whoop.framing import GEN5_PROFILE, parse_frame
from whoop.gatt import GEN5
from whoop.records import decode_v18
from whoop.windows_bridge import PendingAckTracker

MAX_FILE = 32 * 1024 * 1024
MAX_LINE = 1024 * 1024
MAX_BURST = 8192
ARCHIVED = {0x2F, 0x30, 0x32, 0x36}
EXCLUDED = {0x23, 0x24, 0x26, 0x28, 0x2B, 0x31, 0x33}
CHANNELS = {GEN5.cmd_from.lower(), GEN5.events.lower(), GEN5.data.lower()}


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_bounded(path):
    with path.open("rb") as fp:
        data = fp.read(MAX_FILE + 1)
    if not data or len(data) > MAX_FILE or not data.endswith(b"\n"):
        raise ValueError("Empty, oversize or incomplete capture")
    return data


def audit(data):
    buffers = {}
    bursts = []
    active = None
    prior = {}
    end_repeats = 0
    total_frames = 0
    tx = {}
    hello = None
    send_ok = False
    send_confirmed = False
    start_marker = end_marker = False
    source_fields = {}
    tracker = PendingAckTracker()
    nonprotocol_chunks = 0

    for line in data.splitlines():
        if len(line) > MAX_LINE:
            raise ValueError("Oversized JSONL record")
        row = json.loads(line)
        if not isinstance(row, dict) or end_marker:
            raise ValueError("Invalid row or bytes after session_end")
        kind = row.get("type")
        if kind == "marker":
            mark = row.get("marker")
            if mark == "session_start":
                if start_marker:
                    raise ValueError("Multiple sessions are not a single source")
                start_marker = True
                source_fields = {k: row.get(k) for k in ("model", "firmware", "hardware")}
            elif mark == "session_end":
                end_marker = True
            continue
        if not start_marker:
            raise ValueError("Missing session_start")
        if kind == "command_tx":
            op, seq = row["opcode"], row["seq"]
            wire = bytes.fromhex(row["frame"])
            inner = parse_frame(wire, GEN5_PROFILE)
            if (inner is None or wire[4:6] != b"\x00\x01" or len(inner) < 3
                    or tuple(inner[:3]) != (0x23, seq, op)):
                raise ValueError("Command identity/CRC mismatch")
            if seq in tx:
                raise ValueError("Ambiguous reused command sequence")
            tx[seq] = op
            if op == 22:
                if active is not None:
                    raise ValueError("New history request inside open burst")
                send_ok = False
            continue
        if kind != "chunk":
            continue  # asserted parsed mirrors never count as wire evidence
        uuid = str(row.get("uuid", "")).lower()
        raw = bytes.fromhex(row["chunk"])
        if not raw or row.get("len") != len(raw):
            raise ValueError("Invalid notification length")
        if uuid not in CHANNELS:
            if uuid == GEN5.memfault.lower() or uuid.startswith("00002a37"):
                nonprotocol_chunks += 1
                continue
            raise ValueError("Unclassified notification characteristic")
        buf = buffers.setdefault(uuid, bytearray())
        buf.extend(raw)
        while len(buf) >= 8:
            if (buf[0] != 0xAA or buf[1] != 1 or buf[4:6] != b"\x01\x00"
                    or not GEN5_PROFILE.header_valid(buf)):
                raise ValueError("Invalid Gen5 header; no resynchronization allowed")
            declared = int.from_bytes(buf[2:4], "little")
            if declared < 8 or declared % 4 or declared + 8 > 65535:
                raise ValueError("Invalid frame size")
            total = declared + 8
            if len(buf) < total:
                break
            wire = bytes(buf[:total])
            del buf[:total]
            inner = parse_frame(wire, GEN5_PROFILE)
            if not inner:
                raise ValueError("Invalid complete-frame CRC")
            total_frames += 1
            if uuid == GEN5.cmd_from.lower() and inner[0] == 0x24:
                ack = tracker.on_command_response(inner)
                if ack and ack.is_success and tx.get(ack.origin_seq) == ack.opcode:
                    if ack.opcode == 145 and ack.hello_info:
                        if hello is not None:
                            raise ValueError("Multiple successful HELLOs in one capture")
                        hello = ack.hello_info
                    elif ack.opcode == 22:
                        send_ok = True
                        send_confirmed = True
                    elif ack.opcode == 20:
                        if active is not None:
                            raise ValueError("Aborted open history burst")
                        send_ok = False
                continue
            if uuid != GEN5.data.lower():
                continue
            typ = inner[0]
            if typ == 0x31 and len(inner) >= 3 and inner[2] == 1:
                if not send_ok or active is not None:
                    raise ValueError("Uncorrelated or nested history START")
                active = {"start": wire, "frames": []}
            elif typ == 0x31 and len(inner) >= 3 and inner[2] == 2:
                if len(inner) < 21:
                    raise ValueError("Short HISTORY_END")
                count = int.from_bytes(inner[9:13], "little")
                token = inner[13:21].hex()
                if active is None:
                    if not send_ok or prior.get(token) != count:
                        raise ValueError("Unscoped or inconsistent END marker")
                    end_repeats += 1
                    continue
                rows = active["frames"]
                if token in prior or not 0 < count <= MAX_BURST:
                    raise ValueError("Reused token or invalid declared count")
                if count != len(rows) or len({r[0] for r in rows}) != count:
                    raise ValueError("Declared count/distinct-frame mismatch")
                kinds = Counter(r[0][0] for r in rows)
                revisions = Counter(r[0][1] for r in rows if r[0][0] == 47)
                records = [r[0] for r in rows if r[0][0] == 47]
                if any(len(r) < 13 or not int.from_bytes(r[7:11], "little") for r in records):
                    raise ValueError("Invalid historical record identity")
                v18 = [r for r in records if r[1] == 18]
                if any(len(r) != 112 or decode_v18(r) is None for r in v18):
                    raise ValueError("Invalid V18 structural decode")
                indices = [int.from_bytes(r[3:7], "little") for r in records]
                contiguous = all(b == a + 1 for a, b in zip(indices, indices[1:]))
                active.update(end=wire, token=token, declared=count,
                              types=dict(kinds), revisions=dict(revisions),
                              record_indices_contiguous=contiguous)
                bursts.append(active)
                prior[token] = count
                active = None
            elif typ in ARCHIVED:
                if active is None or len(active["frames"]) >= MAX_BURST:
                    raise ValueError("Unscoped archived frame or burst limit exceeded")
                active["frames"].append((inner, wire))
            elif typ not in EXCLUDED:
                raise ValueError(f"Unclassified data route type {typ:#x}")
    if not start_marker or not end_marker or active is not None or any(buffers.values()):
        raise ValueError("Incomplete session, open burst or fragmented tail")
    if not hello or not send_confirmed or not bursts:
        raise ValueError("Missing correlated HELLO/SEND or complete burst")
    if hello["firmware_version"] != source_fields["firmware"]:
        raise ValueError("Firmware identity mismatch")
    return {
        "source": {**source_fields, "serial_redacted": hello["serial_redacted"]},
        "input_sha256": sha(data), "input_bytes": len(data),
        "crc_valid_frames": total_frames, "repeated_end_markers": end_repeats,
        "nonprotocol_chunks_preserved": nonprotocol_chunks,
        "bursts": bursts,
    }


def durable_write(path, data):
    with path.open("xb") as fp:
        fp.write(data)
        fp.flush()
        os.fsync(fp.fileno())
    if path.read_bytes() != data:
        raise OSError("Backup readback mismatch")


def bundle(input_path, output_dir):
    data = read_bounded(input_path)
    result = audit(data)
    output_dir.mkdir(parents=True, exist_ok=False)
    original = output_dir / "original.log"
    durable_write(original, data)
    db_path = output_dir / "research-history.sqlite"
    con = sqlite3.connect(db_path)
    try:
        con.execute("PRAGMA journal_mode=DELETE")
        con.execute("PRAGMA synchronous=FULL")
        con.executescript("""
            CREATE TABLE source(identity TEXT NOT NULL, input_sha256 TEXT NOT NULL);
            CREATE TABLE bursts(token TEXT PRIMARY KEY, declared INTEGER NOT NULL,
                                start_wire BLOB NOT NULL, end_wire BLOB NOT NULL);
            CREATE TABLE frames(token TEXT NOT NULL REFERENCES bursts(token),
                                ordinal INTEGER NOT NULL, inner BLOB NOT NULL,
                                wire BLOB NOT NULL, sha256 TEXT NOT NULL,
                                PRIMARY KEY(token, ordinal));
        """)
        con.execute("PRAGMA foreign_keys=ON")
        con.execute("INSERT INTO source VALUES (?,?)",
                    (json.dumps(result["source"], sort_keys=True), result["input_sha256"]))
        for burst in result["bursts"]:
            token = burst["token"]
            con.execute("INSERT INTO bursts VALUES (?,?,?,?)",
                        (token, burst["declared"], burst["start"], burst["end"]))
            con.executemany("INSERT INTO frames VALUES (?,?,?,?,?)",
                            ((token, i, inner, wire, sha(wire))
                             for i, (inner, wire) in enumerate(burst["frames"])))
        con.commit()
    finally:
        con.close()
    # Reopen the committed DB. Compare every original wire frame, not just row counts.
    con = sqlite3.connect(db_path)
    try:
        if con.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise OSError("SQLite integrity check failed")
        if con.execute("PRAGMA foreign_key_check").fetchall():
            raise OSError("SQLite foreign-key integrity failed")
        if con.execute("SELECT identity,input_sha256 FROM source").fetchall() != [
                (json.dumps(result["source"], sort_keys=True), result["input_sha256"])]:
            raise OSError("SQLite source readback mismatch")
        for burst in result["bursts"]:
            if con.execute("SELECT declared,start_wire,end_wire FROM bursts WHERE token=?",
                           (burst["token"],)).fetchall() != [
                    (burst["declared"], burst["start"], burst["end"])]:
                raise OSError("SQLite burst boundary readback mismatch")
            rows = con.execute("SELECT inner,wire,sha256 FROM frames WHERE token=? ORDER BY ordinal",
                               (burst["token"],)).fetchall()
            expected = [(i, w, sha(w)) for i, w in burst["frames"]]
            if rows != expected:
                raise OSError("SQLite content readback mismatch")
        expected_total = sum(b["declared"] for b in result["bursts"])
        if con.execute("SELECT COUNT(*) FROM frames").fetchone()[0] != expected_total:
            raise OSError("SQLite frame count mismatch")
    finally:
        con.close()
    # Wire-only JSONL matches the existing replay reader's uuid/chunk schema.
    # Source attribution and native database import still require validation.
    export = b"".join(
        (json.dumps({"uuid": GEN5.data.lower(), "chunk": wire.hex()},
                    separators=(",", ":")) + "\n").encode("ascii")
        for burst in result["bursts"]
        for wire in [burst["start"], *[w for _, w in burst["frames"]], burst["end"]]
    )
    export_path = output_dir / "verified-history.jsonl"
    durable_write(export_path, export)
    manifest = {k: v for k, v in result.items() if k != "bursts"}
    manifest["bursts"] = [{k: v for k, v in b.items() if k not in ("frames", "start", "end", "token")}
                          for b in result["bursts"]]
    manifest.update(
        archived_frames=expected_total,
        backup_verified=True,
        sqlite_sha256=sha(db_path.read_bytes()),
        export_sha256=sha(export),
        native_import_verified=False,
        trim_authorized=False,
    )
    durable_write(output_dir / "manifest.json",
                  (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode("utf-8"))
    return manifest


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--input", required=True, type=Path)
    p.add_argument("--outdir", required=True, type=Path,
                   help="New private directory; existing directories are never overwritten")
    args = p.parse_args()
    manifest = bundle(args.input, args.outdir)
    print(json.dumps(manifest, indent=2, sort_keys=True))
    print("OFFLINE BACKUP VERIFIED. Native import and trim remain blocked.")


if __name__ == "__main__":
    main()
