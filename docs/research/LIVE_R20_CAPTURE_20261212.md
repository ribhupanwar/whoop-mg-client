# Live R20 optical capture qualification — 2026-12-12

## Scope

Independent offline reassembly and CRC validation of the retained owner-run
capture `live-optical-r20_20261211_232605.log` (886,825 bytes).
The session identifies the daily-use WHOOP MG, firmware 50.44.1.0. No fresh
BLE connection or command was issued for this audit; no raw health data,
serial number, exact timestamps or sample values are committed.

Read the complete file in bounded 16 KiB windows, taking segment boundaries
only after all per-characteristic reassembly buffers were empty and a JSONL
line had completed. Count raw notification frames, not decoded frame mirrors.
Check Format-1 header CRC16 and padded-inner CRC32. Compare sample lengths,
signed ADC container bounds, rails and flatlines against the existing
Gen5V20Record layout.

## Results

| Observation | Count |
| --- | ---: |
| CRC-valid Format-1 frames | 94 |
| Live Type 43 / R20 frames | 90 |
| Command response frames | 4 |
| CRC/reassembly errors and malformed records | 0 |
| R20 layout failures | 0 |
| R20 frames at declared 25 Hz | 90 |
| Declared samples, all populated slots | 13,500 |
| Invalid signed ADC containers | 0 |
| Samples at ADC rails | 9 |
| Flatline populated slots | 0 |
| Clean driven 25 Hz frames | 90 |
| Populated driven slots | 360 |
| Clean driven slots | 356 |
| Populated zero-drive slots | 180 |
| Clean zero-drive slots | 180 |
| R20 frames with active zero-drive block | 90 |

The configuration is AFE 4 / collection configuration 0 in every frame;
all leading group flags and the trailing padding byte are zero. Each of
the 90 frames has 25 samples in both detectors of zero-based groups 0, 3
and 4. Groups 1 and 2 are empty. Groups 0 and 4 are driven; group 3 is
zero-drive. Four driven slots in group 0 fail the rail-free criterion.
Group 4 retains both clean slots in all frames.

Record index and seconds advance by one across all 89 adjacent transitions.
Subsecond values are unchanged in 87 transitions and change in two, so
record-index continuity alone does not establish an uninterrupted exact
sample clock. The current burst reset policy is intentionally unchanged.

The capture supports the explicitly separated Type-43/R20 live route in
this PR and the existing group layout. A zero-drive block may contain
varying, nonrail ADC codes; that does not make it a second illuminated
channel. Clean driven slots are structural signal-quality evidence, not
proof of wavelength identity, physiological agreement, or calibrated SpO2.

## Follow-up implementation

- Count clean driven slots, distinct driven blocks and clean zero-drive slots
  using the same 25 Hz, full-count, nonrail, nonflatline eligibility predicate.
- Preserve the existing any-clean-driven-channel gate. In live diagnostics
  separately count frames with at least two driven blocks.
- Keep a separate observed-frame denominator in an optional coverage object
  so legacy diagnostic exports retain their totals without falsely presenting
  unknown historical slot coverage as zero.
- Add synthetic regression tests for rail rejection, two driven groups,
  dark-only observations, non-25-Hz input and legacy serialization.

No new optical producer commands, sensor settings, BLE changes, archive
writes or physiological scoring changes. No absolute wavelength assignments
or calibration coefficients. The existing historical optical burst algorithms
are not changed or promoted by these diagnostic counts.

## Remaining validation

The 90-frame live capture was independently checked here, but no native iOS
replay or paired respiration/oxygen reference was run. New exact-head CI is
required. PR #573 remains draft pending its native replay and visual gates.
V26 signed anchor handling is already present in current main in both Swift
and Python; do not duplicate that implementation from older draft #438.

## Downstream candidate correction

The original follow-up above qualified capture and feature-provider evidence,
but both V20 candidate builders still admitted clean, nonflat zero-drive
slots. The captured MG configuration contains precisely this ambient group.
Exclude it before pulse and RIIV/RIAV candidate accumulation, while retaining
raw observations and ambient quality counters. Preserve the existing pulse
two-block agreement rule and the respiratory single-driven-block research
candidate policy. A driven slot that becomes dark cannot rejoin the same
window. Advance the derived optical burst recipe from 2 to 3 so stale
candidates cannot be reused after upgrade. Do not alter production RSA,
calibration, BLE commands or raw history. Add synthetic positive and negative
consumer regression cases; native CI and retained-night before/after replay
are required before claiming improved physiological accuracy.

