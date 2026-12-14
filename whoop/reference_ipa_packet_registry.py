"""Pinned WHOOP 5.83.0 packet registry correspondence, not wire admission."""
from collections import Counter
import hashlib
import re

IPA_SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
REGISTRY_START = 0x10189AE78
REGISTRY_END = 0x10189B018
REGISTRY_SHA = 'acfd16b3ba4bcc63457d7c7d95bcb1a2d8229968f86ff9e3a5c7b220e209f614'
# Each value is (type metadata address, witness getter call target).
LEGACY_TYPES = {
    0x23: (0x10B53AC18, 0x10187CE6C),
    0x24: (0x10B53AE00, 0x10187FC30),
    0x31: (0x10B53DC38, 0x1018932A0),
    0x30: (0x10B53C1E0, 0x101889EC8),
    0x32: (0x10B53C1E0, 0x101889EC8),
    0x2F: (0x10B53DFB8, 0x1018932E0),
    0x2B: (0x10B53DFB8, 0x1018932E0),
    0x33: (0x10B54CC18, 0x101893320),
    0x34: (0x10B54CC18, 0x101893320),
    0x28: (0x10B54E9E8, 0x101893360),
}


EXTENDED_START = 0x10188F5B4
EXTENDED_END = 0x10188F7E4
EXTENDED_SHA = '57423650ca6b0a5a6401afe1e3f05b4db1f41bce16604c29c588243cb29fba89'
EXTENDED_TYPES = {
    **LEGACY_TYPES,
    0x25: LEGACY_TYPES[0x23],
    0x26: LEGACY_TYPES[0x24],
    0x29: (0x10B54EBD8, 0x1018933A0),
    0x35: (0x10B539648, 0x10186ACF0),
    0x36: (0x10B53BE90, 0x101887EC0),
    0x37: (0x10B539838, 0x10186D3B8),
    0x38: (0x10B5392F8, 0x1018680C4),
}
# Static conformance pattern +0x20 and its direct branch destination.
# The runtime-instantiated witness layout and actual body are not qualified.
LEGACY_HANDLER_CANDIDATES = {
    0x10187CE6C: (0x1098CEB88, 0x10BDC29D8, 0x10187CA84, 0x10187C558),
    0x10187FC30: (0x1098CF130, 0x10BDC2B28, 0x10187F7E0, 0x10187EEF8),
    0x1018932A0: (0x1098D2140, 0x10BDC3748, 0x10189FB48, 0x10189F40C),
    0x101889EC8: (0x1098D0938, 0x10BDC30C8, 0x101889A6C, 0x101888E38),
    0x1018932E0: (0x1098D24F0, 0x10BDC37C8, 0x1018A1EC8, 0x1018A1414),
    0x101893320: (0x1098E04EC, 0x10BDC6810, 0x1019324DC, 0x10192EDE4),
    0x101893360: (0x1098E2AF4, 0x10BDC6D00, 0x101964FDC, 0x101964DB0),
}


def extract_legacy_registry(report: str) -> dict:
    return _extract_registry(report, REGISTRY_START, REGISTRY_END, REGISTRY_SHA,
                             0x10189AE94, 0x10189AF54, 0x30, LEGACY_TYPES)


def extract_extended_registry(report: str) -> dict:
    return _extract_registry(report, EXTENDED_START, EXTENDED_END, EXTENDED_SHA,
                             0x10188F5D0, 0x10188F720, 0x38, EXTENDED_TYPES)


def _extract_registry(report, start, end, sha, init_start, init_end, stack_start, expected):
    """Reconstruct stack triples from a complete pinned raw window.

    Witness getters are symbolic return values, not executed code. Reject
    a changed window or incomplete export instead of extrapolating semantics.
    """
    if f'program_sha256={IPA_SHA}' not in report.splitlines():
        raise ValueError('wrong IPA hash')
    words = {}
    for addr, value in re.findall(r'^([0-9a-f]+) word=([0-9a-f]{8})', report, re.M):
        a, w = int(addr, 16), int(value, 16)
        if start <= a < end:
            if a in words and words[a] != w:
                raise ValueError('conflicting instruction word')
            words[a] = w
    try:
        raw = b''.join(words[a].to_bytes(4, 'little')
                       for a in range(start, end, 4))
    except KeyError as exc:
        raise ValueError('incomplete registry window') from exc
    if hashlib.sha256(raw).hexdigest() != sha:
        raise ValueError('unqualified registry instructions')
    regs, stack = {}, {}
    for a in range(init_start, init_end, 4):
        w = words[a]
        rd, rn = w & 31, (w >> 5) & 31
        if w & 0x7F800000 == 0x52800000:  # MOVZ
            regs[rd] = ((w >> 5) & 65535) << (((w >> 21) & 3) * 16)
        elif w & 0x9F000000 == 0x90000000:  # ADRP
            imm = (((w >> 5) & 0x7FFFF) << 2) | ((w >> 29) & 3)
            imm -= (1 << 21) if imm & (1 << 20) else 0
            regs[rd] = (a & ~4095) + (imm << 12)
        elif w & 0xFFC00000 == 0x91000000:  # ADD immediate
            regs[rd] = regs[rn] + ((w >> 10) & 4095)
        elif w & 0xFC000000 == 0x94000000:  # BL, symbolic getter result
            imm = w & 0x3FFFFFF
            imm -= (1 << 26) if imm & (1 << 25) else 0
            regs = {k: v for k, v in regs.items() if 19 <= k <= 28}
            regs[0] = a + 4 * imm
        elif w & 0xFFE0FFE0 == 0xAA0003E0:  # MOV register
            regs[rd] = regs[(w >> 16) & 31]
        elif rn == 31 and w & 0xFFC00000 == 0xF9000000:
            stack[((w >> 10) & 4095) * 8] = regs[rd]
        elif rn == 31 and w & 0xFFC00000 == 0xA9000000:
            offset = ((w >> 15) & 127) * 8
            stack[offset] = regs[rd]
            stack[offset + 8] = regs[(w >> 10) & 31]
        else:
            raise ValueError('unexpected initializer instruction')
    rows = {stack[i]: (stack[i + 8], stack[i + 16])
            for i in range(stack_start, stack_start + len(expected) * 24, 24)}
    if rows != expected:
        raise ValueError('registry correspondence mismatch')
    return rows


def count_ipa_legacy_type(inner: bytes, counts: Counter) -> None:
    """Count numeric matches only, on already CRC-qualified inner bytes."""
    if not inner:
        return
    packet_type = inner[0]
    counts['ipa_legacy_type_observations'] += 1
    if packet_type in LEGACY_TYPES:
        counts[f'ipa_legacy_type_{packet_type}_numeric_match'] += 1
    else:
        counts['ipa_legacy_type_not_in_registry'] += 1
    if packet_type in (51, 52):
        counts['ipa_legacy_type_51_52_numeric_match'] += 1


def ipa_legacy_type_metadata() -> dict:
    return {
        'reference_ipa_version': '5.83.0',
        'program_sha256': IPA_SHA,
        'legacy_registry_initializer': REGISTRY_START,
        'initializer_window_sha256': REGISTRY_SHA,
        'comparison_only': True,
        'gen5_admission_policy': False,
        'payload_layout_verified': False,
        'device_emission_verified': False,
        'types': {str(k): {'metadata': v[0], 'witness_getter': v[1]}
                  for k, v in LEGACY_TYPES.items()},
    }


def count_ipa_extended_type(inner: bytes, counts: Counter) -> None:
    """Compare a CRC-qualified type byte with the extended registry only."""
    if not inner:
        return
    packet_type = inner[0]
    counts['ipa_extended_type_observations'] += 1
    if packet_type in EXTENDED_TYPES:
        counts[f'ipa_extended_type_{packet_type}_numeric_match'] += 1
        if packet_type not in LEGACY_TYPES:
            counts['ipa_extended_type_additional_numeric_match'] += 1
    else:
        counts['ipa_extended_type_not_in_registry'] += 1


def ipa_extended_type_metadata() -> dict:
    return {
        'program_sha256': IPA_SHA,
        'initializer': EXTENDED_START,
        'initializer_window_sha256': EXTENDED_SHA,
        'registry_global': 0x10C0A5B10,
        'dispatcher_adapter': 0x10185149C,
        'comparison_only': True,
        'gen5_admission_policy': False,
        'payload_layout_verified': False,
        'device_emission_verified': False,
        'types': {str(k): {'metadata': v[0], 'witness_getter': v[1]}
                  for k, v in EXTENDED_TYPES.items()},
        'static_legacy_handler_candidates': {
            str(k): {'conformance': v[0], 'pattern': v[1],
                     'slot_32': v[2], 'direct_branch_target': v[3]}
            for k, v in LEGACY_HANDLER_CANDIDATES.items()
        },
        'runtime_witness_layout_verified': False,
        'handler_body_verified': False,
    }
