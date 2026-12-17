# RSA and RR beat-timing accuracy — findings (2026-12-07)

Scope: whether the respiratory-regularity feature (V1 `SleepStager.respRegularity`, production weight 0.6 Deep versus REM) and the RMSSD/NN-coverage shadow features can be trusted given how beat times are assigned. Shadow research only. Production respiration and V1 staging are unchanged. No Deep dwell model trained on STRAP's own predicted stages.

Evidence labels:
- VERIFIED-REPO: stated in repository documentation or code, marked as verified there (not re-verified against hardware here).
- CODE: read directly from the Swift implementation at the head used.
- HYPOTHESIS: not established; tested here only as a hypothesis.
- SIMULATED: result of the synthetic model in tools/research/rsa_timing_sim.py. It shows behaviour under the stated generative model, not STRAP physiology.

## 1. Packet semantics: verified versus not established

VERIFIED-REPO (docs/research/WHOOP_BLE_FIELD_VALIDATION.md, V18 header):
- record_index u32 (monotonic counter), unix u32 (epoch seconds), subsec_q15 u16 (sub-second fraction). Timestamp t = unix + subsec_q15 / 32768. Marked CAPTURE_VERIFIED there.
- The record timestamp is attached to the record, not to individual beats.

VERIFIED-REPO (docs/research/WHOOP5_MG_REFERENCE_IMPLEMENTATION_MATRIX.md, docs/research/STRAP_SENSOR_ACCURACY_VALIDATION.md):
- V18 RR count at inner offset 15 (declared count, at most 4). RR values are int16 little-endian at offsets 16 to 23, in milliseconds, accepted in 200 to 3000 ms. Matrix states the unit is true milliseconds.
- Parity with the OpenStrap reference is stated as identical for this layout.

CODE (ios/Strap/Analysis/Hrv.swift):
- Comment: "Multiple genuine beats can share a packet-second timestamp. The caller must deduplicate whole packets before flattening beats." So the code already assumes several beats per packet share one second.

NOT ESTABLISHED (no document or code states this):
- Whether subsec_q15 is the time of the first beat, the last beat, the packet emission time, or another reference.
- The temporal order of the declared RR values inside a packet (earliest first, or latest first).
- Whether the packet holds only beats since the previous packet, or a fixed-length window that may overlap.
- Whether a packet is emitted for seconds with no beats.
- Sub-second beat timing of any kind. The current code assumes none (see section 2).

Note: docs/research/phase15/PHASE15_RR_PACKET_QUALITY_AUDIT.md describes a different RR layout (count at 0x09, up to 7 intervals at 0x0A). It is not the V18 layout and must not be used to infer V18 semantics.

Conclusion for question 1 (record timestamp reference): not answerable from the repository. A capture-based test is required (section 5).

## 2. What the app currently does with beat times (CODE)

- Each packet's RR values are assigned times within its second as s + i / n (synthetic spread). This is the only beat-time model in V1 and in the shadow rrQuality.
- RMSSD uses the RR values, not the times. Times only decide pair contiguity (floor difference at most 1 second).
- RSA (contiguousRespRegularity) resamples the RR series on a 4 Hz grid using the times. So respiratory regularity depends directly on the beat-time assignment.
- Minimum run for RSA: 12 beats and 16 grid samples (about 4 seconds).

## 3. Hypotheses tested (SIMULATED, synthetic physiology)

H_synth (current app): synthetic spread within the second.
H_last: subsec_q15 is the last beat's time; earlier beats are reconstructed backwards by subtracting RR.
H_first: subsec_q15 is the first beat's time; later beats are reconstructed forwards by adding RR.
Truth: the simulated beat times.

Generative model: sinusoidal RSA at 0.25 Hz; beat noise 1% of mean RR; 600 s segments; 12 seeds per cell; packet per second carrying the beats in that second (cap 4 slots); conditions clean, 10% of packets missing, 5% duplicate packets (deduplicated per second as the stager does).

### 3.1 Timing error (clean, RSA amplitude 0.04)

| Heart rate (bpm) | H_synth RMS error (ms) | H_last / H_first error (ms) |
|---|---|---|
| 40 | 483 | 0 |
| 45 | 436 | 0 |
| 50 | 376 | 0 |
| 55 | 329 | 0 |
| 60 | 193 | 0 |
| 65 | 284 | 0 |

The anchor hypotheses are exact by construction under the simulation, because the simulation's RR values are noise-free relative to the anchors. This is an upper bound. It shows that if subsec_q15 is a precise beat anchor, a relative timeline can be recovered within a packet. It says nothing about whether that holds on hardware.

### 3.2 Gap rule: beat-pair survival and RMSSD (clean, 300 s, truth timing)

| Heart rate | Pair survival (floor-second rule) | RMSSD, all successive pairs (ms) | RMSSD, contiguous only (ms) |
|---|---|---|---|
| 40 | 0.50 | 81.7 | 81.6 |
| 45 | 0.67 | 68.8 | 73.8 |
| 50 | 0.80 | 57.4 | 57.9 |
| 55 | 0.91 | 49.2 | 49.2 |
| 60 | 0.98 | 42.5 | 42.5 |
| 65 | 1.00 | 37.0 | 37.0 |

Finding: at 40–50 bpm, the floor-second contiguity rule drops a large share of consecutive pairs, because adjacent beats more than one second apart in whole-second floors are cut. RMSSD values are similar, but the surviving pairs are a selected subset (they favour shorter RR intervals). The bias is up to about 7% at 45 bpm in this model. Not large, but systematic in the direction of low heart rate.

### 3.3 Respiratory run availability (clean, 600 s)

- 40, 45 and 50 bpm: no RSA value computed for any seed, under the truth timing and under H_synth. Runs of at least 12 beats are not produced under the floor-second rule.
- 55 bpm: RSA available for all seeds under clean conditions; 17% of seeds unavailable with 10% missing packets.
- 60 and 65 bpm: available for all seeds.

Finding: the respiratory-regularity term is structurally unavailable at the heart rates typical of deep sleep, under the current contiguity rule and the stated minimum run. This is independent of the timing hypothesis. A systematic missingness that tracks low heart rate is a validation hazard: a feature that is absent in the stage most associated with low heart rate changes the classifier's behaviour exactly where it matters. This must be checked on retained nights before any change.

### 3.4 Feature baseline with no respiratory modulation (A = 0)

| Heart rate | FFT peak fraction, truth | FFT, H_synth | Lomb-Scargle peak fraction, truth | Lomb-Scargle, H_synth |
|---|---|---|---|---|
| 55 | 0.649 | 0.630 | 0.050 | 0.043 |
| 60 | 0.072 | 0.065 | 0.079 | 0.074 |
| 65 | 0.035 | 0.036 | 0.079 | 0.073 |

Finding: the V1 peak-fraction statistic has a non-zero baseline that depends on run length. At 55 bpm the runs are short, so the 0.15–0.40 Hz band contains only about four DFT bins. The peak then takes a large share of the band by chance (0.65 with no respiration at all). This is a statistic-validity defect, independent of timing. Lomb-Scargle on the same runs has a much more stable baseline (0.04–0.08).

Consequence hypothesis (HYPOTHESIS, to test on retained nights): short low-heart-rate runs inflate the respiratory feature, so the Deep term (weight +0.6 times z) would receive false support in low-heart-rate epochs. Section 3.3 says the feature is absent at 40–50 bpm, so the inflation would occur at roughly 55 bpm. Whether this moves Deep or REM classification in practice is not measured here.

### 3.5 Discrimination between strong and no respiratory modulation (A = 0.08 versus A = 0)

| Heart rate | FFT, truth | FFT, H_synth | Lomb-Scargle, truth | Lomb-Scargle, H_synth |
|---|---|---|---|---|
| 55 | 1.70 | 2.18 | 0.78 | 2.31 |
| 60 | 5.29 | 6.55 | 8.91 | 4.26 |
| 65 | 7.33 | 18.43 | 18.60 | 6.44 |

Findings:
- Discrimination rises with heart rate, because runs are longer and bins more numerous. Under truth timing, FFT d′ is 1.7 at 55 bpm, 5.3 at 60 and 7.3 at 65.
- The H_synth d′ at 65 bpm (18.4) is higher than truth (7.3). That is a red flag, not evidence that the app's timing is better. Spread-within-second timing quantises the tachogram to whole-second steps, which adds spectral content unrelated to respiration. Higher apparent discrimination under a wrong timing model is an artefact. Do not compare absolute d′ across timing models.
- Lomb-Scargle on truth timing gives 8.9 and 18.6 at 60 and 65 bpm, but only 0.78 at 55 bpm. Its advantage is at heart rates above 55.

### 3.6 Discrimination under missing packets and duplicates (A = 0.08 versus 0)

Missing 10%: FFT d′ truth 1.29, 3.05, 4.44 at 55, 60, 65 bpm. Duplicates 5% (deduplicated): truth 1.70, 5.29, 7.33. The truth values match the clean condition, which confirms the packet-level dedupe in the stager is sufficient for duplicates in this model. Missing packets reduce discrimination by about a third at 65 bpm.

### 3.7 Timing discontinuities (60 bpm, anchor hypothesis, 5% of packets shifted +0.5 s)

| Condition | Feature at A = 0.08 | Feature at A = 0 | d′ |
|---|---|---|---|
| Truth timing | 0.746 | 0.077 | 7.61 |
| H_last, 5% anchors shifted +0.5 s | 0.720 | 0.120 | 3.43 |

Finding: a 0.5 s anchor error in 5% of packets halves discrimination and lifts the no-modulation baseline. Any anchor hypothesis is only useful if its clock discontinuities are detected and excluded. A discontinuity detector is required before an anchor-based timeline can be trusted.

### 3.8 Multiple RR slots

The four-slot cap binds only when the beat rate exceeds about four beats per second in one packet, roughly 240 bpm. Within 40–65 bpm it is not binding. Not further tested. This is a non-issue for sleep heart rates.

## 4. Answers to the research questions

1. Record timestamp reference: not established by the repository. Candidate semantics H_last and H_first remain hypotheses. Requires a capture test (section 5).
2. Can cumulative RR reconstruct a reliable relative timeline: yes, within one packet, if the anchor is correct and the RR values are in temporal order. Across packets it needs a continuous chain and anchor checks. Its reliability is conditional on the unverified anchor and on discontinuity detection.
3. Synthetic versus RR-derived timing: under the simulation, synthetic timing has 190–480 ms RMS error at 40–65 bpm. RR-derived (anchored) timing has zero error by construction. The real error depends on the true semantics.
4. Lomb-Scargle versus interpolated spectral methods: Lomb-Scargle has a more stable no-modulation baseline at 55–65 bpm and handles irregular times without the 4 Hz resample. It is not uniformly better: at 55 bpm its discrimination is lower. Both still depend on run length. Recommend Lomb-Scargle as a shadow comparator only.
5. Heart rates 40, 45, 50, 55, 60, 65 bpm: summarised in sections 3.1–3.5. Below 55 bpm the feature is unavailable under the current contiguity rule.
6. Missing seconds, duplicate packets, multiple RR slots, timing discontinuities: sections 3.6–3.8.
7. Effect on respiratory regularity and Deep/REM classification: respiratory regularity availability and baseline are quantified above. The effect on Deep/REM classification itself was not measured; that needs the stager and retained nights. The trace CSV already exports resp_regularity per epoch, so the check is possible without new code.
8. Alternatives kept shadow-only: Lomb-Scargle and the gap-rule changes are proposed as shadow comparators. Nothing is changed in production.
9. Production respiration and V1 staging: unchanged.
10. Verified packet semantics documented separately (section 1).

## 5. Validation required (ordered)

1. Capture test (owner, device): with a retained raw capture, determine whether subsec_q15 agrees with the first beat, the last beat, or neither. Method: for a packet with two or more RR values, compare subsec_q15 against cumulative RR sums under each anchor across many packets. A correct anchor makes the offset constant to within a few milliseconds; the wrong anchor drifts with RR. This is decisive and does not need the stager.
2. Packet emission: confirm whether packets are emitted for seconds with no beats. This decides whether the floor-second contiguity rule breaks at low heart rate for the reason simulated here, or only because beats are absent.
3. Retained-night check: on nights with traces, tabulate resp_regularity availability by heart-rate band and by stage. Test the section 3.4 hypothesis (low-heart-rate inflation) directly.
4. Only after 1–3: a shadow Lomb-Scargle comparator and a run-length-normalised statistic, each default off, compared with V1 on retained nights. No change to V1 weight or definition without owner approval.

## 6. Limits of this work

- Simulated physiology: sinusoidal RSA, one frequency, 1% beat noise. Real sleep RSA is non-stationary and its amplitude is not known for STRAP.
- Simulated packets: one per second with the beats in that second. Real packet timing is unverified.
- 12 seeds, 600 s segments. Sufficient to show the mechanisms; not sufficient for effect sizes.
- No retained night, no PSG, no stage labels. No classification accuracy is claimed.
- Lomb-Scargle implementation: SciPy's standard routine with a fixed 60-point band grid. Not tuned.

## 7. Files

- tools/research/rsa_timing_sim.py (pushed): core functions for the simulation.
- The experiment driver, analysis and discontinuity scripts were run from the research sandbox and are not in the repository. They can be pushed on request. Commands: `python3 run.py` (writes results), then the analysis, baseline and discontinuity scripts.
