# STRAP V29 — Canonical `345`-Function Byte-Weighted `SIGPROC` Semantic Ledger & `nonrep == 0` SpO₂ Burst Proof

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Firmware: `maverick-50.41.1.0.bin` (`f:0x057000..0x076000`, `BASE = 0x49000`) · Telemetry: `50.44.1.0` checkpoint (**no binary equivalence assumed**).

---

## 1. Byte-Weighted Semantic Coverage Ledger (`345` Canonical Core `SIGPROC` Functions)

- **Functions:** **`180 / 345` (`52.2%`)** documented / triaged across `origin/main` + PRs `#774`–`#799`.
- **Code bytes:** **`101,908 / 126,512` (`80.6%`)** documented / triaged.

| Compilation-Unit Family | Total | Doc | `<=128 B` | `>128 B` | Byte `%` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `WEAR_DETECT_AND_OPTICAL_QUALITY` | `5` | `3` | `2` | `0` | **`98.7%`** |
| `ROLLING_WINDOWS_AND_397F_BUILDER` | `12` | `7` | `3` | `2` | **`97.1%`** |
| `ORIENTATION_HARMONICS_AND_MOTION` | `30` | `23` | `4` | `3` | **`95.1%`** |
| `OPTICAL_AGC_AND_SLOT_CONTROL` | `6` | `2` | `3` | `1` | **`93.2%`** |
| `HAMMING_FIR_IIR_FILTER_BANK` | `11` | `10` | `0` | `1` | **`93.0%`** |
| `HR_SELECTOR_IBI_AND_FFT_FLAGS` | `14` | `9` | `2` | `3` | **`89.0%`** |
| `GBDT_CALLER_FIT_SLEEPFLAG_BURST` | `39` | `19` | `15` | `5` | **`84.2%`** |
| `HR_GBDT_200TREE_AND_GAIT_PHASE` | `17` | `9` | `8` | `0` | **`84.0%`** |
| `HR_NEURAL_MODEL_A_AND_B` | `13` | `8` | `3` | `2` | **`83.5%`** |
| `SIGPROC_ORCHESTRATION_AND_PACKING` | `31` | `11` | `15` | `5` | **`80.2%`** |
| `PDAF_KALMAN_AND_R26_MORPHOLOGY` | `74` | `51` | `20` | `3` | **`79.1%`** |
| `HR_SPO2_LMS_AND_CANDIDATES` | `22` | `11` | `4` | `7` | **`78.2%`** |
| `RING_BUFFER_STATS_UTILITIES` | `43` | `17` | `19` | `7` | `36.9%` |
| `TAG_READER_DIAGNOSTICS` (non-physio) | `28` | `0` | `21` | `7` | `0.0%` |
| **TOTAL** | **`345`** | **`180`** | **`119`** | **`46`** | **`80.6%`** |

### Top Remaining Non-Tag-Reader `>128 B` Functions (`39` total) Triaged in V29
- `0x0a0240` (`1,148 B`): **`NFC COMMS` (`Unwrapping BPK SoC`)** — non-physiological.
- `0x0a4898` (`388 B`): **`AGC: initializing AGC for channel %u`** — optical AGC init.
- `0x0a0ddc` (`512 B`), `0x0ae4e4` (`328 B`), `0x0b6448` (`320 B`), `0x0a9e80` (`340 B`): small leaf helpers (`0`–`1` callees, zero strings).

---

## 2. `nonrep == 0` Confounding Proof (`11,970` s in `50.44.1.0` Telemetry)

In V28 (`#799`), `nonrep == 0` (all 3 `statusWord0..2` active/non-`0x0c00`) showed `0.000%` `>=5 bpm/s` HR jumps, `90.1%` RR coverage, and `73.8%` `sq <= -5.2`. **Direct check proves this is pure SpO₂-window selection bias, NOT a general HR-quality predictor:**
- **`399` exact `30.0 s` bursts** (`399 × 30 = 11,970 s`; median `30.0 s`, p90 `30.0 s`, max **`30 s`**).
- **`11,967 / 11,970` (`99.97%`)** occur during **`sleepState == 2`** (`mot med = 0.0066 g`, `skinTempC med = 34.19 °C`).
- **`11,970 / 11,970` (`100.00%`)** emit a nonzero `spo2CandidateKind` (`6,773` `pct`, `3,047` `saturated`, `2,150` `diagnostic`).
- **Conclusion:** Do **not** add `nonrep == 0` as a causal HR reliability predictor.

---

## 3. Verification & Honest Boundary
- `tests/test_v29_sigproc_ledger_fixtures.py` and `scripts/check_algorithm_freeze.py --base origin/main` PASS.
- Core `SIGPROC` physiological compilation units are now **`78.2%–98.7%` covered by code bytes (`80.6%` overall including non-physiological `TAG_READER_DIAGNOSTICS`)**, while `1,519 / 2,748` (`55.3%`) functions outside `SIGPROC` remain unreachable from `SIGPROC` (RTOS/BLE/HAL/boot/UI/storage/security — excluded).
- Zero proprietary weights, private rows, or protected-algorithm edits committed.
