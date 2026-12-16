"""Recover a bounded firmware status result from Ghidra headless stdout.

Diagnostic tooling only. A parsed result is not runtime address-map proof,
manufacturer authenticity, or permission to install firmware.
"""
from __future__ import annotations

import argparse
import json
import re
import sys

MAX_LOG_BYTES = 256 * 1024
_MARKER = re.compile(
    r"^(?:INFO\s+StrapFirmwareQuery\.java>\s+)?"
    r"STRAP_FW\|([^\r\n]*?)(?: \(GhidraScript\))?$"
)
_SHA = re.compile(r"[0-9a-f]{64}")
_ADDRESS = re.compile(r"[0-9a-fA-F]{8}")
_BLOCK = re.compile(r"([A-Za-z0-9_.-]+) ([0-9a-fA-F]{8})\.\.([0-9a-fA-F]{8})")


def parse_status(stdout: str, *, returncode: int, expected_sha256: str) -> dict:
    """Accept a single complete status frame from a successful process.

    Pass the independently pinned image digest, not a value extracted from
    stdout. Reject incomplete, duplicate, malformed or mismatched metadata.
    Ghidra log prefixes and suffixes are framing, not part of the values.
    """
    if returncode != 0 or not _SHA.fullmatch(expected_sha256):
        raise ValueError("Unsuccessful process or invalid pinned digest")
    if len(stdout.encode("utf-8")) > MAX_LOG_BYTES:
        raise ValueError("Oversized firmware query output")
    fields = {}
    blocks = []
    ended = False
    for line in stdout.splitlines():
        match = _MARKER.fullmatch(line.strip())
        if not match:
            continue
        if ended:
            raise ValueError("Unexpected marker after END")
        record = match.group(1)
        if record == "END":
            ended = True
            continue
        key, sep, value = record.partition("=")
        if not sep or not value:
            raise ValueError("Malformed firmware query record")
        if key == "block":
            m = _BLOCK.fullmatch(value)
            if not m or int(m[2], 16) > int(m[3], 16):
                raise ValueError("Invalid memory block")
            block = {"name": m[1], "start": int(m[2], 16), "end": int(m[3], 16)}
            if any(block["start"] <= b["end"] and b["start"] <= block["end"] for b in blocks):
                raise ValueError("Overlapping memory blocks")
            blocks.append(block)
        elif key in {"SHA256", "language", "imageBase", "functions"} and key not in fields:
            fields[key] = value
        else:
            raise ValueError("Unexpected or duplicate firmware query field")
    if not ended or set(fields) != {"SHA256", "language", "imageBase", "functions"} or not blocks:
        raise ValueError("Incomplete firmware query")
    if fields["SHA256"] != expected_sha256:
        raise ValueError("Firmware image digest mismatch")
    if fields["language"] != "ARM:LE:32:Cortex":
        raise ValueError("Unexpected firmware architecture")
    if not _ADDRESS.fullmatch(fields["imageBase"]):
        raise ValueError("Invalid image base")
    if not re.fullmatch(r"[0-9]{1,8}", fields["functions"]):
        raise ValueError("Invalid function count")
    count = int(fields["functions"])
    if count <= 0:
        raise ValueError("Empty function inventory")
    return {
        "status": "complete",
        "sha256": fields["SHA256"],
        "language": fields["language"],
        "image_base": int(fields["imageBase"], 16),
        "functions": count,
        "memory_blocks": blocks,
        "runtime_mapping_verified": False,
        "manufacturer_authenticity_verified": False,
        "installation_authorized": False,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--expected-sha256", required=True)
    parser.add_argument("--returncode", type=int, required=True)
    args = parser.parse_args()
    # Bounded input; do not accept an arbitrary path or execute subprocesses.
    data = sys.stdin.buffer.read(MAX_LOG_BYTES + 1)
    try:
        if len(data) > MAX_LOG_BYTES:
            raise ValueError("Oversized firmware query output")
        result = parse_status(
            data.decode("utf-8"), returncode=args.returncode,
            expected_sha256=args.expected_sha256,
        )
    except ValueError as error:
        print(json.dumps({"status": "query_failed", "error": str(error)}))
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
