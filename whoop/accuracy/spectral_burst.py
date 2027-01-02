"""Non-gating diagnostic decoders for Maverick 50.41.1.0 R18 inner[25..27] telemetry.

- `decode_cardiac_flag_diagnostics`: exposes firmware-proven bits in `inner[25]`
  (`cardiacFlags`) without modifying any protected scoring algorithm.
- `parse_spectral_bursts`: decodes the `0x0af910` 5-byte-stride 2048-pt 25 Hz
  FFT spectral-peak stream carried inside `inner[26]` and framed by
  `inner[27] & 0x80` (1-second start marker, capped at 460 s / `0x1cc`).
"""
from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

MAX_SPECTRAL_BURST_SECONDS = 460  # cmp r3, #0x1cc at 0x0afab2
SPECTRAL_FRAME_STRIDE = 5


@dataclass(frozen=True)
class SpectralPeakFrame:
    offset_s: int
    peak1_bpm: int
    peak2_bpm: int
    peak3_bpm: int
    db1_raw: int
    db2_raw: int


@dataclass(frozen=True)
class SpectralBurst:
    start_unix: int
    length_s: int
    frames: tuple[SpectralPeakFrame, ...]


def decode_cardiac_flag_diagnostics(cardiac_flags: int | None) -> dict[str, bool | None]:
    """Decode diagnostic-only `inner[25]` bit meanings traced in 50.41.1.0.

    Returns `None` for every field when `cardiac_flags` is absent.
    Never modifies HR, HRV, RR, Sleep, Recovery, or Stress scoring.
    """
    if cardiac_flags is None:
        return {
            "ppg_gate_bit0": None,
            "strap_fit_state2_bit3": None,
            "ch1_spectral_ratio_low_bit4": None,
            "ch2_spectral_ratio_low_bit5": None,
            "multimodal_gt5_peaks_bit6": None,
            "fft_hr_disagreement_gt10bpm_bit7": None,
        }
    cf = int(cardiac_flags) & 0xFF
    return {
        "ppg_gate_bit0": bool(cf & 0x01),
        "strap_fit_state2_bit3": bool(cf & 0x08),
        "ch1_spectral_ratio_low_bit4": bool(cf & 0x10),
        "ch2_spectral_ratio_low_bit5": bool(cf & 0x20),
        "multimodal_gt5_peaks_bit6": bool(cf & 0x40),
        "fft_hr_disagreement_gt10bpm_bit7": bool(cf & 0x80),
    }


def parse_spectral_bursts(
    samples: Iterable[tuple[int, int | None, int | None]],
) -> list[SpectralBurst]:
    """Parse contiguous 5-byte-stride FFT spectral-peak bursts from `(unix, inner26, inner27)`.

    A burst starts on `inner27 & 0x80` and continues while timestamps increment
    by exactly 1 second (up to `MAX_SPECTRAL_BURST_SECONDS = 460`).
    Only complete 5-byte frames are emitted.
    """
    ordered = sorted(samples, key=lambda row: row[0])
    bursts: list[SpectralBurst] = []
    i = 0
    n = len(ordered)
    while i < n:
        u0, b26, b27 = ordered[i]
        if b26 is None or b27 is None or not (b27 & 0x80):
            i += 1
            continue
        buf: list[int] = [int(b26) & 0xFF]
        prev_u = u0
        j = i + 1
        while j < n and len(buf) < MAX_SPECTRAL_BURST_SECONDS:
            uj, bj26, bj27 = ordered[j]
            if uj != prev_u + 1 or bj26 is None or bj27 is None:
                break
            if bj27 & 0x80:
                break
            buf.append(int(bj26) & 0xFF)
            prev_u = uj
            j += 1
        frames = tuple(
            SpectralPeakFrame(
                offset_s=k,
                peak1_bpm=buf[k],
                peak2_bpm=buf[k + 1],
                peak3_bpm=buf[k + 2],
                db1_raw=buf[k + 3],
                db2_raw=buf[k + 4],
            )
            for k in range(0, len(buf) - (len(buf) % SPECTRAL_FRAME_STRIDE), SPECTRAL_FRAME_STRIDE)
        )
        bursts.append(SpectralBurst(start_unix=u0, length_s=len(buf), frames=frames))
        i = j
    return bursts
