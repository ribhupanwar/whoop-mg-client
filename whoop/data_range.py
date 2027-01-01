"""Decoder and data structures for WHOOP 5.0 / MG GET_DATA_RANGE command response (opcode 0x22 / 34)."""

from __future__ import annotations

import struct
from dataclasses import dataclass
from typing import Optional

DATA_RANGE_BODY_LEN = 65
MIN_PLAUSIBLE_UNIX = 1_600_000_000
MAX_PLAUSIBLE_UNIX = 2_500_000_000


@dataclass(frozen=True)
class DataRangeResponse:
    revision: int
    raw_old_page: int
    read_page: int
    write_page: int
    trim_page: int
    wrap_count: int
    total_pages: int
    used_records: int
    free_records: int
    oldest_unix: Optional[int]
    trim_unix: Optional[int]
    current_read_unix: Optional[int]
    newest_unix: Optional[int]

    @property
    def has_valid_ring_geometry(self) -> bool:
        """True when ring buffer cursors fall strictly inside a non-empty ring."""
        if self.total_pages <= 0:
            return False
        return (
            self.write_page < self.total_pages
            and self.trim_page < self.total_pages
            and self.read_page < self.total_pages
            and self.raw_old_page < self.total_pages
        )

    @property
    def pages_behind(self) -> int:
        """Calculate pages behind taking ring wrap into account.

        Returns 0 instead of negative or overflowing counts if cursors exceed total_pages.
        """
        if self.total_pages <= 0 or self.write_page >= self.total_pages or self.trim_page >= self.total_pages:
            return 0
        if self.write_page >= self.trim_page:
            return self.write_page - self.trim_page
        return (self.write_page + self.total_pages) - self.trim_page

    @property
    def has_usable_range(self) -> bool:
        """Only known revision with valid ring geometry can support decisions."""
        return self.is_valid_revision and self.has_valid_ring_geometry

    @property
    def validated_pages_behind(self) -> Optional[int]:
        """Pages behind when ring geometry is valid, else None."""
        return self.pages_behind if self.has_usable_range else None

    @property
    def has_zero_backlog(self) -> bool:
        """True only with valid ring geometry and both pages_behind == 0 and used_records == 0."""
        return self.has_usable_range and self.pages_behind == 0 and self.used_records == 0

    @property
    def has_backlog(self) -> bool:
        """True when ring geometry is valid and pages or active-page records remain."""
        return self.has_usable_range and (self.pages_behind > 0 or self.used_records > 0)

    @property
    def has_clock_anchor(self) -> bool:
        """True when newest_unix is a plausible synchronized timestamp."""
        return self.has_usable_range and self.newest_unix is not None

    @property
    def is_empty(self) -> bool:
        """True if ring geometry is valid and the strap reports no clock anchor or zero backlog."""
        return self.has_usable_range and (
            self.newest_unix is None or (self.pages_behind == 0 and self.used_records == 0)
        )

    @property
    def is_valid_revision(self) -> bool:
        """True when the response carries the verified Gen5 revision-1 tag."""
        return self.revision == 1

    @property
    def is_all_zero_failure(self) -> bool:
        """True for the `[1] + 64*0` failure/timeout payload documented in whoop-rs."""
        return (
            self.revision == 1
            and self.raw_old_page == 0
            and self.read_page == 0
            and self.write_page == 0
            and self.trim_page == 0
            and self.wrap_count == 0
            and self.total_pages == 0
            and self.used_records == 0
            and self.free_records == 0
            and self.oldest_unix is None
            and self.trim_unix is None
            and self.current_read_unix is None
            and self.newest_unix is None
        )

    @property
    def expected_free_records(self) -> int:
        """Derived capacity formula verified 1,981/1,981 on MG wire captures."""
        if self.total_pages <= 0:
            return 0
        return 15 * max(0, self.total_pages - self.pages_behind)

    @property
    def has_consistent_free_records(self) -> bool:
        """True when `free_records` matches `15 * (total_pages - pages_behind)`."""
        return self.has_usable_range and self.free_records == self.expected_free_records


def _parse_unix(val: int) -> Optional[int]:
    if MIN_PLAUSIBLE_UNIX <= val <= MAX_PLAUSIBLE_UNIX:
        return val
    return None


def decode_data_range_response(body: bytes) -> Optional[DataRangeResponse]:
    """Decode the 65-byte body of a GET_DATA_RANGE (0x22) response."""
    if len(body) < DATA_RANGE_BODY_LEN:
        return None

    revision = body[0]
    # Offsets:
    # 0: u8 revision
    # 1: u32 raw_old_page
    # 5: u32 read_page
    # 9: u32 write_page
    # 13: u32 trim_page
    # 17: u32 wrap_count
    # 21: u32 total_pages
    # 25: u32 used_records
    # 29: u32 free_records
    # 33: u32 oldest_unix + 37: u32 oldest_subsec
    # 41: u32 trim_unix + 45: u32 trim_subsec
    # 49: u32 read_unix + 53: u32 read_subsec
    # 57: u32 newest_unix + 61: u32 newest_subsec
    fields = struct.unpack_from("<B8I8I", body, 0)
    rev = fields[0]
    raw_old = fields[1]
    read_p = fields[2]
    write_p = fields[3]
    trim_p = fields[4]
    wrap_c = fields[5]
    total_p = fields[6]
    used_rec = fields[7]
    free_rec = fields[8]

    oldest_s = fields[9]
    # fields[10] is oldest_subsec
    trim_s = fields[11]
    # fields[12] is trim_subsec
    read_s = fields[13]
    # fields[14] is read_subsec
    newest_s = fields[15]
    # fields[16] is newest_subsec

    return DataRangeResponse(
        revision=rev,
        raw_old_page=raw_old,
        read_page=read_p,
        write_page=write_p,
        trim_page=trim_p,
        wrap_count=wrap_c,
        total_pages=total_p,
        used_records=used_rec,
        free_records=free_rec,
        oldest_unix=_parse_unix(oldest_s),
        trim_unix=_parse_unix(trim_s),
        current_read_unix=_parse_unix(read_s),
        newest_unix=_parse_unix(newest_s),
    )


class DataRangeCrcGate:
    """Manages CRC validation tolerance for GET_DATA_RANGE command responses.

    Derived from Sixteen 2.0.11 clean-room reverse engineering:
    - "GET_DATA_RANGE reply failed its CRC %d times in a row. Standing the CRC gate down for this connection:
       a CRC we compute wrongly must not disable the range latch outright."
    - "GET_DATA_RANGE reply FAILED its CRC (...). Not latching the strap's banked span from a frame we cannot verify:
       a partial span would narrow the ingest gate and could make a live strap read as caught up."
    """

    def __init__(self, max_consecutive_failures: int = 3) -> None:
        self.max_consecutive_failures = max_consecutive_failures
        self.consecutive_failures = 0
        self.is_stood_down = False

    def validate(self, body: bytes, expected_crc: int) -> tuple[bool, bool]:
        """Validate body against expected CRC32.

        Returns (is_valid, is_stood_down):
        - If CRC matches: resets failure counter, returns (True, False).
        - If CRC fails: increments failure count. If failure count >= max_consecutive_failures,
          stands down the gate to prevent framing mismatches from permanently wedging the latch: returns (True, True).
        - If CRC fails and gate is not stood down: returns (False, False).
        """
        import zlib

        computed = zlib.crc32(body) & 0xFFFFFFFF
        if computed == expected_crc:
            self.consecutive_failures = 0
            self.is_stood_down = False
            return True, False

        self.consecutive_failures += 1
        if self.consecutive_failures >= self.max_consecutive_failures:
            self.is_stood_down = True
            return True, True
        return False, False

    def reset(self) -> None:
        self.consecutive_failures = 0
        self.is_stood_down = False

