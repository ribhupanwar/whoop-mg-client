# Vital Accuracy V3 — evidence-only integration

This is a clean-room candidate batch. It adds no production Health Monitor value,
does not change RHR, HRV, Recovery, Stress or sleep scoring, and does not claim
WHOOP's proprietary weights. References: WO2016209491, WO2026198331A1;
LeonardSEO/wearable5.0 pinned 198f92ef99d668d23d4f14d64459199279ab52c6
(re/validate_own_strap.py and python/whoop5/experimental.py). No upstream code copied.

- Compare quality-gated median and exploratory stage/late/clean-beat weighted RMSSD.
- Evaluate fixed 60-second wall-clock RSA, no dropped-beat time compression.
  Linear detrending, Hann taper, ordinary and f^2 spectral agreement; reject
  weak peaks, sparse RR, artifact steps and insufficient nightly consensus.
- Compare the exact 40-second optical interval with overlapping RR, not a
  five-minute value from a different time. Count missing/disagreeing windows.
- Record unique V26 observed/usable seconds and relative pulse morphology.
  Optical coverage is limited to the latest drain, not a persisted overnight
  raw optical archive; no availability claim for older nights.
- Recovery diagnostics export carries candidates and refusal reasons only.

Independent exploratory Python replay of the 30 Nov and 1 Dec wearer CSVs
(no raw optical waveform in either CSV): 337/420 attempted 60s windows,
139/102 accepted spectral candidates, 121/69 agreeing within 2 rpm of nightly
candidate median (21.0/21.6 rpm); both fail majority-night gate.
This replay uses CSV estimated-stage labels, strict consecutive rows, and a
NumPy interpolation implementation, not the exact native Swift pipeline.
No private data committed. No improvement or medical validation claimed.

Remaining: exact native replay, paired WHOOP references across nights, validated
raw optical coverage and pulse polarity, independent respiratory reference,
adaptive NN correction and R21 breathing corroboration. Do not promote the
candidates or loosen gates merely to fill missing readings.
