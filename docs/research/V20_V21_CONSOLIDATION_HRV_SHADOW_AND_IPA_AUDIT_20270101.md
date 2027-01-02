# STRAP V20–V21 — PR Consolidation Audit, `b0`-Aware HRV Shadow Evaluation & IPA Inventory Check

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)

---

## P0 — Consolidation Audit (`PRs #774–#794`, `21` Open PRs)

- **Mergeability:** **`21 / 21` `MERGEABLE`** on GitHub snapshot.
- **Overlapping files across all `21` PRs (only `5` total):**
  1. `ios/Strap/Analysis/DataQuality.swift`: `[775, 776, 792]` (`#775/#776` add `pdafHRSigmaBPM`; `#792` adds `sq × b5`, `HR==0` dropout reasons, `b0`/`b24.b7`/`fit` counters — clean additive merge).
  2. `ios/Strap/Protocol/V18Record.swift`: `[780, 784]` (same stacked chain).
  3. `ios/StrapTests/V18WireSnapshotTests.swift`: `[775, 776, 780, 784]` (same stacked chain).
  4. `tests/test_r18_diagnostic_quality.py`: `[774, 776, 777, 778, 780, 781, 782, 783]` (same stacked chain).
  5. `whoop/accuracy/quality.py`: `[774, 776, 777]` (same stacked chain).
- **CI failure diagnosed & repaired in separate independent PR (`fix/v20-stale-callback-test-race-20270101`):**
  - PR `#786` (docs-only) failed `protocol-tests (macos-latest, 3.13)` on pre-existing flaky timing test `tests/test_chaos_fault_injection.py:592` (`TestStaleAsyncCallbacks.test_stale_callback_cannot_overwrite_fresher_result`, `AssertionError: 2 != 1`) due to unguarded `time.sleep(0.01)` vs `0.05` scheduling race. Fixed deterministically with `threading.Event` + `threading.Lock` without weakening either assertion.
  - Note: `#780` (`fixture-capture iPhone-17-Pro`) and `#790` (`fixture-capture iPhone-Air`) had in-progress/unavailable logs at audit time.

---

## P2 — `b0`-Aware HRV Shadow Evaluation (`38` Nights `>= 4 h` `sleepState == 2`, Shadow Only)

No clinical ECG ground truth; **zero modifications to protected HRV/Recovery/Sleep/Strain/Stress algorithms**.

| Candidate | Median `RMSSD` | `ΔMed` vs `C0` | Coverage vs `C0` | `CV` (`h1` / `h2`) | `Spearman ρ` | Nights `\|Δ\| > 2 ms` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `C5_raw_no_20pct` | `55.11 ms` | `+16.25 ms` | `101.40%` | `0.2429` (`0.2433`/`0.2391`) | `0.8092` | `38/38` |
| **`C0_baseline_20pct`** | **`40.68 ms`** | `0.00 ms` | `100.00%` | `0.2523` (`0.2219`/`0.2713`) | `1.0000` | `0/38` |
| **`C1_exclude_b0`** | **`39.66 ms`** | **`−0.24 ms`** | **`98.75%`** | `0.2556` (`0.2230`/`0.2766`) | **`0.9980`** | **`0/38`** |
| **`C2_excl_b0_poorsq`** | **`39.64 ms`** | **`−0.28 ms`** | **`98.63%`** | `0.2558` (`0.2232`/`0.2768`) | **`0.9980`** | **`0/38`** |
| `C3_le35_nob5_nob0` | `37.73 ms` | `−2.43 ms` | `88.28%` | `0.2323` (`0.1992`/`0.2530`) | `0.9917` | `21/38` |
| `C4_ultra_clean_b0_clear` | `34.88 ms` | `−5.14 ms` | `75.20%` | `0.2494` (`0.2130`/`0.2710`) | `0.9886` | `38/38` |

### Sensitivity to Genuine Physiological Irregularity (`sleepState == 2`)
- `b0 == 1` runs (`n = 13,138`): median **`2.0 s`**, p90 `5.0 s`, max `23 s`, `71.2% <= 2 s`, `0.94% >= 10 s`.
- **`|HR − 30 s sleep median|`:** `b0 == 1` mean **`4.99 bpm`** / p90 **`12.0 bpm`** vs `b0 == 0` control `2.33 bpm` / `5.0 bpm` (**`2.14×`**).

### Decision (Keep Protected HRV Unchanged)
1. **`C1_exclude_b0`** changes nightly `RMSSD` by only **`−0.24 ms` median** (`0 / 38` nights `|Δ| > 2 ms`, `Spearman ρ = 0.9980`) and does **not** improve night-to-night CV (`0.2523 → 0.2556`).
2. **`b0 == 1` overlaps genuine transient HR surges / arousals (`2.14×` HR deviation)**, so blindly dropping `b0 == 1` risks discarding true physiological variability.
3. **`C3` / `C4`** drop `11.7%–24.8%` coverage and systematically depress `RMSSD` (`−2.43` to `−5.14 ms`, `21/38`–`38/38` nights `|Δ| > 2 ms`) — selection bias against higher-variability sleep windows.
4. Keep `b0` strictly as **shadow explanatory provenance** (`HRVQualityProvenance.swift`, PR `#793`).

---

## P3 — Remaining `WHOOP_5.84.0_decrypted.ipa` / APK Capability Inventory
- Local APKs: **none present**.
- Local IPAs: `WHOOP_5.83.0_decrypted.ipa`, `WHOOP_5.84.0_decrypted.ipa`.
- All `8` CoreML files (`ActivityClassifier`, `ActivityClassifierEnterprise`, `RepDetector`, `RepDetectorEnterprise`) and non-UI JSONs (`HandStillExercises.json`, `ProxyExercises.json`, `recovery_to_strain.json`, `strain_raw_scale_lookup.json`, `sports.json`) are already documented on `origin/main`.
- Verified `mcc-vows.json` (menstrual cycle UI strings) and `superset_test.json` (workout mock) are UI/test stubs. **Zero unused, locally implementable physiological configs remain in the IPA.**

---

## Verification
- `tests/test_v20_hrv_shadow_fixtures.py` and `scripts/check_algorithm_freeze.py --base origin/main`.
- Zero protected algorithms, production decoders, weights, or private data modified/committed.
