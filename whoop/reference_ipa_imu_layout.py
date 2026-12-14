"""WHOOP 5.83.0 serializer-derived dedicated IMU evidence; offline only."""
from collections import Counter
from dataclasses import dataclass
import struct

IPA_SHA = 'c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e'
TYPE_NAMES = {
    35: 'CommandEnvelopePacket', 36: 'ResponseEnvelopePacket',
    37: 'CommandEnvelopePacket', 38: 'ResponseEnvelopePacket',
    40: 'RealtimeHRPacketRevRouter', 41: 'RealtimeStepsPacket',
    43: 'StrapSensorDataEnvelopePacket', 47: 'StrapSensorDataEnvelopePacket',
    48: 'EventEnvelopePacket', 49: 'HistoricalMetadataEventEnvelopePacket',
    50: 'EventEnvelopePacket', 51: 'IMUPacket', 52: 'IMUPacket',
    53: 'BatteryPackRelativeEventEnvelopePacket',
    54: 'BatteryPackEventEnvelopePacket',
    55: 'BatteryPackConsoleLogEnvelopePacket',
    56: 'BatteryPackHistoricalMetadataEventEnvelopePacket',
}
# Derived from serializer byte concatenation, not Swift heap offsets.
# Reader tables independently corroborate this fixed header in the pinned IPA.
# Physical MG layout, dynamic array and padding acceptance are not established.
HEADER = struct.Struct('<4BIHIHBBHHH')
MAX_INNER = 65520
AXES = ('accelX', 'accelY', 'accelZ', 'gyroX', 'gyroY', 'gyroZ')


@dataclass(frozen=True)
class IMUWriterCandidate:
    packet_type: int
    revision_raw: int
    flags_raw: int
    reserved_raw: int
    epoch_word_raw: int
    epoch_fraction_raw: int
    metric_sequence_raw: int
    sub_sequence_raw: int
    accel_range_raw: int
    gyro_range_raw: int
    sample_rate_raw: int
    accel_count: int
    gyro_count: int
    axes_raw: tuple[tuple[int, ...], ...]
    padding_raw: bytes


def _matches_extent(inner: bytes, count_offset: int, data_offset: int) -> bool:
    if (len(inner) < data_offset or len(inner) > MAX_INNER
            or len(inner) % 4 or inner[0] not in (51, 52)):
        return False
    a, g = struct.unpack_from('<HH', inner, count_offset)
    end = data_offset + 6 * (a + g)
    return ((end + 3) & ~3) == len(inner)


def inspect_imu_writer_candidate(inner: bytes) -> IMUWriterCandidate | None:
    """Return raw words for a structurally matching CRC-qualified candidate.

    This does not establish acquisition time, signedness, calibration, actual
    packet provenance, or decoder admission. Keep even nonzero padding raw.
    """
    if not _matches_extent(inner, 20, HEADER.size):
        return None
    fields = HEADER.unpack_from(inner)
    a, g = fields[-2:]
    offset = HEADER.size
    axes = []
    for n in (a, a, a, g, g, g):
        axes.append(struct.unpack_from(f'<{n}H', inner, offset))
        offset += 2 * n
    return IMUWriterCandidate(*fields, tuple(axes), inner[offset:])


def count_reference_imu_shape(inner: bytes, counts: Counter) -> None:
    """Compare both bounded layout hypotheses without altering any decoder."""
    if not inner or inner[0] not in (51, 52):
        return
    counts['ipa_imu_type_observations'] += 1
    old = _matches_extent(inner, 16, 20)
    writer = _matches_extent(inner, 20, 24)
    result = ('both' if old and writer else 'writer_only' if writer
              else 'older_only' if old else 'neither')
    counts[f'ipa_imu_type_{inner[0]}_{result}'] += 1
    counts[f'ipa_imu_shape_{result}'] += 1


def ipa_imu_layout_metadata() -> dict:
    return {
        'program_sha256': IPA_SHA,
        'type_names': {str(k): v for k, v in TYPE_NAMES.items()},
        'imu_type_descriptor': 0x10A978BB8,
        'serializer_address': 0x10192DDC4,
        'reader_address': 0x10192EDE4,
        'header_bytes_writer_candidate': HEADER.size,
        'older_count_offsets': [16, 18],
        'writer_count_offsets': [20, 22],
        'writer_axis_start': 24,
        'axis_order': list(AXES),
        'axis_word_bytes': 2,
        'reader_offset_table': 0x1098E0678,
        'reader_offset_modes': 0x1098E0710,
        'reader_size_table': 0x1098E0728,
        'reader_size_modes': 0x1098E07C0,
        'reader_tables_verified': True,
        'reader_writer_fixed_header_agreement': True,
        'physical_layout_verified': False,
        'signedness_and_scale_verified': False,
        'timestamp_units_verified': False,
        'comparison_only': True,
        'production_admission_changed': False,
    }
