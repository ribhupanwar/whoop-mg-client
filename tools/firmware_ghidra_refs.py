"""Parse complete read-only firmware xref frames, never raw pointer guesses."""
from __future__ import annotations

import re

from tools.firmware_ghidra_status import MAX_LOG_BYTES, _MARKER, _SHA

_REF = re.compile(
    r"to=([0-9a-fA-F]{8}) from=([0-9a-fA-F]{8}) "
    r"type=([A-Z][A-Z0-9_]*) function=(none|[0-9a-fA-F]{8})"
)


def parse_references(stdout: str, *, returncode: int, expected_sha256: str,
                     queried_address: int) -> dict:
    """Validate query binding and provenance; do not certify runtime addresses.

    An empty, complete frame is valid. A diagnostic tail missing the pinned
    SHA record is not a complete frame. A reference's type and enclosing
    function are reported by Ghidra, not independently verified by this parser.
    """
    if returncode != 0 or not _SHA.fullmatch(expected_sha256):
        raise ValueError("Unsuccessful process or invalid pinned digest")
    if type(queried_address) is not int or not 0 <= queried_address <= 0xFFFFFFFF:
        raise ValueError("Invalid queried address")
    if len(stdout.encode("utf-8")) > MAX_LOG_BYTES:
        raise ValueError("Oversized firmware query output")
    seen_sha = ended = False
    refs = []
    seen = set()
    for line in stdout.splitlines():
        match = _MARKER.fullmatch(line.strip())
        if not match:
            continue
        if ended:
            raise ValueError("Unexpected marker after END")
        record = match.group(1)
        if not seen_sha:
            if record != "SHA256=" + expected_sha256:
                raise ValueError("Missing or mismatched firmware digest")
            seen_sha = True
            continue
        if record == "END":
            ended = True
            continue
        m = _REF.fullmatch(record)
        if not m:
            raise ValueError("Invalid firmware reference record")
        target, source = int(m[1], 16), int(m[2], 16)
        if queried_address not in (target, source):
            raise ValueError("Unrelated firmware reference")
        function = None if m[4] == "none" else int(m[4], 16)
        key = (target, source, m[3], function)
        if key in seen:
            raise ValueError("Duplicate firmware reference")
        seen.add(key)
        refs.append({"to": target, "from": source, "type": m[3], "function": function})
    if not seen_sha or not ended:
        raise ValueError("Incomplete firmware reference query")
    return {
        "status": "complete", "sha256": expected_sha256,
        "queried_address": queried_address, "references": refs,
        "address_space": "ghidra_import",
        "runtime_mapping_verified": False,
        "manufacturer_authenticity_verified": False,
        "installation_authorized": False,
    }
