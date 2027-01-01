"""Read-only, hash-pinned WHOOP 5.83.0 sensor dispatch evidence."""
from collections import Counter
import hashlib
import re
import struct

IPA_SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
START, END = 0x1018A0B74, 0x1018A0D10
REGISTRY_SHA = '669e993b98b075658f9d2cb5402bee71ab9e55e778451b4ad334271f3fa90abf'
# revision: (type metadata, witness getter, reflected type name)
FAMILIES = {
    10: (0x10B54CFB0, 0x1018A3080, 'RawDataPacketRev10'),
    11: (0x10B54D3C8, 0x1018A30C0, 'RawDataPacketRev11'),
    16: (0x10B54DE18, 0x1018A3100, 'RawLabradorPacket'),
    17: (0x10B54C788, 0x1018A3140, 'FilteredLabradorPacket'),
    20: (0x10B54D788, 0x1018A3180, 'RawDataPacketRev20'),
    21: (0x10B54DAC0, 0x1018A31C0, 'RawDataPacketRev21'),
}
REGISTRY = {(route << 8) | rev: pair[:2] for route in (43, 47)
            for rev, pair in FAMILIES.items()}
IMU_OFFSETS = (0, 1, 2, 3, 4, 10, 14, 16, 17, 18, 20, 22, 24, 12, 13, 14, 15, 16, 17)
IMU_SIZES = (1, 1, 1, 1, 6, 4, 2, 1, 1, 2, 2, 2, 0, 0, 0, 0, 0, 0, 0)
IMU_OFFSET_MODES = (0,) * 13 + (3,) * 6
IMU_SIZE_MODES = (0,) * 12 + (1,) * 7
TABLES = {
    0x1098E0678: struct.pack('<19Q', *IMU_OFFSETS),
    0x1098E0710: bytes(IMU_OFFSET_MODES),
    0x1098E0728: struct.pack('<19Q', *IMU_SIZES),
    0x1098E07C0: bytes(IMU_SIZE_MODES),
    0x1098D25C0: struct.pack('<18Q', *(n << 8 for n in (35, 36, 37, 38, 40, 41, 43, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 0))),
}


def verify_tables(report: str) -> None:
    """Require every exported table byte, including dynamic-mode entries."""
    if f'program_sha256={IPA_SHA}' not in report.splitlines():
        raise ValueError('wrong IPA hash')
    memory = {}
    for addr, data in re.findall(r'^([0-9a-f]+) hex=([0-9a-f]+)$', report, re.M):
        for i, value in enumerate(bytes.fromhex(data), int(addr, 16)):
            if i in memory and memory[i] != value:
                raise ValueError('conflicting table bytes')
            memory[i] = value
    for addr, expected in TABLES.items():
        if any(memory.get(addr + i) != b for i, b in enumerate(expected)):
            raise ValueError(f'incomplete or changed table at {addr:x}')


def extract_registry(report: str) -> dict:
    """Recover the twelve stack triples from the pinned initializer words."""
    if f'program_sha256={IPA_SHA}' not in report.splitlines():
        raise ValueError('wrong IPA hash')
    words = {}
    for addr, raw in re.findall(r'^([0-9a-f]+) word=([0-9a-f]{8})$', report, re.M):
        a, w = int(addr, 16), int(raw, 16)
        if START <= a < END:
            if a in words and words[a] != w:
                raise ValueError('conflicting instruction words')
            words[a] = w
    try:
        raw = b''.join(words[a].to_bytes(4, 'little') for a in range(START, END, 4))
    except KeyError as exc:
        raise ValueError('incomplete initializer') from exc
    if hashlib.sha256(raw).hexdigest() != REGISTRY_SHA:
        raise ValueError('changed initializer')
    regs, stack = {}, {}
    for a in range(0x1018A0B90, 0x1018A0C54, 4):
        w = words[a]
        rd, rn = w & 31, (w >> 5) & 31
        if w & 0x7F800000 == 0x52800000:
            regs[rd] = ((w >> 5) & 65535) << (((w >> 21) & 3) * 16)
        elif w & 0x9F000000 == 0x90000000:
            imm = (((w >> 5) & 0x7FFFF) << 2) | ((w >> 29) & 3)
            imm -= 1 << 21 if imm & (1 << 20) else 0
            regs[rd] = (a & ~4095) + (imm << 12)
        elif w & 0xFFC00000 == 0x91000000:
            regs[rd] = regs[rn] + ((w >> 10) & 4095)
        elif w & 0xFC000000 == 0x94000000:
            imm = w & 0x3FFFFFF
            imm -= 1 << 26 if imm & (1 << 25) else 0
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
            for i in range(0x30, 0x150, 24)}
    if rows != REGISTRY:
        raise ValueError('registry correspondence mismatch')
    return rows


def count_reference_sensor_dispatch(inner: bytes, counts: Counter) -> None:
    """Compare already CRC-validated sensor inner bytes; never route them."""
    if len(inner) < 2 or inner[0] not in (43, 47):
        return
    counts['ipa_sensor_dispatch_observations'] += 1
    if (inner[0] << 8) | inner[1] in REGISTRY:
        counts['ipa_sensor_dispatch_local_registry_match'] += 1
    else:
        counts['ipa_sensor_dispatch_not_in_this_registry'] += 1
        counts[f'ipa_sensor_dispatch_r{inner[1]}_not_in_this_registry'] += 1


def sensor_dispatch_metadata() -> dict:
    return {
        'program_sha256': IPA_SHA, 'initializer': START,
        'initializer_window_sha256': REGISTRY_SHA,
        'registry_global': 0x10C0A5B40,
        'registered_keys': sorted(REGISTRY),
        'registered_families': {str(k): v[2] for k, v in FAMILIES.items()},
        'imu_reader_offsets': list(IMU_OFFSETS), 'imu_reader_sizes': list(IMU_SIZES),
        'imu_reader_offset_modes': list(IMU_OFFSET_MODES),
        'imu_reader_size_modes': list(IMU_SIZE_MODES),
        'imu_fixed_header_bytes': 24, 'imu_fixed_header_reader_writer_agree': True,
        'comparison_only': True, 'complete_ipa_decoder_census': False,
        'physical_layout_verified': False, 'absence_of_device_emission_proven': False,
    }
