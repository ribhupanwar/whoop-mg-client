"""Reference writer frame sizes; comparison only, not a decoder gate."""
from collections import Counter
from dataclasses import dataclass

from whoop.reference_r22_policy import reference_policy_metadata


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


@dataclass(frozen=True)
class ReferenceDispatchSite:
    gate_offset: int
    gate_load_offset: int
    wrapper_call_offset: int
    handoff_call_offset: int
    allocator_selector: int
    additional_source_gate_offset: int | None = None


# Complete pinned-image encoding scan followed by direct Thumb inspection.
# These are state-relative reads, NOT writable BLE policy identifiers.
# The 11 sites share a single inspected emission block; other producers or
# firmware versions are not ruled out. R26 has an extra source-state gate.
DISPATCH_SITES = {
    (18, 0x2F): ReferenceDispatchSite(0x7A, 0x4C55E, 0x4C588, 0x4C58E, 0x4B),
    (20, 0x2F): ReferenceDispatchSite(0x7B, 0x4C592, 0x4C5B6, 0x4C5BC, 0x4B),
    (20, 0x2B): ReferenceDispatchSite(0x78, 0x4C5C0, 0x4C5E4, 0x4C5EA, 0x50),
    (21, 0x2F): ReferenceDispatchSite(0x7C, 0x4C5EE, 0x4C612, 0x4C618, 0x4B),
    (21, 0x2B): ReferenceDispatchSite(0x79, 0x4C61C, 0x4C640, 0x4C646, 0x50),
    (22, 0x2F): ReferenceDispatchSite(0x7D, 0x4C64A, 0x4C66E, 0x4C674, 0x4B),
    (26, 0x2F): ReferenceDispatchSite(0x7E, 0x4C678, 0x4C6A6, 0x4C6AC, 0x4B, 0x3B7),
    (16, 0x2F): ReferenceDispatchSite(0x7F, 0x4C6B0, 0x4C6DA, 0x4C6E0, 0x4B),
    (16, 0x2B): ReferenceDispatchSite(0x76, 0x4C6E4, 0x4C70E, 0x4C714, 0x50),
    (17, 0x2F): ReferenceDispatchSite(0x80, 0x4C718, 0x4C73C, 0x4C742, 0x4B),
    (17, 0x2B): ReferenceDispatchSite(0x77, 0x4C746, 0x4C76A, 0x4C770, 0x50),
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
    # Route and size are independent observations. Do not reject unexpected
    # routes or claim that an observed route proves matching firmware.
    dispatch = "observed_route" if (inner[1], inner[0]) in DISPATCH_SITES else "route_not_seen_in_reference_block"
    counts["reference_dispatch_" + dispatch] += 1
    counts[group + "_dispatch_" + dispatch] += 1


def reference_layout_metadata() -> dict:
    return {
        "firmware": "50.41.1.0",
        "image_sha256": "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80",
        "comparison_only": True,
        "capture_provenance_verified": False,
        "complete_writer_inventory": False,
        "dispatch_reference_scope": "one_verified_emission_block",
        "dispatch_gate_policy_mapping_verified": False,
        "r22_r26_reference_policy": reference_policy_metadata(),
        "dispatch_sites": {
            f"r{rev}_{'live' if route == 0x2B else 'history'}": {
                "wire_type": route,
                "gate_offset": site.gate_offset,
                "gate_load_offset": site.gate_load_offset,
                "wrapper_call_offset": site.wrapper_call_offset,
                "handoff_call_offset": site.handoff_call_offset,
                "allocator_selector": site.allocator_selector,
                "additional_source_gate_offset": site.additional_source_gate_offset,
            } for (rev, route), site in DISPATCH_SITES.items()
        },
        "layouts": {str(rev): {"frame_bytes": layout.frame_bytes,
                                "declared_bytes": layout.declared_bytes,
                                "inner_bytes": layout.inner_bytes}
                    for rev, layout in LAYOUTS.items()},
    }
