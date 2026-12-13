"""Aggregate, research-only optical wire coverage for archive-copy replay.

No waveform values are returned in the report; no physiological estimates,
new wire acceptance rules, physical scales or changes to legacy decode_v26.
"""
from __future__ import annotations

import struct
from collections import Counter
from dataclasses import dataclass, field

from .records import DELTA_RAILS, V26_DELTA_OFFSET, V26_DELTA_COUNT, V26_SAMPLE_COUNT
from .records import V26Waveform, V22ResearchRecord


@dataclass
class V26WireCoverage:
    frames: int = 0
    declared_samples: int = 0
    retained_prefix_samples: int = 0
    ambiguous_frames: int = 0
    ambiguous_suffix_samples: int = 0
    approximate_out_of_range_codes: int = 0
    approximate_adc_rail_codes: int = 0
    rates_hz: Counter[int] = field(default_factory=Counter)

    def record(self, inner: bytes, wave: V26Waveform) -> None:
        """Inspect the same validated raw record and decoded prefix as Swift.

        The full cumulative reconstruction after a rail is only a transmitted
        approximation. Never send that suffix to the pulse estimator.
        """
        deltas = struct.unpack_from(f"<{V26_DELTA_COUNT}h", inner, V26_DELTA_OFFSET)
        first_ambiguous = next((i + 1 for i, d in enumerate(deltas) if d in DELTA_RAILS), None)
        code = wave.samples[0]
        codes = [code]
        for delta in deltas:
            code += delta
            codes.append(code)
        self.frames += 1
        self.declared_samples += V26_SAMPLE_COUNT
        self.retained_prefix_samples += len(wave.samples)
        self.rates_hz[wave.sample_rate_hz] += 1
        if first_ambiguous is not None:
            self.ambiguous_frames += 1
            self.ambiguous_suffix_samples += V26_SAMPLE_COUNT - first_ambiguous
        self.approximate_out_of_range_codes += sum(not -524288 <= x <= 524287 for x in codes)
        self.approximate_adc_rail_codes += sum(x in (-524288, 524287) for x in codes)

    def summary(self) -> dict:
        return {
            "frames": self.frames,
            "declared_samples": self.declared_samples,
            "retained_prefix_samples": self.retained_prefix_samples,
            "ambiguous_frames": self.ambiguous_frames,
            "ambiguous_suffix_samples": self.ambiguous_suffix_samples,
            "approximate_out_of_range_codes": self.approximate_out_of_range_codes,
            "approximate_adc_rail_codes": self.approximate_adc_rail_codes,
            "rates_hz": dict(sorted(self.rates_hz.items())),
        }


@dataclass
class V22LayoutCoverage:
    frames: int = 0
    known_layout_frames: int = 0
    opaque_frames: int = 0
    known_tags: Counter[int] = field(default_factory=Counter)
    opaque_reasons: Counter[str] = field(default_factory=Counter)
    ambiguous_optical_windows: int = 0
    tag6_frames: int = 0
    tag6_raw_axis_samples: int = 0
    tag6_suffix_high_byte_nonzero_frames: int = 0
    tag3_writer_candidate_frames: int = 0
    tag3_writer_candidate_samples: int = 0
    tag3_unwritten_nonzero_words: int = 0
    tag3_unwritten_rail_words: int = 0

    def record(self, record: V22ResearchRecord) -> None:
        self.frames += 1
        tag6 = record.tag6_wire_fields
        if tag6 is not None:
            self.tag6_frames += 1
            self.tag6_raw_axis_samples += sum(len(axis) for axis in tag6.acceleration_axes_raw)
            self.tag6_suffix_high_byte_nonzero_frames += int(not tag6.suffix_high_byte_zero)
        candidate = record.tag3_firmware_layout
        if candidate is not None:
            self.tag3_writer_candidate_frames += 1
            self.tag3_writer_candidate_samples += sum(
                1 + len(window.deltas) for window in candidate.windows)
            self.tag3_unwritten_nonzero_words += sum(
                word != 0 for word in candidate.unwritten_words_raw)
            self.tag3_unwritten_rail_words += sum(
                word in (0x8000, 0x7FFF) for word in candidate.unwritten_words_raw)
        tagged = record.tagged_fields
        queued = record.queued_optical
        if tagged is not None:
            self.known_layout_frames += 1
            self.known_tags[record.tag] += 1
            self.ambiguous_optical_windows += sum(
                window.first_ambiguous_index is not None for window in tagged.windows)
        elif queued is not None:
            self.known_layout_frames += 1
            self.known_tags[record.tag] += 1
            self.ambiguous_optical_windows += int(queued.first_ambiguous_index is not None)
        else:
            self.opaque_frames += 1
            if record.raw_body[1] != 0:
                reason = "unsupported_subversion"
            elif record.tag == 9:
                reason = "unsupported_queued_channel"
            else:
                reason = "unsupported_tag"
            self.opaque_reasons[reason] += 1

    def summary(self) -> dict:
        return {
            "frames": self.frames,
            "known_layout_frames": self.known_layout_frames,
            "opaque_frames": self.opaque_frames,
            "known_tags": dict(sorted(self.known_tags.items())),
            "opaque_reasons": dict(sorted(self.opaque_reasons.items())),
            "ambiguous_optical_windows": self.ambiguous_optical_windows,
            "tag6_raw_layout": {
                "frames": self.tag6_frames,
                "raw_axis_samples": self.tag6_raw_axis_samples,
                "suffix_high_byte_nonzero_frames": self.tag6_suffix_high_byte_nonzero_frames,
            },
            "tag3_firmware_layout_candidate": {
                "frames": self.tag3_writer_candidate_frames,
                "writer_candidate_samples": self.tag3_writer_candidate_samples,
                "unwritten_nonzero_words": self.tag3_unwritten_nonzero_words,
                "unwritten_rail_words": self.tag3_unwritten_rail_words,
            },
        }
