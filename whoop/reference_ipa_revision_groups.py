"""WHOOP 5.83.0 reference grouping, not wire decoder or admission policy."""
from collections import Counter

# Internal data-family selector -> revisions returned by 0x101C43220.
# Selector zero conditionally prepends R9; the predicate is unqualified.
# Empty returned lists are not evidence of absent packet families.
GROUPS = {
    0: (12, 18), 1: (), 2: (10,), 3: (11,), 4: (16, 17),
    5: (19,), 6: (20,), 7: (21,), 8: (22,), 9: (24,),
    10: (25,), 11: (26,), 12: (), 13: (), 14: (), 15: (),
    16: (), 17: (), 18: (), 19: (28,),
}
LABELS = {19: 'Research Data (R19)', 22: 'Maverick Research Data (R22)',
          28: 'Spectrum Information Packet (R28)'}


# 15 directly observed forward entries and the 17 observed bytes of the
# reverse table. The reverse accessor bounds its input to wire values 9..28.
# R26..R28 reverse entries were not exported in the 32-byte window.
IPA_REVISION_NUMBERS = (9, 10, 11, 12, 16, 17, 18, 19, 20, 21, 22, 24, 25, 26, 28)
OBSERVED_REVERSE = (0, 1, 2, 3, 15, 15, 15, 4, 5, 6, 7, 8, 9, 10, 15, 11, 12)


def observed_ipa_revision_index(revision: int) -> int | None:
    """Exact observed reverse result; None marks the three unread table bytes."""
    if type(revision) is not int or not 0 <= revision <= 255:
        raise ValueError('expected a revision byte')
    if not 9 <= revision <= 28:
        return 15  # verified out-of-range branch, not a decoder rejection
    offset = revision - 9
    return OBSERVED_REVERSE[offset] if offset < len(OBSERVED_REVERSE) else None


def count_ipa_revision_group(inner: bytes, counts: Counter) -> None:
    """Compare CRC-validated Gen5 2B/2F revision bytes with IPA inventory.

    These counters describe numeric correspondence only. They never admit,
    re-tag, reject or decode a frame. In particular R9 is not R22 tag 9.
    """
    if len(inner) < 2 or inner[0] not in (0x2B, 0x2F):
        return
    rev = inner[1]
    counts['ipa_reference_revision_observations'] += 1
    if rev in IPA_REVISION_NUMBERS:
        counts['ipa_reference_enum_forward_match'] += 1
    else:
        counts['ipa_reference_enum_not_in_forward_list'] += 1
    reverse = observed_ipa_revision_index(rev)
    if reverse is None:
        counts['ipa_reference_enum_reverse_unread'] += 1
    elif reverse == 15:
        counts['ipa_reference_enum_reverse_sentinel'] += 1
    else:
        counts['ipa_reference_enum_reverse_observed_match'] += 1
    if rev == 9:
        counts['ipa_reference_conditional_r9'] += 1
        return
    for selector, revisions in GROUPS.items():
        if rev in revisions:
            counts[f'ipa_reference_family_{selector}_numeric_match'] += 1
            counts[f'ipa_reference_r{rev}_numeric_match'] += 1
            return
    counts['ipa_reference_revision_not_in_group_list'] += 1


def ipa_revision_group_metadata() -> dict:
    return {
        'reference_ipa_version': '5.83.0',
        'program_sha256': 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e',
        'group_function_address': 0x101C43220,
        'comparison_only': True,
        'wire_layout_verified_by_grouping': False,
        'device_emission_verified_by_grouping': False,
        'group_revisions': {str(k): list(v) for k, v in GROUPS.items()},
        'conditional_group_revisions': {'0': [9]},
        'conditional_predicate_verified': False,
        'exact_labels': {str(k): v for k, v in LABELS.items()},
        'packet_validation_wrapper_address': 0x100493DD0,
        'validation_callee_address': 0x10188D74C,
        'validation_callee_last_argument': 'binary_version != 4',
        'validation_callee_body_verified': True,
        'validation_dispatch_only': True,
        'parser_child_bodies_verified': False,
        'parser_address_by_binary_version': {'4': 0x101899CF8, 'not_4': 0x1018977B0},
        'revision_enum_forward_function': 0x1018A3208,
        'revision_enum_forward_table': 0x1098D27B6,
        'revision_enum_forward_values': list(IPA_REVISION_NUMBERS),
        'revision_enum_reverse_function': 0x1018A3618,
        'revision_enum_reverse_table': 0x1098D27C5,
        'revision_enum_reverse_observed_values': list(OBSERVED_REVERSE),
        'revision_enum_reverse_unread_revisions': [26, 27, 28],
        'revision_enum_reverse_out_of_range_result': 15,
        'revision_enum_is_wire_layout': False,
    }
