"""Reference writer frame sizes; comparison only, not a decoder gate."""
from collections import Counter
from dataclasses import dataclass


@dataclass(frozen=True)
class ReferenceRecordLayout:
    writer_offset: int
    wrapper_offset: int
    metadata_call_offset: int
    checksum_call_offset: int
    frame_bytes: int

    @property
    def declared_bytes(self) -> int:
        return self.frame_bytes - 8

    @property
    def inner_bytes(self) -> int:
        return self.frame_bytes - 12


# Pinned expanded 50.41.1.0, base-zero file offsets. Observed static
# wrapper allocations, serializer headers and checksum input lengths agree.
LAYOUTS = {
    16: ReferenceRecordLayout(0x4F9C8, 0x501EC, 0x50208, 0x50240, 1584),
    17: ReferenceRecordLayout(0x4F83A, 0x50308, 0x50322, 0x5034E, 240),
    18: ReferenceRecordLayout(0x4F294, 0x4FC48, 0x4FC62, 0x4FC92, 124),
    20: ReferenceRecordLayout(0x4F56C, 0x4FD60, 0x4FD7C, 0x4FDAC, 2140),
    21: ReferenceRecordLayout(0x4F694, 0x4FE80, 0x4FE9C, 0x4FECC, 1244),
    22: ReferenceRecordLayout(0x4F7E0, 0x4FFA0, 0x4FFBC, 0x4FFE8, 188),
    26: ReferenceRecordLayout(0x4F79E, 0x500CC, 0x500E2, 0x5010A, 88),
}


def count_reference_record_layout(inner: bytes, counts: Counter) -> None:
    """Count CRC-validated known routes; retain every size discrepancy.

    No assumption that capture firmware matches the reference. Unknown
    revisions, including R28, remain the responsibility of discovery counters.
    """
    if len(inner) < 2 or inner[0] not in (0x2B, 0x2F):
        return
    layout = LAYOUTS.get(inner[1])
    if layout is None:
        return
    route = "live" if inner[0] == 0x2B else "history"
    group = f"reference_r{inner[1]}_{route}"
    counts["reference_record_layout_occurrences"] += 1
    counts[group + "_occurrences"] += 1
    matches = len(inner) == layout.inner_bytes
    counts[group + ("_matching_size" if matches else "_different_size")] += 1
    counts["reference_record_layout_matching_size" if matches else
           "reference_record_layout_different_size"] += 1


def reference_layout_metadata() -> dict:
    return {
        "firmware": "50.41.1.0",
        "image_sha256": "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80",
        "comparison_only": True,
        "capture_provenance_verified": False,
        "complete_writer_inventory": False,
        "layouts": {str(rev): {"frame_bytes": layout.frame_bytes,
                                "declared_bytes": layout.declared_bytes,
                                "inner_bytes": layout.inner_bytes}
                    for rev, layout in LAYOUTS.items()},
    }
