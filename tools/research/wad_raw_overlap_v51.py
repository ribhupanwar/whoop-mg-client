"""Private raw-capture workout overlap census. No classifier or device inference."""
from __future__ import annotations
import argparse
from bisect import bisect_right
from collections import Counter
import csv
from datetime import datetime, timezone, timedelta
import hashlib
import io
import json
from pathlib import Path
import re
import stat
import struct
import sys
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from tools.protocol_census import StrictGen5Reassembler
from whoop import compact_capture

Q = 32768
FORMATS = (".jsonl", ".strapcap")
COLUMNS = ("Workout start time", "Workout end time", "Cycle timezone")
MAX_MATCH_ROWS = 2000000


def need(ok, message):
    if not ok:
        raise ValueError(message)


def epoch(value, zone):
    value, zone = value.strip(), zone.strip().upper()
    need(re.fullmatch(r"20\d\d-\d\d-\d\d \d\d:\d\d:\d\d", value), "timestamp syntax")
    dt = datetime.strptime(value, "%Y-%m-%d %H:%M:%S")
    m = re.fullmatch(r"(?:UTC)?([+-])(\d\d):(\d\d)", zone)
    if zone in ("UTC", "Z"):
        off = 0
    else:
        need(m is not None, "numeric timezone required")
        h, n = int(m[2]), int(m[3])
        need(h <= 14 and n < 60 and (h < 14 or n == 0), "timezone range")
        off = (h * 60 + n) * (-1 if m[1] == "-" else 1)
    return int(dt.replace(tzinfo=timezone(timedelta(minutes=off))).timestamp())


def member_ok(info, limit):
    need(not info.is_dir() and stat.S_IFMT(info.external_attr >> 16) in (0, stat.S_IFREG),
         "member type")
    need(not info.flag_bits & 1 and 0 < info.file_size <= limit, "member bound")


def intervals(archive, columns):
    matches = [i for i in archive.infolist() if i.filename == "workouts.csv"]
    need(len(matches) == 1 and len(set(columns)) == 3, "workout CSV identity")
    member_ok(matches[0], 2 * 1024**2)
    with archive.open(matches[0]) as stream:
        reader = csv.DictReader(io.TextIOWrapper(stream, encoding="utf-8-sig", newline=""), strict=True)
        fields = reader.fieldnames or []
        need(len(set(fields)) == len(fields) and all(x in fields for x in columns), "CSV columns")
        rows = []
        for r in reader:
            need(None not in r and all(v is not None for v in r.values()), "ragged CSV")
            a, b, z = (r[k] for k in columns)
            start, end = epoch(a, z), epoch(b, z)
            need(0 < end - start <= 86400 and len(rows) < 512, "interval bound")
            rows.append((start * Q, end * Q))
    rows.sort()
    need(rows and all(a[1] <= b[0] for a, b in zip(rows, rows[1:])), "overlapping/empty intervals")
    need(sum(b-a for a,b in rows) <= 31 * 86400 * Q, "duration bound")
    return rows


def route(value):
    s = str(value or "").lower()
    for n in ("0003", "0004", "0005"):
        k = "fd4b" + n
        if s == k or s.startswith(k + "-") or s.startswith(k + "_"):
            return k
    return None


def json_records(stream):
    while True:
        line = stream.readline(2 * 1024**2 + 1)
        if not line:
            return
        need(len(line) <= 2 * 1024**2, "capture line bound")
        if not line.strip():
            continue
        try:
            obj = json.loads(line)
        except (ValueError, UnicodeError):
            yield "broken", None, None
            continue
        if not isinstance(obj, dict):
            yield "broken", None, None
            continue
        if "marker" in obj or obj.get("type") == "marker":
            yield "boundary", None, None
            continue
        if obj.get("type") == "command_tx" or obj.get("event") in ("command_tx", "write", "tx"):
            yield "ignored", None, None
            continue
        if isinstance(obj.get("frame"), dict) or obj.get("event") == "frame" or "inner_hex" in obj:
            yield "mirror", None, None
            continue
        data = obj.get("chunk")
        if data is None and obj.get("event") == "notify":
            data = obj.get("hex")
        if data is None:
            continue
        r = route(obj.get("uuid") or obj.get("char"))
        if not r:
            yield "unscoped", None, None
            continue
        try:
            need(isinstance(data, str), "wire hex type")
            yield "chunk", r, bytes.fromhex(data)
        except ValueError:
            yield "broken", None, None


def compact_records(stream):
    for kind, channel, _, data in compact_capture.records_from_stream(stream, strict=True):
        if kind == compact_capture.MARKER:
            yield "boundary", None, None
        elif kind == compact_capture.FRAME:
            yield "mirror", None, None
        elif kind == compact_capture.CHUNK:
            r = route(channel)
            yield ("chunk", r, data) if r else ("unscoped", None, None)


def qualify(body):
    if len(body) != 1232:
        return False
    if body[13:20] != bytes((4,100,0,100,0,3,0)) or body[620:632] != bytes((100,0,100,0,5,2,0,0,0,0,0,0)):
        return False
    return all(v not in (-32768, 32767)
               for off in (20,220,420,632,832,1032)
               for v in struct.unpack_from("<100h", body, off))


def scan_records(records, ivs, *, observe_r21=None):
    ends = [b for _, b in ivs]
    counts, reassemblers, groups = Counter(), {}, {}
    touched, qualified = set(), set()
    segment = 0

    def retire():
        for parser in reassemblers.values():
            counts["wire_crc_or_length_failures"] += parser.rejected
            counts["unsupported_formats"] += parser.unsupported_formats
            counts["wire_dropped_bytes"] += parser.dropped_bytes
            counts["incomplete_wire_tail_bytes"] += len(parser._buffer)
        reassemblers.clear()

    for kind, r, data in records:
        if kind != "chunk":
            counts[kind + "_records"] += 1
            if kind in ("boundary", "broken"):
                retire()
                segment += 1
            continue
        counts["scoped_wire_chunks"] += 1
        parser = reassemblers.setdefault(r, StrictGen5Reassembler())
        for body in parser.feed(data):
            counts["crc_verified_frames"] += 1
            if body[:2] not in (b"\x2b\x15", b"\x2f\x15"):
                continue
            counts["r21_wire_occurrences"] += 1
            if observe_r21 is not None:
                observe_r21(body)
            counts["r21_live_occurrences" if body[0] == 43 else "r21_historical_occurrences"] += 1
            if len(body) < 13:
                counts["r21_bad_header"] += 1
                continue
            seq, unix, sub = struct.unpack_from("<IIH", body, 3)
            if sub >= Q:
                counts["r21_bad_header"] += 1
                continue
            tick = unix * Q + sub
            i = bisect_right(ends, tick)
            # One nominal second may intersect more than one reference interval.
            overlap = []
            while i < len(ivs) and ivs[i][0] < tick + Q:
                overlap.append(i)
                i += 1
            if not overlap:
                counts["r21_outside_positive_intervals"] += 1
                continue
            touched.update(overlap)
            counts["r21_overlapping_occurrences"] += 1
            need(counts["r21_overlapping_occurrences"] <= MAX_MATCH_ROWS, "matched row cap")
            if len(overlap) != 1 or not (ivs[overlap[0]][0] <= tick and tick + Q <= ivs[overlap[0]][1]):
                counts["r21_partial_boundary_occurrences"] += 1
                continue
            key = (segment, r, overlap[0], unix)
            # No raw sample retention in report; same transport-neutral body
            # may appear repeatedly. Different bodies in one route-second conflict.
            digest = hashlib.sha256(body[1:]).digest()
            item = (digest, seq, sub, qualify(body))
            old = groups.get(key)
            if old is None and key not in groups:
                groups[key] = item
            elif old == item:
                counts["equivalent_duplicate_occurrences"] += 1
            else:
                groups[key] = None
    retire()

    last = None
    run = 0
    for key, item in sorted(groups.items()):
        seg, r, i, unix = key
        if item is None or not item[3]:
            counts["conflicted_route_seconds" if item is None else "rejected_profile_route_seconds"] += 1
            last, run = None, 0
            continue
        _, seq, sub, _ = item
        counts["qualified_route_blocks"] += 1
        qualified.add(i)
        continuous = last == (seg, r, i, unix-1, (seq-1) & 0xffffffff, sub)
        run = run+1 if continuous else 1
        counts["longest_route_run_blocks"] = max(counts["longest_route_run_blocks"], run)
        if run % 10 == 0:
            counts["disjoint_10_block_route_windows"] += 1
        last = (seg, r, i, unix, seq, sub)
    return counts, touched, qualified


def digest_file(handle):
    h = hashlib.sha256()
    for block in iter(lambda: handle.read(1024**2), b""):
        h.update(block)
    handle.seek(0)
    return h.hexdigest()


def audit(whoop_path, diag_path, columns=COLUMNS):
    with open(whoop_path, "rb") as w, open(diag_path, "rb") as d:
        hashes = {"vendor_zip_sha256": digest_file(w), "diagnostics_zip_sha256": digest_file(d)}
        with zipfile.ZipFile(w) as wz, zipfile.ZipFile(d) as dz:
            ivs = intervals(wz, columns)
            files = [x for x in dz.infolist() if x.filename.startswith("captures/") and
                     Path(x.filename).suffix.lower() in FORMATS and x.file_size > 0]
            need(files and len(files) <= 10000 and len({x.filename for x in files}) == len(files), "capture inventory")
            need(sum(x.file_size for x in files) <= 8 * 1024**3, "capture corpus bound")
            selected, scanned, failed, totals = Counter(), Counter(), Counter(), Counter()
            touched, qualified = set(), set()
            for info in files:
                fmt = Path(info.filename).suffix.lower()
                selected[fmt] += 1
                try:
                    member_ok(info, 512 * 1024**2)
                    with dz.open(info) as stream:
                        records = compact_records(stream) if fmt == ".strapcap" else json_records(stream)
                        c, t, q = scan_records(records, ivs)
                    scanned[fmt] += 1
                except (OSError, ValueError, UnicodeError, zipfile.BadZipFile, RuntimeError, EOFError, zlib.error):
                    failed[fmt] += 1
                    continue
                longest = max(totals["longest_route_run_blocks"], c["longest_route_run_blocks"])
                totals.update(c)
                totals["longest_route_run_blocks"] = longest
                touched.update(t)
                qualified.update(q)
            complete = not failed and not any(totals[k] for k in (
                "broken_records", "wire_crc_or_length_failures", "unsupported_formats",
                "wire_dropped_bytes", "incomplete_wire_tail_bytes"))
            return {"format": "STRAP_WAD_RAW_OVERLAP_V51", "input_hashes": hashes,
                    "vendor_workouts": len(ivs), "selected_nonempty_files": dict(selected),
                    "replayed_files": dict(scanned), "failed_files": dict(failed),
                    "strict_selected_streams_clean": complete,
                    "workouts_with_any_timestamp_overlap": len(touched),
                    "workouts_with_qualified_route_blocks": len(qualified),
                    "counts": dict(totals),
                    "scope": "Wire CRC verified in recognized inbound capture routes only. Timestamp overlap uses embedded acquisition header, not receipt clock. Occurrences and route/capture-local retrospective runs, not device-attributed or globally deduplicated records. No cross-file stitching, rest labels, classifier or accuracy."}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("vendor_zip")
    p.add_argument("diagnostics_zip")
    p.add_argument("--columns", nargs=3, default=COLUMNS)
    args = p.parse_args()
    try:
        result = audit(args.vendor_zip, args.diagnostics_zip, args.columns)
    except (OSError, ValueError, UnicodeError, zipfile.BadZipFile, RuntimeError, EOFError, zlib.error):
        p.exit(1, "Raw overlap audit failed; no report emitted. Check inputs locally.\n")
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if result["strict_selected_streams_clean"] else 2


if __name__ == "__main__":
    raise SystemExit(main())
