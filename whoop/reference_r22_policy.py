"""Offline reference policy evaluation, not band configuration or runtime proof.

Pinned expanded 50.41.1.0 image. Inputs are explicit results of a reference
policy accessor: None means a failed accessor, NOT a missing BLE observation.
Do not use this module to authorize a write, predict the installed firmware,
or equate a selected writer entry with an emitted tag or acquired record.
"""
from dataclasses import dataclass
from typing import Mapping


@dataclass(frozen=True)
class ReferencePolicy:
    name: str
    table_offset: int
    bit_offset: int
    body_flag_address: int | None


# Table base is literal 0x001b0100 (static mapped base 0x49000 plus
# file offset 0x167100), stride 40. All listed entries are two-bit values.
POLICIES = {
    1: ReferencePolicy('enable_r22_packets', 0x167128, 2, 0x1009D374),
    2: ReferencePolicy('enable_r22_v2_packets', 0x167150, 4, 0x1009D375),
    3: ReferencePolicy('enable_r22_v3_packets', 0x167178, 6, 0x1009D376),
    4: ReferencePolicy('enable_r22_v4_packets', 0x1671A0, 8, 0x1009D377),
    5: ReferencePolicy('enable_r22_v5_packets', 0x1671C8, 10, 0x1009D378),
    6: ReferencePolicy('enable_r22_v6_packets', 0x1671F0, 12, 0x1009D379),
    7: ReferencePolicy('enable_r22_v8_packets', 0x167218, 24, None),
    8: ReferencePolicy('enable_r22_v9_packets', 0x167240, 36, 0x1009D37A),
    10: ReferencePolicy('disable_pip_r26_packets', 0x167290, 14, 0x1009D37B),
}


def _enabled(value: int | None) -> bool:
    # Both reference evaluators return zero on a failed read. Only value 1
    # yields true for these entries. 0/3 may additionally report a fault.
    if value is not None and (type(value) is not int or not 0 <= value <= 3):
        raise ValueError('expected explicit two-bit accessor result or failure')
    return value == 1


@dataclass(frozen=True)
class ReferenceEmissionGates:
    r22_gate: bool
    r26_gate: bool


def reference_emission_gates(master: int | None, disable_pip: int | None) -> ReferenceEmissionGates:
    """Local gate values from 0x4edfc, excluding additional acquisition gates."""
    return ReferenceEmissionGates(_enabled(master), not _enabled(disable_pip))


def reference_body_writer_entry(reads: Mapping[int, int | None]) -> str | None:
    """Select the entry in 0x5a1cc..0x5a428 from explicit reference reads.

    Require all seven consulted values even if a higher-priority entry wins.
    The named v8 entry exists but is not loaded by the inspected refresh.
    Tag-3/5/9 writers may fall back; the output is only the entry selected.
    """
    required = (1, 2, 3, 4, 5, 6, 8)
    if any(index not in reads for index in required):
        raise ValueError('incomplete reference accessor results')
    flags = {index: _enabled(reads[index]) for index in required}
    if not flags[1]:
        return None
    if flags[8]:
        return 'tag9_queue'
    for index in (6, 5, 4, 3, 2):
        if flags[index]:
            return f'tag{index}'
    return 'tag1'


def reference_policy_metadata() -> dict:
    return {
        'comparison_only': True,
        'reference_firmware': '50.41.1.0',
        'image_sha256': '74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80',
        'installed_firmware_equivalence_verified': False,
        'physical_emission_verified': False,
        'configuration_write_authorized': False,
        'reference_r22_emission_gate_mapping_verified': True,
        'reference_r26_emission_gate_mapping_verified': True,
        'emission_policy_evaluator': 0x4EDFC,
        'body_policy_evaluator': 0x68580,
        'body_refresh': 0x6870E,
        'body_refresh_calls': [0x58502, 0x5B2DC],
        'r22_gate_write_offsets': [0x4CC4E, 0x4CCF8],
        'r26_gate_write_offsets': [0x4CC5C, 0x4CD66],
        'body_writer_priority': [9, 6, 5, 4, 3, 2, 1],
        'v8_writer_linkage_verified': False,
        'policy_entries': {str(index): {'name': p.name, 'table_offset': p.table_offset,
                                        'bit_offset': p.bit_offset, 'body_flag_address': p.body_flag_address}
                           for index, p in POLICIES.items()},
    }
