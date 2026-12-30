# TITAN Hybrid Neural Activity Classifier — Shadow Research Report (2026-12-23)

- **Baseline `origin/main` SHA**: `9e40bf1c547787354ea2615dd4f0816fdcf59e73`
- **Status**: **SHADOW / RESEARCH ONLY — NOT PROMOTED** (production `titan_activity_intelligence.py` remains the baseline).
- **Privacy & IP**: Clean-room independent architecture; zero proprietary weights copied; no claim that WHOOP's production classifier has been recovered.

## 1. Public Disclosure Comparison vs Existing TITAN

| Capability | Public Disclosure (`US10912495B2`, WHOOP Locker) | Existing STRAP TITAN | Status |
| --- | --- | --- | --- |
| Staged trigger funnel (lightweight HR/motion gate before classifier) | `US10912495B2` conditional AI execution | 9-state gap-aware multisport FSM + onset gates | **ALREADY IMPLEMENTED** |
| Device placement / orientation handling | `US10912495B2` body-location context | `OrientationMode` (`WRIST_STANDARD` / `MOUNT_INVARIANT`) + gravity frame separation | **ALREADY IMPLEMENTED** |
| Segment probability aggregation | `US10912495B2` sequential segment scoring | Temporal aggregation helpers added in `titan_neural_shadow.py` | **PARTIAL (shadow)** |
| Multi-class auto-labeling & top-3 predictions | WHOOP Locker (45 types; top-3 fallback) | `TitanPrediction.top_candidates` (`top_k=3`) | **ALREADY IMPLEMENTED** |
| Unknown-activity rejection | WHOOP Locker ("Activity" fallback) | Open-set calibrated Mahalanobis/prototype limits + unknown cluster discovery | **ALREADY IMPLEMENTED** |
| User-confirmed correction feedback | Editable activity labels | `TitanPersonalizationOverlay` (reversible, user-confirmed only) | **ALREADY IMPLEMENTED** |
| Lightweight 1D CNN neural candidate | Motivated by edge footprint (`US10912495B2`) | `whoop/titan_neural_shadow.py` (7,912 params, 311,568 MACs) | **NEW (shadow)** |
| Patent `WO2026193065A1` | Not indexed in public web databases at audit time | Noted as unverified external reference; no claims derived from it | **UNVERIFIED** |

## 2. Frozen Subject-Disjoint MHEALTH Benchmark

**Evidence correction (2026-12-27):** This historical evaluation used
label-aligned windows that remove unannotated samples, partial intervals and
invalid rows. Its concatenated nearest-transition numbers are not physical
boundary errors, and its compressed EMA/flip counts do not establish temporal
performance. The accepted-accuracy column is known-class-only (unknown false
accepts are excluded). Preserve the historical classification results, but use
the [fixed-clock evidence replay](TITAN_FIXED_CLOCK_EVIDENCE_20261227.md) for
actual continuous-window evidence, overall accepted precision and censored
boundaries.

Exact frozen split from `tools/benchmark_activity_mhealth.py`:
- **TRAIN**: subjects `(2, 3, 4, 5)` — 261 known windows (10s @ 50 Hz -> 100 @ 10 Hz, right wrist 6-axis IMU)
- **CALIBRATION**: subjects `(6, 7)` — 124 known windows
- **TEST**: subjects `(8, 9, 10)` — 194 windows (`188` known across 8 classes + `6` unseen `unknown_jump`)
- **Seed**: `20261223`, PyTorch `2.16.0+cpu`, 1 thread, 45 epochs (`19.248s` training time).

| Metric | `activity_family` Baseline | `TITAN` Hierarchical (Current) | Shadow 1D CNN (Raw) | Shadow 1D CNN (EMA α=0.65) |
| --- | ---: | ---: | ---: | ---: |
| Closed-set Accuracy | 85.11% | **92.55%** | 79.26% | — |
| Closed-set Macro F1 | 0.7542 | **0.8780** | 0.6625 | — |
| Top-3 Known Accuracy | — | — | 91.49% | — |
| Open-set Coverage | 55.85% | 59.04% | **83.51%** | 81.91% |
| Open-set Accepted Accuracy | 88.57% | **97.30%** | 87.26% | 86.36% |
| Open-set Overall Known Accuracy | 49.47% | 57.45% | **72.87%** | 70.74% |
| Open-set Macro Precision | 0.6937 | **0.9250** | 0.6528 | 0.6473 |
| Open-set Macro Recall | 0.4262 | **0.5899** | 0.5868 | 0.5564 |
| Open-set Macro F1 | 0.5112 | **0.6869** | 0.6057 | 0.5825 |
| Unknown Rejection (`unknown_jump`, n=6) | **6/6 (100%)** | **6/6 (100%)** | 0/6 (0.0%) | 0/6 (0.0%) |
| Unknown False-Accept Rate | **0.0%** | **0.0%** | 100.0% | 100.0% |
| Historical compressed nearest-edge proxy (invalid as temporal evidence) | 0.4s (75 pred) | 5.2s (66 pred) | 3.2s (37 pred) | 4.8s (34 pred) |
| CPU Latency (batch=1, ms/window) | **0.87 ms** | 4.25 ms | 2.17 ms | 2.17 ms |

### Complexity & Footprint Estimate (1D CNN)
- **Parameters**: `7,912` (`31,648` bytes FP32 / `~7,912` bytes INT8 est.)
- **Compute**: `311,568` MACs per 10-second window (negligible battery/thermal impact if triggered only post-gate per `US10912495B2`)
- **Core ML export**: `coremltools` unavailable on Windows host — macOS export & on-iPhone latency/energy profiling remain pending.

## 3. Verdict & Promotion Decision

**REJECT PROMOTION of the standalone 1D CNN.**

1. On a small 261-window training split, the standalone 1D CNN substantially trails TITAN in closed-set accuracy (`79.26%` vs `92.55%`), closed-set macro F1 (`0.6625` vs `0.8780`), open-set accepted accuracy (`87.26%` vs `97.30%`), and open-set macro F1 (`0.6057` vs `0.6869`).
2. **Critical safety gap**: softmax temperature scaling + max-prob thresholding failed completely on unseen `unknown_jump` (`0/6` rejected vs `6/6` for both existing baselines).
3. Positive signal worth preserving for future hybrid work: compact footprint (`7.9k` params, `2.17 ms/window` CPU), `91.49%` top-3 known accuracy. The historical compressed transition counts cannot establish fewer spurious physical flips.
4. **Recommended next experiment**: feed CNN embeddings/probabilities into TITAN's existing open-set OOD/prototype gate trained on larger multi-subject corpora (`DSADS` + `REALDISP` + `RecGym`/`MM-Fit`) with HR/R18/R22/wear-state late fusion (`WindowContext` already masks absent modalities without fabrication).

## 4. Verification
- Zero-dependency unit tests: `python -m unittest tests.test_titan_neural_shadow -v` — **5 passed in 0.004s**.
- Existing baseline reproduction: `python -m tools.benchmark_activity_mhealth ...` — matched `train=261, cal=124, test=194, known_correct=93, unknown_rejected=6`.
- Full head-to-head shadow benchmark: `C:\STRAP-MCP\venvs\titan\Scripts\python.exe -m tools.benchmark_titan_hybrid_cnn_shadow ...` — completed cleanly (seed `20261223`).
- Production TITAN, BLE, sync, ACK/trim, and protected physiological algorithms untouched.
