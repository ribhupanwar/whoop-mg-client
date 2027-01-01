# V31 — `inner[32]` (`0x0aeaec` 29-Tree Optical Quality) Holdout Ablation vs `sq + b5` (`2027-01-01`)

> **Scope:** Independent chronological 50/50 holdout ablation testing whether `R18 inner[32]` (`auxiliaryDiagnostics[5]`, `0x0aeaec` 29-tree optical quality score, also the `<= 239` Model D gate in `50.41.1.0` documented in V30 PR `#801`) adds statistically significant predictive power beyond V17's `sq + b5` reliability model (PR `#792`) for `|HR − Type-40_HR| >= 10 bpm`. **Separate telemetry stream, NOT clinical ECG ground truth. Binary equivalence between `50.41.1.0` and `50.44.1.0` is NOT assumed.** Zero personal rows, device IDs, timestamps, or proprietary weights exported. Protected algorithms untouched.

## 1. Paired Sample & Split
- **Source:** Local `history_sample` (requiring `heartRate > 0`, `signalQualityLogVariance`, `cardiacFlags`, and 12-byte `auxiliaryDiagnostics`) joined by exact second to separate `Type-40 live_rr_record` stream.
- **Total paired rows:** `N = 6,804` (`train = 3,402` across `6` days; `holdout = 3,402` across `10` days; holdout positive rate `14.52%`).
- **Correlation:** Holdout Pearson `r(sq, inner[32]) = −0.6320`.

## 2. Chronological Holdout AUC Ablation

| Model | Holdout AUC | Notes |
| --- | ---: | --- |
| `sq_only` | `0.86500` | Baseline PDAF log-variance |
| `inner32_only` | `0.80316` | Strong standalone signal, comparable to `b5_only` |
| `b5_only` | `0.80509` | Harmonic/cardiac quality bit 5 |
| **`sq_plus_b5`** | **`0.89033`** | **V17 production baseline (PR `#792`)** |
| `sq_plus_inner32` | `0.86745` | `+0.00245` over `sq_only` |
| `sq_plus_b5_plus_inner32` | `0.89259` | **`+0.00226`**, day-clustered 95% CI **`[−0.00085, +0.00579]`** |
| `sq_plus_b5_plus_q32_le239` | `0.89297` | **`+0.00264`**, day-clustered 95% CI **`[−0.00230, +0.00862]`** |
| `sq_b5_q32_mot_b6_b0` | `0.87947` | Overparameterized — hurts holdout vs `sq_plus_b5` |

## 3. Motion-Stratified Holdout AUC

| Stratum | `n` | Pos rate | `sq` | `inner[32]` | `sq+b5` | `sq+b5+inner[32]` | `Δ` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `still (<= 0.02 g)` | `1,975` | `14.08%` | `0.89916` | `0.80209` | `0.91212` | `0.91156` | `−0.00056` |
| `light (0.02–0.10 g)` | `1,163` | `15.13%` | `0.83217` | `0.78417` | `0.86090` | `0.86142` | `+0.00052` |
| `active (> 0.10 g)` | `264` | `15.15%` | `0.90547` | `0.89782` | `0.91066` | `0.91886` | `+0.00820` |

## 4. 2×2 Holdout Disagreement Table (`|HR − Type-40_HR| >= 10 bpm`)

| `sq` bin | `inner[32]` bin | `n` | `|ΔHR| >= 10 bpm` |
| --- | --- | ---: | ---: |
| `<= -5.2` | `>= 240` | `939` | **`1.17%`** |
| `<= -5.2` | `<= 239` | `8` | `12.50%` (tiny `n`) |
| `> -5.2` | `>= 240` | `1,874` | `10.46%` |
| `> -5.2` | `<= 239` | `581` | **`49.23%`** (`4.7×` vs `>= 240`) |

## 5. Decision (Reproducible Negative / Inconclusive Result)
- **Do NOT add `inner[32]` into V17's `DataQuality.swift` `sq + b5` score:** both day-clustered 95% CIs (`B = 200`, `10` holdout days) span zero.
- Keep `sq + b5` as the parsimonious validated model.
- `inner[32] <= 239` remains informative **for provenance** (it marks `49.23%` disagreement inside `sq > -5.2` and matches the `50.41.1.0` Model D activation gate). Re-evaluate only if a substantially larger `aux12 + Type-40` or clinical reference sample becomes available.
