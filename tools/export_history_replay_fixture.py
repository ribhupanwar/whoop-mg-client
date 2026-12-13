#!/usr/bin/env python3
"""Export only report-selected V18 records for offline Swift equality testing."""
from __future__ import annotations

import argparse
import hashlib
import json
from contextlib import closing
from pathlib import Path, PurePosixPath
import shutil
import sqlite3
import struct
import tempfile
import zipfile
import zlib

PINNED_COMMIT = "14ce2a876be24f02520f68956e29fedce015ee84"
DATA_CHANNEL = b"fd4b0005-cce1-4033-93ce-002d5875f58a"
ARCHIVED_TYPES = {0x2F, 0x30, 0x32, 0x36}
EXCLUDED_TYPES = {0x23, 0x24, 0x26, 0x28, 0x2B, 0x33}


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def crc16(data: bytes) -> int:
    crc = 0xFFFF
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = (crc >> 1) ^ (0xA001 if crc & 1 else 0)
    return crc


def original_frames(capture: bytes):
    """Reassemble original data-channel notifications and verify both wire CRCs."""
    require(capture.startswith(b"STRAPC01"), "Unexpected compact capture format.")
    offset = 8
    pending = bytearray()
    while offset < len(capture):
        require(len(capture) - offset >= 16, "Truncated compact capture entry.")
        magic, kind, channel_length, length, _ = struct.unpack_from("<HBBIQ", capture, offset)
        end = offset + 16 + channel_length + length
        require(magic == 0x4353 and kind in (1, 2, 3) and channel_length <= 64
                and length <= 1_048_576 and end + 4 <= len(capture), "Invalid compact capture entry.")
        require(zlib.crc32(capture[offset:end]) == struct.unpack_from("<I", capture, end)[0],
                "Compact capture entry failed CRC.")
        channel_end = offset + 16 + channel_length
        channel = capture[offset + 16:channel_end].lower()
        offset = end + 4
        if kind != 1 or channel != DATA_CHANNEL:
            continue
        pending.extend(capture[channel_end:end])
        while len(pending) >= 8:
            declared, = struct.unpack_from("<H", pending, 2)
            require(pending[:2] == b"\xaa\x01" and 8 <= declared <= 65524 and declared % 4 == 0,
                    "Invalid Gen5 wire envelope.")
            require(crc16(pending[:6]) == struct.unpack_from("<H", pending, 6)[0],
                    "Gen5 header failed CRC.")
            total = declared + 8
            if len(pending) < total:
                break
            payload = bytes(pending[8:total - 4])
            require(zlib.crc32(payload) == struct.unpack_from("<I", pending, total - 4)[0],
                    "Gen5 payload failed CRC.")
            del pending[:total]
            yield payload
    require(not pending, "Truncated Gen5 wire frame.")


def verified_v18_bursts(capture: bytes):
    """Yield V18 records only from START/END-scoped, distinct, count-matched bursts."""
    frames = None
    valid = False
    for frame in original_frames(capture):
        kind = frame[0]
        if kind == 0x31 and len(frame) >= 3:
            if frame[2] == 1:
                valid = frames is None or (valid and not frames)
                frames = []
            elif frame[2] == 2:
                if valid and frames and len(frame) >= 21:
                    expected, = struct.unpack_from("<I", frame, 9)
                    if len(frames) == len(set(frames)) == expected:
                        token = frame[13:21].hex()
                        for payload in frames:
                            if len(payload) == 112 and payload[:2] == b"\x2f\x12":
                                yield token, payload
                frames = None
                valid = False
        elif frames is not None:
            if kind in ARCHIVED_TYPES:
                frames.append(frame)
            elif kind not in EXCLUDED_TYPES:
                valid = False


def selected_candidates(report: dict, count: int) -> dict[tuple[str, str, str], int]:
    require(report["production_decoder_commit"] == PINNED_COMMIT, "Unexpected decoder commit in report.")
    require(not report["capture_errors"], "The report contains capture errors.")
    selected = {}
    indices = set()
    for entry in report["gap_census"]:
        require(entry["reference_unique_full_match"] and not entry["ambiguous_raw_payloads"],
                "The report contains an unresolved or ambiguous index.")
        matching = [
            match for match in entry["matches"]
            if match["reference_full_fields_equal"] and match["source_label_matches"]
            and match["complete_crc_valid_burst"] and match["index"] == entry["index"]
        ]
        require(len(matching) == 1, "Expected one original attributed frame per index.")
        match = matching[0]
        key = (match["capture"], match["token"], match["wire_sha256"])
        require(key not in selected and entry["index"] not in indices, "Duplicate candidate in report.")
        selected[key] = entry["index"]
        indices.add(entry["index"])
    require(count > 0 and len(selected) == count, "Unexpected number of report-selected records.")
    return selected


def export(archive_path: Path, report_path: Path, count: int, scratch: Path | None) -> dict:
    report = json.loads(report_path.read_text(encoding="utf-8-sig"))
    wanted = selected_candidates(report, count)
    require(archive_path.name.casefold() == report["archive"]["name"].casefold(),
            "The supplied archive does not match the report.")
    records = []
    with zipfile.ZipFile(archive_path) as archive, tempfile.TemporaryDirectory(dir=scratch) as directory:
        relevant = {name for name, _, _ in wanted} | {"history.sqlite"}
        members = {}
        for member in archive.infolist():
            name = PurePosixPath(member.filename).name
            if name in {"history.sqlite-wal", "history.sqlite-journal"}:
                raise ValueError("The validation archive must contain a checkpointed SQLite snapshot.")
            if not member.is_dir() and name in relevant:
                require(name not in members, "Duplicate required member in the archive.")
                members[name] = member
        require(members.keys() == relevant, "A report-selected archive member is missing.")
        member = members["history.sqlite"]
        require(f"{member.CRC:08x}" == report["archive"]["db_member_crc32"].lower()
                and member.file_size == report["archive"]["database_bytes"],
                "The SQLite snapshot does not match the report.")
        snapshot = Path(directory).resolve() / "history.sqlite"
        with archive.open(member) as source, snapshot.open("xb") as target:
            shutil.copyfileobj(source, target, length=1024 * 1024)
        with closing(sqlite3.connect(snapshot.as_uri() + "?mode=ro&immutable=1", uri=True)) as db:
            db.execute("PRAGMA query_only = ON")
            checkpoint = db.execute("SELECT device_identifier FROM history_sync_checkpoint WHERE id = 1").fetchone()
            require(bool(checkpoint and checkpoint[0]), "The snapshot lacks a device checkpoint.")
            device = checkpoint[0]
            device_tag = hashlib.sha256(("strap-fixture-device:" + device).encode()).hexdigest()
            for name in sorted(relevant - {"history.sqlite"}):
                member = members[name]
                attribution = db.execute(
                    "SELECT source, source_confidence, file_size FROM capture_inventory WHERE filename = ?",
                    (name,),
                ).fetchone()
                require(bool(attribution and attribution[0] == device and attribution[1] == "explicit_runtime"
                             and attribution[2] in (0, member.file_size)),
                        "A selected capture lacks matching explicit-runtime attribution.")
                require(0 < member.file_size <= 32 * 1024 * 1024, "A selected capture exceeds the replay limit.")
                capture = archive.read(member)
                capture_hash = hashlib.sha256(capture).hexdigest()
                remaining = {key: index for key, index in wanted.items() if key[0] == name}
                for token, payload in verified_v18_bursts(capture):
                    wire_hash = hashlib.sha256(payload).hexdigest()
                    key = (name, token, wire_hash)
                    if key not in remaining:
                        continue
                    index, unix, subsec = struct.unpack_from("<IIH", payload, 3)
                    require(index == remaining[key], "Original frame index differs from the report.")
                    row = db.execute("SELECT payload FROM history_sample WHERE unix = ?", (unix,)).fetchone()
                    require(row is not None, "A required SQLite sample is missing.")
                    stored_json = row[0].decode("utf-8") if isinstance(row[0], bytes) else row[0]
                    header = json.loads(stored_json)["header"]
                    require((header["recordIndex"], header["unix"], header["subsecQ15"]) == (index, unix, subsec),
                            "SQLite sample header differs from the verified original frame.")
                    records.append({
                        "record_index": index,
                        "wire_payload_hex": payload.hex(),
                        "sqlite_sample_json": stored_json,
                        "evidence": {
                            "source_confidence": "explicit_runtime",
                            "checkpoint_device_matches": True,
                            "device_tag_sha256": device_tag,
                            "capture_sha256": capture_hash,
                            "wire_sha256": wire_hash,
                            "compact_crc_verified": True,
                            "gen5_header_and_payload_crc_verified": True,
                            "complete_distinct_burst_count_matched": True,
                        },
                    })
                    del remaining[key]
                    if not remaining:
                        break
                require(not remaining, "A report-selected original frame was absent from its verified burst.")
    require(len(records) == count, "Incomplete fixture.")
    return {"format": "strap-v18-native-replay-v1", "decoder_commit": PINNED_COMMIT,
            "records": sorted(records, key=lambda row: row["record_index"])}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", required=True, type=Path)
    parser.add_argument("--report", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--expected-count", required=True, type=int)
    parser.add_argument("--scratch", type=Path, help="Local folder with enough room for a temporary SQLite copy")
    args = parser.parse_args()
    try:
        result = export(args.archive, args.report, args.expected_count, args.scratch)
        with args.out.open("x", encoding="utf-8", newline="\n") as out:
            json.dump(result, out, separators=(",", ":"))
            out.write("\n")
    except (ValueError, TypeError, KeyError, OSError, sqlite3.Error, zipfile.BadZipFile) as error:
        parser.exit(1, f"Export failed: {error}\n")
    print(f"Wrote {len(result['records'])} private records to {args.out}. No network transfer was made.")


if __name__ == "__main__":
    main()
