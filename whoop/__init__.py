"""Clean-room WHOOP BLE protocol layer.

Original implementation written from publicly documented protocol facts for
interoperability with a device the user owns. Contains no vendor code, assets,
or binaries.
"""

from .crc import crc8, crc16_modbus, crc32
from .framing import (
    GEN4_PROFILE,
    GEN5_PROFILE,
    BandProfile,
    FrameReassembler,
    build_frame,
    parse_frame,
)
from .gatt import GEN4, GEN5, GattProfile, profile_for_service

__all__ = [
    "crc8",
    "crc16_modbus",
    "crc32",
    "BandProfile",
    "GEN4_PROFILE",
    "GEN5_PROFILE",
    "FrameReassembler",
    "build_frame",
    "parse_frame",
    "GattProfile",
    "GEN4",
    "GEN5",
    "profile_for_service",
]

# Type 51/52 decoder is experimental and unverified against hardware captures.
# Import directly from whoop.type51_52 if needed for research purposes.
from . import type51_52 as _type51_52_experimental
decode_type51_frame = _type51_52_experimental.decode_type51_frame
decode_type52_frame = _type51_52_experimental.decode_type52_frame
decode_type51_52 = _type51_52_experimental.decode_type51_52
Type5152Sample = _type51_52_experimental.Type5152Sample
IMUSample = _type51_52_experimental.IMUSample
PacketTypeRealtimeRaw = _type51_52_experimental.PacketTypeRealtimeRaw
PacketTypeHistorical = _type51_52_experimental.PacketTypeHistorical
REALTIME_IMU_STREAM = _type51_52_experimental.REALTIME_IMU_STREAM
HISTORICAL_IMU_STREAM = _type51_52_experimental.HISTORICAL_IMU_STREAM
REVISION_51 = _type51_52_experimental.REVISION_51
REVISION_52 = _type51_52_experimental.REVISION_52

__all__.extend([
    "decode_type51_frame",
    "decode_type52_frame",
    "decode_type51_52",
    "Type5152Sample",
    "IMUSample",
    "PacketTypeRealtimeRaw",
    "PacketTypeHistorical",
    "REALTIME_IMU_STREAM",
    "HISTORICAL_IMU_STREAM",
    "REVISION_51",
    "REVISION_52",
])