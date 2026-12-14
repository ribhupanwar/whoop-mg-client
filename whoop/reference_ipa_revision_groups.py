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


def count_ipa_revision_group(inner: bytes, counts: Counter) -> None:
    """Compare CRC-validated Gen5 2B/2F revision bytes with IPA inventory.

    These counters describe numeric correspondence only. They never admit,
    re-tag, reject or decode a frame. In particular R9 is not R22 tag 9.
    """
    if len(inner) < 2 or inner[0] not in (0x2B, 0x2F):
        return
    rev = inner[1]
    counts['ipa_reference_revision_observations'] += 1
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
        'validation_callee_body_verified': False,
    }
