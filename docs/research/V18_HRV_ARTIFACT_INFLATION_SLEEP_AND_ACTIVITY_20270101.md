# STRAP V18 — Resting HRV Artifact Inflation Under `inner[25].b0`, Per-Night Sleep Quality & Activity Reliability

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Archive: `837,894` resting sleep beat pairs (`sleepState == 2 && dynamicAccelG <= 0.02 g`), `38` valid nights (`>= 4 h` `sleepState == 2`), `2,503,129` R18 seconds (`50.44.1.0` checkpoint; **no binary equivalence with `50.41.1.0` assumed**; **no clinical ECG ground truth**).

---

## Deduplication Check
- Closest prior work: V16 (`#791`, firmware proof that `inner[25].b0 == R26[73]` is `PPG_IBI_CLAMP_OR_SPREAD_FLAG`) and V17 (`#792`, `sq × b5` reliability tiers).
- **What is new:** Quantifies beat-to-beat resting `RMSSD` artifact inflation (`raw` vs `<=250 ms` trimmed) across `(sq × b5 tier, b0)` controlling directly for both sleep and stillness (`<= 0.02 g`), per-night quality variation across `38` nights, and `activityClass` reliability tiers, with non-gating Python/Swift provenance helpers.

---

## 1. Resting Sleep Beat-to-Beat `RMSSD` by `(sq × b5 tier, b0)` (`n = 837,894` pairs)

| Tier | `b0` | Pairs | Raw `RMSSD` | Trimmed (`<=250 ms`) | Inflation | `>250 ms` Jump `%` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| **`ultra_clean`** | **`0`** | **`669,083` (`79.85%`)** | **`34.13 ms`** | **`34.12 ms`** | **`1.00×`** | **`0.001%`** |
| `ultra_clean` | `1` | `869` | `120.23 ms` | `57.57 ms` | **`2.09×`** | `4.143%` |
| `clean_expanded` | `0` | `122,099` | `61.57 ms` | `51.65 ms` | `1.19×` | `0.500%` |
| `clean_expanded` | `1` | `4,087` | `270.40 ms` | `90.67 ms` | **`2.98×`** | **`27.575%` (`55×`)** |
| `degraded_b5` | `0` | `37,154` | `86.22 ms` | `66.58 ms` | `1.30×` | `1.475%` |
| `degraded_b5` | `1` | `3,709` | `326.39 ms` | `112.75 ms` | **`2.89×`** | **`33.270%` (`22.6×`)** |
| `poor_sq` | `0` | `478` | `97.87 ms` | `68.21 ms` | `1.43×` | `2.092%` |
| `poor_sq` | `1` | `415` | `418.37 ms` | `110.95 ms` | **`3.77×`** | **`44.819%` (`21.4×`)** |

- **`b0 == 1` concentration:** `9,080 / 837,894` (**`1.08%`**) of resting sleep beat pairs carry **`~2,583 / 3,758` (`68.7%`)** of all `>250 ms` RR jumps.
- **Caveat:** Without clinical ECG, `b0 == 1` flags PPG IBI clamping or spread (`> 1.5×`), NOT proof that an interval cannot reflect a true ectopic beat / PVC. STRAP's protected HRV/RMSSD algorithm is **unchanged**.

---

## 2. Per-Night Sleep Signal Quality (`38` nights, `>= 4 h` `sleepState == 2`)

| Metric | Min | p10 | Median | p90 | Max |
| --- | ---: | ---: | ---: | ---: | ---: |
| `clean_pct` (`ultra_clean + clean_expanded`) | `81.21%` | `84.14%` | `89.77%` | `92.94%` | `94.17%` |
| `degraded_b5_pct` | `4.26%` | `5.32%` | `8.30%` | `13.60%` | **`16.37%`** |
| `poor_sq_pct` | `1.02%` | `1.46%` | `2.07%` | `2.55%` | `2.73%` |
| `rr_cov_pct` | `85.60%` | `88.91%` | `91.05%` | `92.82%` | `93.90%` |
| `b0_ibi_pct` | `1.55%` | `2.19%` | `3.54%` | `4.82%` | **`5.66%`** |

---

## 3. Activity Class Reliability Distribution (`2,503,129` R18 s)

| `activityClass` | `n` | `ultra_clean` | `clean_expanded` | `degraded_b5` | `poor_sq` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `0` (stationary / rest) | `2,418,568` | `33.6%` | `24.2%` | `28.8%` | `13.4%` |
| `1` (walk / active) | `84,372` | **`0.0%`** | `1.4%` | `19.9%` | **`78.7%`** |
| `2` (run / high) | `189` | **`0.0%`** | `0.0%` | `16.4%` | **`83.6%`** |

*(Note: `continuous_activity_session` table in this snapshot contains `0` rows.)*

---

## 4. Non-Gating Helpers & Verification
- Added `whoop/accuracy/hrv_rr_quality_audit.py`, `ios/Strap/Analysis/HRVQualityProvenance.swift`, `tools/research/v18_hrv_sleep_activity_fixtures.json`, `tests/test_hrv_rr_quality_audit.py`, `ios/StrapTests/HRVQualityProvenanceTests.swift`.
- Zero protected HRV/RR/Recovery/Sleep/Stress scoring modifications. macOS `XCTest` pending CI.
