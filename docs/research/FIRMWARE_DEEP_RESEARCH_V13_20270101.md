# STRAP Firmware Deep Research V13 — Chronological-Holdout Validation of `inner[25]` Bit 5 Beyond PDAF Uncertainty

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR — not stacked behind `#774`–`#786`**) · Dataset: `414,659` matched R18↔Type-40 `live_rr_record` seconds (`50.44.1.0` checkpoint; **separate telemetry stream, NOT clinical ECG**).

---

## Deduplication Check
- Closest prior work on `origin/main`: `whoop/accuracy/quality.py` (no `signal_quality_log_variance` or `inner[25]` bit 5 diagnostic) and `docs/research/CLAUDE_NEON_SIX_FINDINGS_AUDIT_20261202.md:41`.
- **What is genuinely new:** strict chronological 50/50 holdout (`train = 207,329` → `holdout = 207,330`) proving **`inner[25]` bit 5 (`cardiacFlags & 0x20`)** is the single dominant additive reliability signal beyond `signalQualityLogVariance` (PDAF uncertainty) and `dynamicAccelG`, plus self-contained non-gating Python & Swift diagnostic parity modules.

---

## 1. Chronological 50/50 Holdout (`n = 207,330`, target `|R18.HR − Type40.RR_HR| >= 10 bpm`)

Standardization fit on train only (zero temporal leakage). Positive rate: `12.22%` train, `11.81%` holdout.

| Model | Holdout AUC | Holdout Brier | Keep (`p < 0.30`) | Kept `>=10 bpm` | Kept MAE (bpm) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `sq_only` | `0.87818` | `0.07998` | `86.14%` | `6.01%` | `4.002` |
| `sq + acc` | `0.87761` | `0.08029` | `86.08%` | `6.01%` | `4.000` |
| `sq + acc + b0` | `0.87679` | `0.08090` | `85.93%` | `6.02%` | `3.998` |
| `sq + acc + b4` | `0.87617` | `0.08042` | `86.06%` | `6.04%` | `4.012` |
| **`sq + acc + b5`** | **`0.89622`** (`+0.01861`) | **`0.07720`** | `85.24%` | **`5.50%`** | **`3.844`** |
| `sq + acc + b6` | `0.87940` | `0.07992` | `86.12%` | `5.99%` | `3.993` |
| `sq + acc + b7` | `0.87739` | `0.08029` | `86.06%` | `6.01%` | `4.000` |
| `sq + acc + {b0,4,5,6,7}` | `0.89130` | `0.07862` | `84.86%` | `5.54%` | `3.852` |

**Negative finding:** Adding `b0`, `b4`, or `b7` linearly to `sq + acc` slightly *lowers* AUC (`-0.00022` to `-0.00144`), and combining all five bits underperforms `sq + acc + b5` alone (`0.89130` vs `0.89622`).

---

## 2. Exact `sq × b5` Holdout Matrix & Pareto Frontier (`n = 207,330`)

| Stratum | `n` | % Holdout | MAE (bpm) | RMSE (bpm) | `>=10 bpm` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `sq <= -5.2 \| b5=0` | `90,320` | `43.56%` | **`2.086`** | **`3.557`** | **`0.56%`** |
| `sq <= -5.2 \| b5=1` | `12,202` | `5.89%` | `3.939` | `7.240` | `4.52%` (`8.07×`) |
| `-5.2 < sq <= -3.5 \| b5=0` | `48,656` | `23.47%` | **`4.034`** | `8.374` | **`5.10%`** |
| `-5.2 < sq <= -3.5 \| b5=1` | `48,305` | `23.30%` | `11.938` | `19.567` | **`31.87%`** (`6.25×`) |
| `sq > -3.5 \| b5=0` | `36` | `0.02%` | `12.822` | `14.668` | `55.56%` |
| `sq > -3.5 \| b5=1` | `7,811` | `3.77%` | `24.909` | `31.884` | `70.87%` |

- **Ultra-clean (`sq <= -5.2 && !b5`):** cuts `>=10 bpm` error **46%** (`1.04% → 0.56%`) overall, **49%** in sleep-2 (`0.55% → 0.28%`), and **38%** awake (`2.98% → 1.85%`).
- **Expanded (`sq <= -3.5 && !b5`):** recovers **`+17.58 pp`** overall coverage (`49.45% → 67.03%`) and **2.90× more awake coverage** (`18.34% → 53.22%`, `+34.88 pp`!) while keeping sleep-2 `>=10 bpm` at `0.74%` (`MAE 2.111 bpm`).

---

## 3. Non-Gating Implementation
- Python: `whoop/accuracy/ppg_reliability.py` + `tests/test_ppg_reliability.py`.
- Swift: `ios/Strap/Analysis/PPGReliabilityDiagnostics.swift` + `ios/StrapTests/PPGReliabilityDiagnosticsTests.swift`.
- Fixtures: `tools/research/v13_pdaf_plus_b5_fixtures.json`.
- **Zero protected algorithms modified. No production gating enabled without owner approval & retained-history replay.**
