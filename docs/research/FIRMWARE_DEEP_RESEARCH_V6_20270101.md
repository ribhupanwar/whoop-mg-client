# STRAP Firmware Deep Research V6 — Wrist-Fit State Machine & Cardiac Flag Audit

Date: 2027-01-01 · Base: PR #778 (`a21601bec5d0d9af5219f493d7f7a664837ad22e`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · Telemetry checkpoint: `50.44.1.0` (no binary equivalence assumed).

All statistics below are sanitized aggregates from the authorized local read-only archive (`2,503,129` R18 seconds, ~38.7 days). No raw rows, timestamps, device IDs, or proprietary model weights are committed.

---

## 1. Exact `STRAP_FIT_DETECTOR` State-Machine Semantics (CONFIRMED — 50.41.1.0)

Disassembly of `STRAP_FIT_DETECTOR` (`va 0x000af1dc` / file `0x661dc..0x6677c`) proves the exact semantics of states `0, 1, 2, 3`:

### Entry Gate (`0xaf1f0..0xaf228`)
Four conditions bypass the classifier and push raw state **`0`** directly into the 60-entry ring buffer (`0xaf740..0xaf748`):
1. `Motion == 0` (`[0x100bac70 + 0x28] == 0`).
2. `Motion Fundamental <= 42.0f` (`0xaf206..0xaf212`).
3. `Motion Fundamental >= 90.0f` (`0xaf216..0xaf222`, strict open interval `(42.0, 90.0)`).
4. `arg2 != 0` (`r4 != 0`, passed from caller context at `0x58c7a`).

### Feature Standardization & Model Inference (`0xaf510..0xaf546`, `0xaf7e0`)
- Standardizes **18 (`0x12`) features** via `(x - mean) / std` (`0xaf510..0xaf52c`).
- Calls tree-based model walker `0xaf7e0` (`num_trees` at `[r0+0]`, `max_depth` at `[r0+2]`, `base_score` at `[r0+8]`, feature-index/threshold tables at `[r0+0xd4]` / `[r0+0x19c]` / `[r0+0x1a0]`) returning `Model Proba` in `s0`.
- Compares `Model Proba` against threshold **`0.55f`** (`0x3f0ccccd` at `0xaf534`):
  - `Model Proba > 0.55f` → `Model Pred = 1`, pushes raw state **`2`** (`0xaf602`).
  - `Model Proba <= 0.55f` → `Model Pred = 0`, pushes raw state **`3`** (`0xaf604`).

### 60-Sample Temporal Smoothing (`0xaf60a..0xaf6aa`)
- Pushes raw state (`0`, `2`, or `3`) into a 60-entry (`0x3c`) ring buffer at `0x100b9b80 + 0xffc`.
- Accumulates float histogram `bins[0..3]`.
- If `bins[1] + bins[2] + bins[3] == 0` (`0xaf64e..0xaf676`), branches to `0xaf74a` → returns **`0`** (`Confidence = 0.0`).
- Otherwise computes `winner = argmax(bins[0..3])` (`bl #0xa8530`) and `Confidence = bins[winner] / 60.0f` (`0xaf686..0xaf68e`).
- If **`Confidence <= 0.40f`** (`0x3ecccccd` at `0xaf692..0xaf6a0`), overrides output to **`1`**.
- Writes output byte `0..3` to `[0x100bab80 + 0xec]` → returned to `[r4+0x209]` → R18 `inner[73]` bits 2–3.
- If output `== 2`, sets `0x800` on `[r4+4]` (`0x58cfc..0x58d0c`), serialized to R18 `inner[25]` bit 3 (`0x08`).

### Strict Naming Policy (No Unsupported Loose/Tight Labels)
Diagnostic strings at `f:0x108be6` and `f:0x108c2a` emit only `Model Proba`, `Model Pred`, `Motion`, `Motion Fundamental`, `CurrentState`, `SmoothedState`, `Confidence`, and `DetectorOutputs` — **zero `"loose"` / `"tight"` labels appear**. Therefore:
- **`0`**: Inactive / empty active-evaluation window (or state-`0` majority).
- **`1`**: Low-confidence / ambiguous majority (`winning_count / 60 <= 0.40`).
- **`2`**: Positive model majority (`Model Proba > 0.55`, `confidence > 0.40`; mirrors `inner[25]` bit 3 `0x08`).
- **`3`**: Negative model majority (`Model Proba <= 0.55`, `confidence > 0.40`).

---

## 2. Full-Archive Telemetry Verification (`n = 2,503,129` R18 rows)

| Metric | Value |
| --- | --- |
| `fit == 0` | `2,494,747` (`99.665%`) |
| `fit == 1` | `489` (`0.020%`) |
| `fit == 2` | `2,955` (`0.118%`) |
| `fit == 3` | `4,938` (`0.197%`) |
| `(fit == 2) == bool(inner[25] & 0x08)` | **`2,503,129 / 2,503,129` (`0` mismatches)** |

---

## 3. Motion-, Activity-, and Signal-Quality-Stratified Reliability

Slice: `activityClass == 0`, `sleepState == 0`, `0.05 <= dynamicAccelG <= 0.25 g`, stratified by `signalQualityLogVariance` (`sq`):

| `sq` stratum | `fit` | `n` | RR coverage | HR↔RR MAE (bpm) | HR jump `>=3 bpm/s` |
| --- | --- | ---: | ---: | ---: | ---: |
| `-5.2..-3.5` | `0` | `335,006` | `34.84%` | `13.467` | `0.59%` |
| `-5.2..-3.5` | `1` | `33` | `0.00%` | — | `0.00%` |
| `-5.2..-3.5` | `2` | `38` | `0.00%` | — | `0.00%` |
| `-5.2..-3.5` | `3` | `162` | `0.00%` | — | `0.00%` |
| `> -3.5` | `0` | `126,529` | `9.86%` | `25.332` | `2.22%` |
| `> -3.5` | `1` | `38` | `2.63%` | `6.781` | `7.89%` |
| `> -3.5` | `2` | `160` | `0.62%` | `1.744` | `5.00%` |
| `> -3.5` | `3` | `307` | `0.00%` | — | `4.23%` |

**Interpretation & confounder warning (Evidence grade: STRONG for gating, INCONCLUSIVE for `fit=2` vs `fit=3`):**
- Even within identical `activityClass == 0`, `0.05..0.25 g`, and `sq` bins, **any** active `fit != 0` state shows sharply lower RR coverage (`0%–2.63%` vs `9.86%–34.84%`) and ~1.9–3.6x higher HR-jump rate in `sq > -3.5`.
- **Confounder:** `fit != 0` only activates during **periodic rhythmic arm motion** in `(42.0, 90.0)` — so `fit != 0` vs `fit == 0` still reflects rhythmic-motion gating, not purely static strap looseness.
- Within active evaluations (`fit == 2` vs `fit == 3`, `n = 160` vs `n = 307` in `sq > -3.5`), HR jump rates are similar (`5.00%` vs `4.23%`), and sample sizes for `RR` are too small (`n = 1` RR-valid second) to declare one class strictly more reliable than the other.

---

## 4. Complete `inner[25]` (`cardiacFlags`) 8-Bit Census (`n = 2,503,129`)

| Bit | `n` | `HR==0` % | RR cov % | HR↔RR MAE (bpm) | `acc` med (g) | `skinTemp` med (°C) | `sq` med | `optq` med |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `0` | `601,416` | `0.068%` | `26.91%` | `21.504` | `0.0579` | `33.59` | `-3.9924` | `227.0` |
| `1` | `0` | — | — | — | — | — | — | — |
| `2` | `0` | — | — | — | — | — | — | — |
| `3` | `2,955` | `0.000%` | `1.12%` | `12.448` | `0.1459` | `32.14` | `-2.9989` | `203.0` |
| `4` | `159,819` | **`0.615%`** | `8.91%` | **`22.624`** | `0.1041` | `30.99` | `-2.7917` | `205.0` |
| `5` | `1,173,961` | `0.087%` | `31.74%` | **`9.576`** | `0.0377` | `33.48` | `-3.9152` | `228.0` |
| `6` | `748,175` | **`0.000%`** | `19.71%` | `16.521` | `0.0559` | `33.45` | `-3.6744` | `220.0` |
| `7` | `105,807` | `0.038%` | **`60.95%`** | **`16.114`** | **`0.0081`** | `33.34` | **`-4.6702`** | `228.0` |

### Critical Negative & Paradox Findings
1. **`inner[25]` bit 0 is NOT an on-wrist/off-wrist contact flag** (negative finding — prevents thermal-reattach polarity error): `bit 0 == 1` has `temp_med = 33.59 °C`, `rr_cov = 26.91%`, and `hr_rr_mae = 21.504 bpm` across 601k on-wrist seconds.
2. **Bits 1 and 2 are unused** (`n = 0` across 38.7 days).
3. **Bit 3 is the exact `STRAP_FIT_DETECTOR == 2` mirror** (`2,503,129 / 2,503,129`).
4. **Bit 4 marks the worst cardiac dropout regime:** `0.615%` HR=0 rate, lowest `skinTemp` median (`30.99 °C`), worst `sq` (`-2.7917`), highest `hr_rr_mae` (`22.624 bpm`).
5. **Bit 7 divergence paradox (open V8 target):** `n = 105,807` (`50,487` sleep-2, `10,349` sleep-3, `5,395` sleep-1, `39,576` awake; `105,745` `activityClass == 0`), **very low motion (`0.0081 g`), high RR coverage (`60.95%`), good `sq` (`-4.6702`)**, yet **`hr_rr_mae = 16.114 bpm`** with median HR `82.0 bpm` vs median RR-derived HR `74.63 bpm` (`+7.37 bpm` divergence!).

---

## 5. Swift/Python Parity Added in V6

- `ios/Strap/Protocol/V18Record.swift`: already exposed `strapFitStateRaw` (`(sleepStateByte >> 2) & 0x03`); added diagnostic-only `strapFitState2Flag: Bool? { cardiacFlags.map { ($0 & 0x08) != 0 } }` matching Python `whoop/records.py`.
- `ios/StrapTests/V18WireSnapshotTests.swift`: added `testStrapFitStateAndState2CardiacFlagParity()`.
- `tests/test_r18_diagnostic_quality.py`: added `test_v6_wrist_fit_cardiac_fixture_invariants()` validating `tools/research/v6_wrist_fit_cardiac_fixtures.json`.
- **No protected physiological algorithm was modified.**
