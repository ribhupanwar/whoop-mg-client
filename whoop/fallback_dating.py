"""Clean-room implementation of Data Range span fallback dating.

Reverse engineered from Sixteen 2.0.11:
  "Strap RTC INVALID after %d retries — enabling Data Range fallback dating:
   records will be dated from the strap's banked span instead of being dropped. Raw: %s"
  "DATING records from the Data Range span"

When a wearable strap loses RTC sync (battery depletion, cold boot before NTP),
records may be banked with relative or zero unix timestamps. When the host
client cannot synchronize the RTC after 3 retries, fallback dating enables
interpolating timestamps across the verified Data Range span rather than
permanently dropping vital telemetry.
"""

from typing import Optional
from whoop.data_range import DataRangeResponse, MIN_PLAUSIBLE_UNIX, MAX_PLAUSIBLE_UNIX


class DataRangeFallbackDater:
    """Manages RTC synchronization retry counting and fallback span dating."""

    MAX_RTC_SYNC_RETRIES: int = 3
    MAX_PLAUSIBLE_SPAN_SECONDS: int = 30 * 86400  # 30 days

    def __init__(self, max_retries: int = MAX_RTC_SYNC_RETRIES) -> None:
        self.max_retries = max_retries
        self.rtc_sync_failures: int = 0
        self.is_fallback_dating_enabled: bool = False
        self.active_data_range: Optional[DataRangeResponse] = None
        self.records_dated_count: int = 0

    def note_rtc_failure(self) -> bool:
        """Records an RTC synchronization failure. Returns whether fallback dating was engaged."""
        self.rtc_sync_failures += 1
        if self.rtc_sync_failures >= self.max_retries and self._is_data_range_valid(self.active_data_range):
            self.is_fallback_dating_enabled = True
        return self.is_fallback_dating_enabled

    def note_rtc_synchronized(self) -> None:
        """Records successful RTC synchronization. Resets failures and disables fallback dating."""
        self.rtc_sync_failures = 0
        self.is_fallback_dating_enabled = False

    def set_data_range(self, data_range: Optional[DataRangeResponse]) -> None:
        """Updates the active verified data range response."""
        self.active_data_range = data_range
        if self.rtc_sync_failures >= self.max_retries and self._is_data_range_valid(data_range):
            self.is_fallback_dating_enabled = True
        elif not self._is_data_range_valid(data_range):
            self.is_fallback_dating_enabled = False

    @classmethod
    def _is_data_range_valid(cls, data_range: Optional[DataRangeResponse]) -> bool:
        if data_range is None:
            return False
        if not data_range.has_valid_ring_geometry or not data_range.has_backlog:
            return False
        if data_range.oldest_unix is None or data_range.newest_unix is None:
            return False
        if not (MIN_PLAUSIBLE_UNIX <= data_range.oldest_unix <= MAX_PLAUSIBLE_UNIX):
            return False
        if not (MIN_PLAUSIBLE_UNIX <= data_range.newest_unix <= MAX_PLAUSIBLE_UNIX):
            return False
        if data_range.newest_unix < data_range.oldest_unix:
            return False
        span = data_range.newest_unix - data_range.oldest_unix
        return span <= cls.MAX_PLAUSIBLE_SPAN_SECONDS

    def date_record(
        self,
        sample_unix: int,
        record_index: int,
        first_index_in_batch: int = 0,
        total_records_in_batch: int = 1,
    ) -> Optional[int]:
        """Dates a record. If sample_unix is plausible (> 600M), returns sample_unix.
        
        If sample_unix is unanchored (<= 0), and fallback dating is enabled with a valid
        range span, interpolates timestamp across the range. Otherwise returns None.
        """
        # If timestamp is already plausible, keep it verbatim
        if sample_unix >= MIN_PLAUSIBLE_UNIX:
            return sample_unix

        if not self.is_fallback_dating_enabled or not self._is_data_range_valid(self.active_data_range):
            return None

        assert self.active_data_range is not None
        assert self.active_data_range.oldest_unix is not None
        assert self.active_data_range.newest_unix is not None

        oldest = self.active_data_range.oldest_unix
        newest = self.active_data_range.newest_unix
        span = newest - oldest

        if total_records_in_batch <= 1:
            ratio = 1.0
        else:
            offset = max(0, record_index - first_index_in_batch)
            ratio = min(1.0, max(0.0, float(offset) / float(total_records_in_batch - 1)))

        interpolated = oldest + int(round(ratio * span))
        clamped = max(oldest, min(newest, interpolated))
        self.records_dated_count += 1
        return clamped
