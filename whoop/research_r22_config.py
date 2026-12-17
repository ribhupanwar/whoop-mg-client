"""Static 50.41.1.0 R22 preparation and dispatcher branch evidence.

These projections accept explicit readbacks or raw internal bytes. They do not
read band memory, authorize commands, infer a fresh sample or certify emission.
"""
from __future__ import annotations

from collections.abc import Mapping

REFERENCE_SHA256 = "74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80"
DESCRIPTOR_BASE = 0x1B0100
DESCRIPTOR_STRIDE = 40
FLAG_BASE = 0x1009D374
# (named key, descriptor ID, initializer destination byte offset)
NAMED_FIELDS = (
    ("enable_r22_packets", 1, 0),
    ("enable_r22_v2_packets", 2, 1),
    ("enable_r22_v3_packets", 3, 2),
    ("enable_r22_v4_packets", 4, 3),
    ("enable_r22_v5_packets", 5, 4),
    ("enable_r22_v6_packets", 6, 5),
    ("enable_r22_v8_packets", 7, None),
    ("enable_r22_v9_packets", 8, 6),
    ("disable_pip_r26_packets", 10, 7),
)


def _known_policy(value: object) -> int | None:
    return value if type(value) is int and value in (0, 1, 2) else None


def project_preparation_flags(policies: Mapping[str, object]) -> dict:
    """Conditional projection if the reference initializer reads these values.

    Unknown GET results remain unknown; do not equate a missing external
    readback with a known internal storage read failure. The inspected internal
    resolver returns false for a failed read, or stored value 0/2, true for 1.
    V8 has a descriptor but no destination in this initializer.
    """
    flags = [None] * 8
    for key, _, slot in NAMED_FIELDS:
        if slot is not None:
            value = _known_policy(policies.get(key))
            flags[slot] = None if value is None else int(value == 1)
    if flags[7] == 0 or flags[4] == 1:
        processing = True
    elif flags[7] == 1 and flags[4] == 0:
        processing = False
    else:
        processing = None
    return {
        "reference_firmware": "50.41.1.0",
        "reference_image_sha256": REFERENCE_SHA256,
        "static_named_preparation_mapping_verified": True,
        "flag_base": hex(FLAG_BASE),
        "conditional_flag_bytes": flags,
        "conditional_processing_branch_permitted": processing,
        "v8_descriptor_id": 7,
        "v8_read_by_inspected_initializer": False,
        "static_named_publication_mapping_verified": True,
        "publication_context_mapping_verified": False,
        "runtime_policy_verified": False,
        "capture_firmware_equivalence_verified": False,
        "effective_emission_verified": False,
    }


def publication_branches(r22_context_flag: int | None,
                         r26_context_flag: int | None,
                         prepared_record_flag: int | None) -> dict:
    """Local gates at file 0x4c64a and 0x4c678, only after caller reaches them.

    The dispatcher calls and named flag writers are independently observed.
    Earlier conditions, actual runtime bytes, data freshness, archive
    subscribers and BLE delivery are not inferred. The prepared flag is an actual supplied byte, not a
    guessed ring state or named policy projection.
    """
    for value in (r22_context_flag, r26_context_flag, prepared_record_flag):
        if value is not None and (type(value) is not int or not 0 <= value <= 255):
            raise ValueError("expected raw context byte or None")
    r22 = None if r22_context_flag is None else bool(r22_context_flag)
    if r26_context_flag == 0 or prepared_record_flag == 0:
        r26 = False
    elif r26_context_flag is None or prepared_record_flag is None:
        r26 = None
    else:
        r26 = True
    return {
        "reference_firmware": "50.41.1.0",
        "r22_local_dispatch_gate": r22,
        "r26_local_dispatch_gate": r26,
        "r22_serializer_call_file_offset": "0x4c66e",
        "r26_serializer_call_file_offset": "0x4c6a6",
        "static_local_dispatch_branches_verified": True,
        "static_named_publication_mapping_verified": True,
        "publication_context_mapping_verified": False,
        "effective_emission_verified": False,
    }


def project_publication_context(policies: Mapping[str, object],
                                prepared_record_flag: int | None = None) -> dict:
    """Conditional 50.41 context projection after initialization or refresh.

    The reference resolver at 0x4edfc returns true for a successful stored
    policy value 1 and false for 0/2 or storage failure (IDs 1 and 10).
    A missing external GET observation is NOT an observed storage failure.
    The local R26 gate additionally needs the actual prepared record flag.
    No assumption that the current context has refreshed, or that a record
    was archived or delivered, is made here.
    """
    master = _known_policy(policies.get("enable_r22_packets"))
    suppression = _known_policy(policies.get("disable_pip_r26_packets"))
    r22 = None if master is None else int(master == 1)
    r26 = None if suppression is None else int(suppression != 1)
    gates = publication_branches(r22, r26, prepared_record_flag)
    return {
        "reference_firmware": "50.41.1.0",
        "reference_image_sha256": REFERENCE_SHA256,
        "static_named_publication_mapping_verified": True,
        "reference_context_refresh_event_raw": 0x1A,
        "conditional_context_byte_0x7d": r22,
        "conditional_context_byte_0x7e": r26,
        "conditional_r22_local_dispatch_gate": gates["r22_local_dispatch_gate"],
        "conditional_r26_context_permits_dispatch": None if r26 is None else bool(r26),
        "conditional_r26_local_dispatch_gate": gates["r26_local_dispatch_gate"],
        "prepared_record_flag_supplied": prepared_record_flag is not None,
        "v8_read_by_inspected_publication_writers": False,
        "runtime_context_refreshed_verified": False,
        "publication_context_mapping_verified": False,
        "capture_firmware_equivalence_verified": False,
        "effective_emission_verified": False,
    }
