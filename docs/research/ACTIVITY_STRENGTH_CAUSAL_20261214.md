# Activity Intelligence V9 — causal repetition policies and R21 shadow adapter

Research only. No BLE calls, production inference, physiological formulas, workout thresholds, auto-save, or model weights changed.

Independent JavaScript replay of the same two pinned public RecoFit CSV blobs as V8: 232046 rows, five metadata exclusions, zero additional integrity exclusions, 58 train / 20 calibration / 16 test sets (27 / 8 / 8 distinct subjects). Whole-set classification is still retrospective. V9 compares 36 original features and 30 additional quantile, difference and axis-correlation features using class-conditional nearest k=1,3,5. Selection uses calibration balanced accuracy, then total correct, then simpler descriptor and smaller k. The selected model is the unchanged 36-feature k=1 baseline (18/20 calibration, 88.89% balanced). No shoulder classification improvement established. Test accuracy 12/16, accepted 13/16, correct accepted 10/16; shoulder forced correct 2/6. No unseen exercise rejection assessment.

The repetition policy instead freezes thresholds entirely on training data: median per-set signed 10th and 90th percentiles, 25%/75% hysteresis, 6–100 ticks at 10 Hz. Select axis/polarity by training MAE, deterministic ties. Count only completed low-high-low cycles, using no future samples for threshold estimation. Classification is still whole-set and provides the predicted label before counting; this does NOT establish end-to-end causal recognition.

| Test class | Sets | Correct | Frozen rep absolute error |
| --- | ---: | ---: | ---: |
| Chest press (rack) | 2 | 2 | 0 |
| Lateral raise | 8 | 8 | 16 |
| Squat rack shoulder press | 6 | 2 | 20 |

Forced MAE 36/16 = 2.25 reps (V8 noncausal 21/16 = 1.3125), exact 8/16, within one 11/16, accepted MAE 20/13 = 1.5385. Frozen thresholds are less accurate in this subset; do not deploy them. A reproducible Python CLI is included: python -m tools.benchmark_activity_strength_causal /path/to/data. It replays the selected baseline, not the exploratory model search. Full Python CSV replay and native CI must be verified independently.

Native StrengthRepetitionReference ports the existing Python causal state machine. StrengthR21ShadowReference takes already CRC-verified decoded Gen5IMUBuffer records with explicit wear and external causal labels. Requires nominal 100 Hz accel and gyro metadata, 100 finite values on all six axes, no rail samples, monotonic second clock, consistent subsecond/index/metadata for adjacent blocks. Drops duplicate/older seconds; gaps and invalid evidence clear partial repetitions; explicit rest alone can close a set. Caller supplies MG-domain-specific policies, not RecoFit thresholds. No model or live callback is bundled; no receipt time or notification-latency claim. Observations use nominal acquisition ticks plus the Q15 phase. The strict adjacency guard may reject valid mixed-revision index sequences; relax only against physical evidence. Synthetic tests cover cross-block cycles, duplicate rejection, rest, missing wear, metadata and index changes, gaps and domain mismatch. Physical continuous MG gym capture, true end-to-end causal classifier, set-boundary recall and timing, additional lifts, subject-disjoint neural evaluation and native integration remain unvalidated. Keep draft.
