"""Pinned WHOOP 5.83.0 legacy registry correspondence, not wire admission."""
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


def extract_legacy_registry(report: str) -> dict:
    """Reconstruct the ten stack triples from the complete pinned raw window.

    Witness getters are symbolic return values, not executed code. Reject
    a changed window or incomplete export instead of extrapolating semantics.
    """
    if f'program_sha256={IPA_SHA}' not in report.splitlines():
        raise ValueError('wrong IPA hash')
    words = {}
    for addr, value in re.findall(r'^([0-9a-f]+) word=([0-9a-f]{8})', report, re.M):
        a, w = int(addr, 16), int(value, 16)
        if REGISTRY_START <= a < REGISTRY_END:
            if a in words and words[a] != w:
                raise ValueError('conflicting instruction word')
            words[a] = w
    try:
        raw = b''.join(words[a].to_bytes(4, 'little')
                       for a in range(REGISTRY_START, REGISTRY_END, 4))
    except KeyError as exc:
        raise ValueError('incomplete registry window') from exc
    if hashlib.sha256(raw).hexdigest() != REGISTRY_SHA:
        raise ValueError('unqualified registry instructions')
    regs, stack = {}, {}
    for a in range(0x10189AE94, 0x10189AF54, 4):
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
            regs = {0: a + 4 * imm}
        elif rn == 31 and w & 0xFFC00000 == 0xF9000000:
            stack[((w >> 10) & 4095) * 8] = regs[rd]
        elif rn == 31 and w & 0xFFC00000 == 0xA9000000:
            offset = ((w >> 15) & 127) * 8
            stack[offset] = regs[rd]
            stack[offset + 8] = regs[(w >> 10) & 31]
        else:
            raise ValueError('unexpected initializer instruction')
    rows = {stack[i]: (stack[i + 8], stack[i + 16])
            for i in range(0x30, 0x120, 24)}
    if rows != LEGACY_TYPES:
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
