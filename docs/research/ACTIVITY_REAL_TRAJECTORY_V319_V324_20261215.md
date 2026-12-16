# Real motion trajectory transfer diagnostics V319–V324

15 December 2026. PC tunnel did not poll. No independently labelled native MG captures acquired; no real native model fitted.

## External evidence and access audit

- BigThree100, University of Bremen: 101 athletes, synchronized wrist IMU/video, squat, bench press and deadlift. [Dataset and usage terms](https://digital-media-lab.uni-bremen.de/BigThree100/). Noncommercial research/private use allowed; commercial use needs permission. No files downloaded; no licence assumption for product training.
- Soro et al., *Recognition and Repetition Counting for Complex Physical Exercises with Deep Learning*, Sensors 2019, [DOI 10.3390/s19030714](https://doi.org/10.3390/s19030714). 54 participants; constrained repetition-start vibration cues, not independent observed completion times. Author's data link could not be resolved here. No raw data or timing ground truth retrieved.
- Microsoft [original RecoFit](https://github.com/microsoft/Exercise-Recognition-from-Wearable-Sensors), verified source revision fd4c44508c0f76118d8e8234a2832acafc64e767, CDLA-Permissive-2.0. Complete continuous LFS object size 1,571,881,721 bytes, SHA-256 d14a8fa3a6ddb6740ff09f7aa4a3039d3ee5524513a8d4b65ac66e00d14ab509. Source loader documents continuous sessions, start/end and total count. It does not provide individual rep completion truth. Large object not downloaded or automatically triggered. Source domain may overlap the previously used single-activity conversion, so not an independent-person claim.
- Direct external downloads in the current container failed DNS. Use pinned existing RecoFit converted data and TUG wrist raw CSVs through GitHub CI instead. Raw files not committed. RecoFit data attribution: Morris, Saponas, Guillory & Kelner, CHI 2014, DOI 10.1145/2556288.2557116; converted data provenance at https://github.com/erenalpckroglu/imu-repcognition.

## Batch

- V319: source/licence/timing evidence audit.
- V320: V312 trajectory descriptors on 94 previously qualified measured RecoFit sets, reproduce V282 baseline before interpreting any changes.
- V321: compare observed-cycle shape-filtered count arms on real set annotations; preserve existing accepted counts.
- V322: unknown-only trajectory name rescue, abstain if old candidate disagrees; count fallback calibrated on actual inferred intervals with three separate participants and zero incorrect count routes.
- V323: trial1 TUG calibration negative veto, new fourth trial (23 same people, new recordings) test; all four previous scale/gap interpretations. Not independent participants or native.
- V324: report isolated supplied-name vs predicted-name counts and stitched sessions separately; selection before development/trial4 scoring. No artificial repetition event truth, no native model transfer, no production activation.

At authoring 5 direct decision checks passed. Real replay pending. Existing V1–V318 preserved. This is not a substitute for native labelled captures.
