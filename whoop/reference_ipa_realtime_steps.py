"""WHOOP 5.83.0 serializer-derived Type41 step evidence; offline only."""
from collections import Counter
from dataclasses import dataclass
import hashlib
import re
import struct

IPA_SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
WRITER = 0x1019655A4
READER = 0x101965D34
WINDOWS = (
    (WRITER, 0x1019657D8, '0e931a592ce214897d875fb16cbc5d0bc4877617b42f403e7a9228762aed692d'),
    (READER, 0x101965E74, 'e952c277fe5ad065aa1cf6d179ce788e232ea4a73e5e926f1903fd7fdca1fbaf'),
)
# The writer concatenates eight fixed-width pieces and a padding Data piece.
# The fixed prefix is 23 bytes; an aligned 24-byte inner is a candidate only.
PREFIX = struct.Struct('<BBIIHHBII')
ALIGNED_INNER = 24


@dataclass(frozen=True)
class RealtimeStepsWriterCandidate:
    packet_type: int
    revision_raw: int
    sequence_raw: int
    epoch_low_raw: int
    epoch_high_raw: int
    step_count_raw: int
    on_off_body_raw: int
    reserved1_raw: int
    reserved2_raw: int
    padding_raw: bytes


def inspect_realtime_steps(inner: bytes) -> RealtimeStepsWriterCandidate | None:
    """Inspect an already CRC-qualified aligned shape, not admission or metrics."""
    if len(inner) != ALIGNED_INNER or inner[0] != 41:
        return None
    return RealtimeStepsWriterCandidate(*PREFIX.unpack_from(inner), inner[PREFIX.size:])


def count_realtime_steps_shape(inner: bytes, counts: Counter) -> None:
    if not inner or inner[0] != 41:
        return
    counts['ipa_realtime_steps_type41_observations'] += 1
    match = inspect_realtime_steps(inner)
    result = 'writer_shape_match' if match is not None else 'other_shape'
    counts[f'ipa_realtime_steps_type41_{result}'] += 1


def verify_reference_windows(report: str) -> None:
    if f'program_sha256={IPA_SHA}' not in report.splitlines():
        raise ValueError('wrong IPA hash')
    words = {}
    for address, raw in re.findall(r'^([0-9a-f]+) word=([0-9a-f]{8})$', report, re.M):
        addr, word = int(address, 16), int(raw, 16)
        if any(start <= addr < end for start, end, _ in WINDOWS):
            if addr in words and words[addr] != word:
                raise ValueError('conflicting word')
            words[addr] = word
    for start, end, sha in WINDOWS:
        try:
            raw = b''.join(words[a].to_bytes(4, 'little') for a in range(start, end, 4))
        except KeyError as exc:
            raise ValueError('incomplete reference window') from exc
        if hashlib.sha256(raw).hexdigest() != sha:
            raise ValueError('changed reference window')


def realtime_steps_metadata() -> dict:
    return {
        'program_sha256': IPA_SHA,
        'packet_type': 41, 'type_name': 'RealtimeStepsPacket',
        'type_descriptor': 0x10A978F74, 'writer': WRITER, 'reader': READER,
        'serializer_derived_prefix_bytes': PREFIX.size,
        'aligned_inner_candidate_bytes': ALIGNED_INNER,
        'candidate_offsets': {'type': 0, 'rev': 1, 'sequence': 2,
                              'epoch': 6, 'step_count': 12, 'on_off_body': 14,
                              'reserved1': 15, 'reserved2': 19, 'padding': 23},
        'comparison_only': True, 'reader_offset_table_verified': False,
        'physical_layout_verified': False, 'step_count_semantics_verified': False,
        'on_off_body_values_verified': False, 'timestamp_units_verified': False,
        'production_admission_changed': False, 'r24_equivalence_verified': False,
    }
