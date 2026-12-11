"""Complete CRC-validated packet census over retained BLE captures.

Phase 1 of the byte-coverage audit. This tool does NOT decode physiology. It
reassembles the original notification bytes, verifies BOTH the header CRC16 and
the payload CRC32 of every Gen5 frame, and reports what was actually received:
packet type, record revision, subversion/tag, payload length and GATT route.

Semantics that keep the census honest:

* ``inner[1]`` is only a *record revision* for the data-bearing packet types
  (0x2F HISTORICAL_DATA and 0x2B DATA). On EVENT, METADATA, PUFFIN_EVENTS and
  COMMAND_RESPONSE that byte is a sequence number or a sub-channel. Treating it
  as a revision produces hundreds of phantom revisions and is exactly the
  cross-packet-type confusion this audit must avoid.
* Reassembly is length-driven, never a scan for 0xAA.
* Only rows carrying original wire bytes can be CRC-verified. Bridge ``frame``
  / ``inner_hex`` rows mirror the chunk already processed in the same file and
  are skipped, not counted.
* Header CRC and payload CRC failures are counted and never folded into the
  accepted census.

Usage:
    python tools/protocol_census.py --json scratch/census.json
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from typing import Dict, Iterable, Iterator, Optional, Tuple

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
if REPO_ROOT not in sys.path:
    sys.path.insert(0, REPO_ROOT)

from whoop.crc import crc16_modbus, crc32  # noqa: E402

SOF = 0xAA
GEN5_HEADER = 8

# Packet types that carry a record revision in inner[1].
DATA_BEARING = {0x2B, 0x2F}

PACKET_TYPE_NAMES = {
    0x23: "TYPE_0x23",
    0x24: "COMMAND_RESPONSE",
    0x26: "COMMAND_RESPONSE_ALT",
    0x28: "REALTIME_DATA",
    0x2B: "DATA",
    0x2F: "HISTORICAL_DATA",
    0x30: "EVENT",
    0x31: "METADATA",
    0x32: "TYPE_0x32",
    0x33: "REALTIME_IMU",
    0x34: "HISTORICAL_IMU",
    0x36: "PUFFIN_EVENTS",
}

CLASSIFIED_REVISIONS = {
    10: "R10 candidate - Gen5R10RawCandidate (research only)",
    16: "R16 raw ECG - MGRawECGPacket",
    17: "R17 filtered ECG / native HRV candidate - MGEcgPacket",
    18: "V18 1 Hz biometric summary - V18Decoder",
    20: "V20 optical pulse blocks - Gen5V20Record",
    21: "V21 100 Hz IMU buffer - Gen5IMUBuffer",
    22: "V22 tagged research telemetry - Gen5V22Record",
    26: "V26 optical PPG waveform - Gen5V26Record",
}


def packet_name(pkt: int) -> str:
    return PACKET_TYPE_NAMES.get(pkt, f"TYPE_0x{pkt:02X}")


def hexbytes(value) -> Optional[bytes]:
    if not isinstance(value, str) or not value:
        return None
    try:
        return bytes.fromhex(value)
    except ValueError:
        return None


def is_non_protocol_channel(uuid: str, char: Optional[str]) -> bool:
    uuid = (uuid or "").lower()
    char = (char or "").lower()
    return (
        uuid.startswith("00002a37")
        or uuid == "2a37"
        or uuid.startswith("fd4b0007")
        or char in ("2a37_hr", "fd4b0007_memfault")
    )


class StrictGen5Reassembler:
    """Length-driven Gen5 reassembly with both CRCs enforced."""

    def __init__(self) -> None:
        self._buffer = bytearray()
        self.header_crc_failures = 0
        self.payload_crc_failures = 0
        self.bad_lengths = 0
        self.unsupported_formats = 0
        self.dropped_bytes = 0
        self.completed = 0

    @property
    def rejected(self) -> int:
        return self.header_crc_failures + self.payload_crc_failures + self.bad_lengths

    def feed(self, chunk: bytes) -> list[bytes]:
        self._buffer.extend(chunk)
        out: list[bytes] = []
        while len(self._buffer) >= GEN5_HEADER:
            if self._buffer[0] != SOF:
                del self._buffer[0]
                self.dropped_bytes += 1
                continue
            if self._buffer[1] != 0x01:
                want = self._buffer[6] | (self._buffer[7] << 8)
                if crc16_modbus(bytes(self._buffer[0:6])) == want:
                    self.unsupported_formats += 1
                else:
                    self.header_crc_failures += 1
                del self._buffer[0]
                self.dropped_bytes += 1
                continue
            want = self._buffer[6] | (self._buffer[7] << 8)
            if crc16_modbus(bytes(self._buffer[0:6])) != want:
                del self._buffer[0]
                self.dropped_bytes += 1
                self.header_crc_failures += 1
                continue
            declared = self._buffer[2] | (self._buffer[3] << 8)
            total = GEN5_HEADER + declared
            if declared < 8 or declared % 4 != 0:
                del self._buffer[0]
                self.dropped_bytes += 1
                self.bad_lengths += 1
                continue
            if len(self._buffer) < total:
                break
            body = bytes(self._buffer[GEN5_HEADER:total])
            inner, tail = body[:-4], body[-4:]
            if int.from_bytes(tail, "little") != crc32(inner):
                del self._buffer[0]
                self.dropped_bytes += 1
                self.payload_crc_failures += 1
                continue
            del self._buffer[:total]
            out.append(inner)
            self.completed += 1
        return out


@dataclass
class Observation:
    inner: bytes
    source: str
    route: str
    index: int


@dataclass
class FileResult:
    name: str
    verified: int
    header_crc_failures: int
    payload_crc_failures: int
    bad_lengths: int
    unsupported_formats: int
    dropped_bytes: int


def iter_file(path: str) -> Tuple[list[Observation], FileResult]:
    reassemblers: Dict[Tuple[str, str], StrictGen5Reassembler] = {}
    observations: list[Observation] = []
    emitted = 0
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except (json.JSONDecodeError, ValueError):
                continue
            if not isinstance(obj, dict):
                continue
            if obj.get("type") == "command_tx":
                continue  # host-to-strap; never received from the band

            chunk_hex = None
            uuid = ""
            char = None
            if isinstance(obj.get("chunk"), str):
                chunk_hex, uuid, char = obj["chunk"], str(obj.get("uuid") or ""), obj.get("char")
            elif isinstance(obj.get("raw"), str) and "uuid" in obj:
                chunk_hex, uuid = obj["raw"], str(obj.get("uuid") or "")
            elif isinstance(obj.get("hex"), str) and "uuid" in obj:
                chunk_hex, uuid, char = obj["hex"], str(obj.get("uuid") or ""), obj.get("service")
            if chunk_hex is None:
                continue
            if is_non_protocol_channel(uuid, char):
                continue
            data = hexbytes(chunk_hex)
            if data is None:
                reassemblers.pop((uuid, str(char)), None)
                continue
            key = (uuid, str(char))
            reasm = reassemblers.get(key)
            if reasm is None:
                reasm = StrictGen5Reassembler()
                reassemblers[key] = reasm
            for inner in reasm.feed(data):
                emitted += 1
                observations.append(Observation(inner=inner, source=os.path.basename(path),
                                                route=uuid or "default", index=emitted))
    totals = FileResult(name=os.path.basename(path), verified=len(observations),
                        header_crc_failures=0, payload_crc_failures=0, bad_lengths=0,
                        unsupported_formats=0, dropped_bytes=0)
    for reasm in reassemblers.values():
        totals.header_crc_failures += reasm.header_crc_failures
        totals.payload_crc_failures += reasm.payload_crc_failures
        totals.bad_lengths += reasm.bad_lengths
        totals.unsupported_formats += reasm.unsupported_formats
        totals.dropped_bytes += reasm.dropped_bytes
    return observations, totals


@dataclass
class Row:
    observations: int = 0
    lengths: Counter = field(default_factory=Counter)
    routes: Counter = field(default_factory=Counter)
    files: Counter = field(default_factory=Counter)
    facets: Counter = field(default_factory=Counter)
    distinct: set = field(default_factory=set)
    prefix_hex: Optional[str] = None


def facet_for(pkt: int, inner: bytes) -> str:
    """Sub-channel identifier appropriate to the packet type."""
    if pkt in (0x30, 0x36) and len(inner) >= 4:
        return f"sub=0x{inner[2] | (inner[3] << 8):04X}"
    if pkt in (0x24, 0x26) and len(inner) >= 3:
        return f"op=0x{inner[2]:02X}"
    if pkt == 0x31 and len(inner) >= 3:
        return f"meta={inner[2]}"
    return ""


def summarise(observations: Iterable[Observation]) -> dict:
    rows: Dict[Tuple[int, int], Row] = defaultdict(Row)
    total = 0
    for obs in observations:
        inner = obs.inner
        total += 1
        pkt = inner[0]
        rev = inner[1] if (pkt in DATA_BEARING and len(inner) > 1) else -1
        row = rows[(pkt, rev)]
        row.observations += 1
        row.lengths[len(inner)] += 1
        row.routes[obs.route] += 1
        row.files[obs.source] += 1
        facet = facet_for(pkt, inner)
        if facet:
            row.facets[facet] += 1
        row.distinct.add(hashlib.blake2b(inner, digest_size=8).digest())
        if row.prefix_hex is None:
            row.prefix_hex = inner[:24].hex()

    out = {"totalVerifiedFrames": total, "rows": []}
    for (pkt, rev), row in sorted(rows.items(), key=lambda kv: (-kv[1].observations, kv[0])):
        out["rows"].append({
            "packetTypeHex": f"0x{pkt:02X}",
            "packetName": packet_name(pkt),
            "dataBearing": pkt in DATA_BEARING,
            "revision": rev,
            "observations": row.observations,
            "distinctPayloads": len(row.distinct),
            "lengths": {str(k): v for k, v in row.lengths.most_common(6)},
            "facets": {k: v for k, v in row.facets.most_common(12)},
            "routes": {k: v for k, v in row.routes.most_common()},
            "files": {k: v for k, v in row.files.most_common()},
            "classification": (CLASSIFIED_REVISIONS.get(rev, "UNCLASSIFIED")
                               if pkt in DATA_BEARING else ""),
            "prefixHex": row.prefix_hex,
        })
    return out


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="CRC-validated Gen5 packet census")
    parser.add_argument("--root", default=REPO_ROOT)
    parser.add_argument("--json", default=None)
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args(argv)

    files = sorted(
        os.path.join(args.root, name) for name in os.listdir(args.root)
        if name.endswith(".jsonl") and os.path.getsize(os.path.join(args.root, name)) > 0
    )
    all_obs: list[Observation] = []
    file_results: list[FileResult] = []
    for path in files:
        obs, result = iter_file(path)
        file_results.append(result)
        all_obs.extend(obs)

    census = summarise(all_obs)
    census["files"] = [
        {"name": r.name, "verified": r.verified, "headerCRCFailures": r.header_crc_failures,
         "payloadCRCFailures": r.payload_crc_failures, "badLengths": r.bad_lengths,
         "unsupportedFormats": r.unsupported_formats, "droppedBytes": r.dropped_bytes}
        for r in file_results
    ]
    census["unverifiableCaptures"] = [r.name for r in file_results if r.verified == 0]

    if args.json:
        os.makedirs(os.path.dirname(os.path.abspath(args.json)) or ".", exist_ok=True)
        with open(args.json, "w", encoding="utf-8") as handle:
            json.dump(census, handle, indent=2)

    if not args.quiet:
        print(f"CRC-verified frames: {census['totalVerifiedFrames']} across {len(files)} files")
        print(f"{'type':>6} {'name':<21} {'rev':>4} {'obs':>8} {'dist':>7} {'len':>6}  classification")
        for row in census["rows"]:
            rev = row["revision"] if row["revision"] >= 0 else "-"
            top_len = next(iter(row["lengths"]))
            print(f"{row['packetTypeHex']:>6} {row['packetName']:<21} {str(rev):>4} "
                  f"{row['observations']:>8} {row['distinctPayloads']:>7} {top_len:>6}  {row['classification']}")
        rej = sum(r.header_crc_failures + r.payload_crc_failures + r.bad_lengths for r in file_results)
        print(f"\nRejected frames (header CRC / payload CRC / length): {rej}")
        if census["unverifiableCaptures"]:
            print("No CRC-verifiable wire bytes (inner-only mirror captures):")
            for name in census["unverifiableCaptures"]:
                print(f"  {name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
