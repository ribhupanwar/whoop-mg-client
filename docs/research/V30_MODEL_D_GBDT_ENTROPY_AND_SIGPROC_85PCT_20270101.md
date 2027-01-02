# V30 — Model D (119-Tree Temporal GBDT HR Estimator), Symbolic Entropy, 1-Hop External Callees & `84.9%` Byte-Weighted `SIGPROC` Coverage (`2027-01-01`)

> **Scope & Safety:** Authorized read-only analysis of local `maverick-50.41.1.0.bin` (`base 0x49000`) plus sanitized aggregate cross-check on local `50.44.1.0` diagnostic telemetry (`n = 925,483` rows with `auxiliaryDiagnostics`). **Binary equivalence between `50.41.1.0` and `50.44.1.0` is NOT assumed.** Zero proprietary model weights, node thresholds, leaf values, personal sensor rows, device IDs, or timestamps are exported. Protected physiological algorithms (`docs/ALGORITHM_FREEZE.md`) are untouched.

## 1. Deduplication Audit (`origin/main` + open PRs `#774`–`#800`)

| Item | Address | Classification | Closest Prior Reference / Notes |
| --- | --- | --- | --- |
| **Model D** 119-tree temporal GBDT HR estimator | `0x0aea18` (`f:0x65a18`) | **`GENUINELY_NEW`** | Zero prior docs on `origin/main` or `#774`–`#800` (only V28/V29 listed it as unexplored). |
| HR slew/clamp/EMA smoother | `0x0abd10` (`f:0x62d10`) | **`GENUINELY_NEW`** | Zero prior docs. Consumes `0x0aea18` `uint8` BPM output (`±10 bpm/s`, `[25, 210] bpm`). |
| 4-level delay-`(0,5,10)` symbolic entropy (`log2f`) | `0x0ab5f0` (`f:0x625f0`) | **`GENUINELY_NEW`** | Zero prior docs. Feeds `0x0b6cca` (`[r4+0x2c]`). |
| 7×76-sample stride-25 windowed `sqrtf` helper | `0x0ab714` (`f:0x62714`) | **`GENUINELY_NEW`** | Zero prior docs. Called by `0x0ac364`. |
| AGC `time-gap` decay `0.9659f` & `450000.0f` check | `0x0a4b3a`, `0x0a5712` | **`GENUINELY_NEW`** | Extends V28 `0x0a4a1c` 6-ch AGC audit with exact numeric literals. |
| 1D Conv autoencoder + MSE `0.0005` | `0x0c6128` (`f:0x7d128`) | **`ALREADY_KNOWN`** | `docs/research/PIP_RECONSTRUCTION_MODEL_20261214.md`, `whoop/research_pip_model.py`. Excluded from novelty claims. |
| 29-tree optical quality classifier (`inner[32]`) | `0x0aeaec` (`f:0x65aec`) | **`ALREADY_KNOWN`** | `docs/research/FIRMWARE_V18_SIGNAL_CLASSIFIER_20261213.md`, `whoop/records.py`. Reused here strictly to identify Model D's upstream gate `[sp+0xeb8]`. |
| `sigproc_wear_detect` / `general_ab_test` | `0x0c3a5c`, `0x0c3ab0` | **`ALREADY_KNOWN`** | `tools/research/maverick_5041_activity_audit.py`. Excluded from novelty claims. |

## 2. `GENUINELY_NEW` Finding A — Model D (`0x0aea18`): 119-Tree Temporal GBDT HR Estimator

Distinct from:
- V11/V12's 200-tree `397→255`-feature residual HR GBDT (`0x0b9c44`, PR `#786`/`#788`),
- V26's Model A (`42,757`-param FP16 CNN/LSTM, `0x0babc8`) and Model B (`330`-param FP16 MLP, `0x0bb348`),
- `ALREADY_KNOWN` `0x0aeaec` (29-tree optical quality classifier → `R18 inner[32]`),
- `ALREADY_KNOWN` `0x0c6128` (R26 PIP reconstruction autoencoder).

### Clean-room architecture (exact `0`-indexed `2n+1`/`2n+2` binary-heap BFS; zero weights)
- **Entry:** `va 0x0aea18` (`f:0x65a18`, `212 B`), called from `va 0x0ae1a4` inside `0x0ad668`.
- **Gate (`0x0ae160..0x0ae174`):** Runs **only when** `[sp+0xebc]` is nonzero **AND `R18 inner[32]` (`0x0aeaec` 29-tree optical quality, `[sp+0xeb8]`) `<= 239` (`0xef`)**. When `inner[32] > 239` (`240..255`), Model D is skipped (`bhi #0xae1b0`).
- **Temporal input:** Copies `3` frames spaced **5 seconds apart** (`0x100ae954`, `0x100aefd0`, `0x100af64c`; stride `0x14c = 332 B = 83 floats`, shifted every frame via `0x0ae100` `memcpy(base+0x14c, base, 0xcf8)` where `0xcf8 = 10 × 0x14c`): **`(t, t-5 s, t-10 s)` = `249` float feature slots**.
- **Ensemble geometry:**
  - `119` (`0x77`) proper full binary trees (`119 / 119` roots are internal splits).
  - `22,045` internal split nodes and `22,164` leaves (`22,164 − 22,045 = 119` exact).
  - Tree depth: min `2`, max `8`, mean `7.79`.
  - Unique reachable features: **`225 / 249`** across the 3 temporal frames (`t0`: `10,208` splits, `t−5 s`: `6,068` splits, `t−10 s`: `5,769` splits — strongly recency-weighted).
  - Leaf quantization formula (`0x0aea9c..0x0aeaa2`): `leaf = −5.886f + 0.000333f × leaf_u16` (leaf range `[−5.8860, +15.9372]`), summed across all 119 trees and rounded via `+ 0.5f → uint8` BPM (`0x0aea24..0x0aea34`).
  - Table memory layout (metadata only): feature indices `0x121f68` (`30,464 B`), `u16` thresholds/leaves `0x129668` (`60,928 B`), `f32` offsets `0x147268` (`1,024 B`, all `249` finite), `f32` scales `0x147668` (`1,024 B`, all `249` finite). Note: the `60,928 B` region `0x138468..0x147268` (`59,427` nonzero bytes) has zero direct pointer references in firmware and is not attributed to Model D here.
- **Output path (`0x0ae1a8..0x0ae1bc → 0x0abd10`):**
  - Model D's `uint8` BPM replaces baseline target HR `s1` fed to `0x0abd10(curr_hr, target_hr, alpha)`.
  - `0x0abd10` slew-limits `target_hr − curr_hr` to **`±10.0 bpm`**, discards targets outside **`[25.0, 210.0] bpm`** (substituting `curr_hr`), applies EMA `curr_hr += (target_hr − curr_hr) × alpha`, and clamps the result to **`[25.0, 210.0] bpm`**.

### Empirical `inner[32]` (`ad[5]`) cross-check on local `50.44.1.0` telemetry (`n = 925,483`)

> Exact `whoop/records.py` mapping: `offsets = (24, 26, 27, 30, 31, 32, 53, 54, 56, 97, 98, 99)` → `inner[32] = auxiliaryDiagnostics[5]`.

| `inner[32]` bin | `n` | Share | RR coverage | `sq <= -5.2` | `motion > 0.05 g` | HR jump `>= 5 bpm/s` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `0..119` | `11,889` | `1.28%` | `14.83%` | `0.00%` | `30.27%` | `0.3628%` |
| `120..199` | `59,089` | `6.38%` | `16.17%` | `0.00%` | `57.09%` | `0.2976%` |
| `200..239` | `268,195` | `28.98%` | `26.55%` | `0.65%` | `48.97%` | `0.1736%` |
| `240..254` | `96,154` | `10.39%` | `49.09%` | `9.16%` | `33.63%` | `0.0302%` |
| `255` | `490,156` | `52.96%` | `81.80%` | `59.85%` | `13.85%` | `0.0016%` |

- **Negative/honest boundary finding:** Fine `1`-unit binning around `234..246` shows a **smooth monotonic gradient**, NOT a sharp step discontinuity at `239 → 240` (`rr`: `43.04% → 41.92%`, `sq <= -5.2`: `4.00% → 4.01%`, `hr_jmp >= 5`: `0.0332% → 0.0188%`), consistent with `0x0abd10`'s EMA smoothing and with `0x0aea18` acting as a stabilized degraded-signal estimator rather than emitting jumps.
- **Aggregate near gate:** `230..239` (`n = 60,010`) has `38.68%` RR coverage and `0.0867%` HR jump rate (`0.0694%` while still `<= 0.02 g`), vs `240..255` (`n = 586,310`) with `76.44%` RR coverage and `0.0063%` HR jump rate (`0.0031%` while still).
- **Diagnostic separation:** `inner[32] <= 199` (`7.67%` of rows) has `0.00%` `sq <= -5.2`, demonstrating that `inner[32]` (`0x0aeaec`) strongly stratifies degraded optical windows even when `sq` alone does not hit `-5.2`. (Whether adding `inner[32]` improves over V17's `sq + b5` AUC requires a separate holdout ablation — not claimed here.)

## 3. `GENUINELY_NEW` Finding B — Symbolic / Ordinal Entropy (`0x0ab5f0`) & AGC Constants (`0x0a4a1c`)

- **`0x0ab5f0` (`f:0x625f0`, `292 B`, caller `0x0b6cca`):**
  - Ranks `250` (`0xfa`) samples (`10 s @ 25 Hz`), quantizes ranks into `4` ordinal levels `{0, 1, 2, 3}` (`clamp(int(rank / 250.0 × 4.0), 0, 3)`).
  - Builds a `64`-bin (`4³`) histogram of length-3 tuples at sample offsets `(0, 5, 10)` across `240` (`0xf0`) triples.
  - Computes Shannon entropy `-Σ p · log2(p)` via `0x0f5078` (`logf(x) / 0.693147f`), optionally normalized to `[0, 1]` by dividing by `6.0f` (`log2(64)`). Stored at `[r4 + 0x2c]`.
- **`0x0ab714` (`f:0x62714`, `260 B`, caller `0x0ac364`):** Mean of `7` strided (`+25` samples = `1 s @ 25 Hz`) windowed `sqrtf` (`0x0f5148`, returns `NaN` with `errno = 0x21` on `x < 0`) computations.
- **`0x0a4a1c` (`6,844 B` 6-ch AGC) constants:**
  - `0x0a4b3a`: multiplies AGC derate state `[r3+0xc]` by **`0.9659f`** (`≈ 2^(−1/20)`) on every `time-gap detected` event, matching the logged `"within 20m"` derate increment (`"adding 1.0f to derate"`).
  - `0x0a5712`: compares both per-channel PD values (`[r3+0x198]`, `[r3+0x344]`, stride `0x358`) against **`450,000.0f`**.

## 4. Exhaustive `91` 1-Hop External Callee Audit & `345`-Fn `SIGPROC` Coverage Update

All `91` 1-hop external callees outside `f:0x057000..0x076000` were screened by block, callers, strings, and float constants:
- `0x00000..0x3ffff` (`28`), `0x70000..0x7ffff` (`10`), `0x90000..0x9ffff` (`21`), `0xa0000..0xaffff` (`32`).
- **Zero hidden respiratory, sleep-staging, or temperature-compensation modules** exist at the 1-hop boundary of `SIGPROC`. The only non-utility physiological/ML external callees are:
  - `0x0c6128` (`ALREADY_KNOWN` R26 PIP autoencoder),
  - `0x0c3a5c` / `0x0c3ab0` (`ALREADY_KNOWN` config keys `sigproc_wear_detect` / `general_ab_test`),
  - `0x0bff60` (`{0:125, 1:250, 2:375, 3:500}` Hz sample-rate enum helper),
  - `0x0ed0ec`/`0x0ed2e4` (`512`-pt trig/FFT), `0x0f4f40`/`0x0f5078`/`0x0f5148` (libm `expf`/`log2f`/`sqrtf`), `0x0e1xxx` (QP/RTOS), `0x07dcb0` (`PTX130R` NFC SPI).

**Canonical `345`-fn `SIGPROC` byte-weighted coverage (`maverick-50.41.1.0.bin`, `126,512 B`):**
- V29 baseline: `180 / 345` (`52.2%`), `101,908 / 126,512 B` (`80.6%`).
- V30 newly classified (`13` functions, `+5,556 B`): `0x0a0240` (`1,148 B`, NFC BPK SoC unwrap), `0x0ba6fc` (`660 B`, HR post-FFT window prep), `0x0a10b4` (`652 B`, channel event dispatch), `0x0a0ddc` (`512 B`, slot config lookup leaf), `0x0a4898` (`388 B`, AGC channel init), `0x0ae4e4` (`328 B`, `0.3f` threshold leaf), `0x0b6448` (`320 B`, orientation leaf), `0x0ab5f0` (`292 B`, symbolic entropy), `0x0b0454` (`284 B`, `0.732422` FFT candidate matcher), `0x0ab714` (`260 B`, `7×76` windowed `sqrtf`), `0x0bc508` (`256 B`, zero-caller dual filter-bank init), `0x0a0738` (`244 B`, non-physio `pack off`/`puffin` charger), `0x0aea18` (`212 B`, Model D 119-tree temporal GBDT).
- **Updated total: `193 / 345` (`55.9%`) functions = `107,464 / 126,512 B` (`84.9%`) by code bytes.**

## 5. Remaining External Blockers (Unchanged)
Firmware RE is **not** declared complete (`152 / 345` mostly tiny `<=128 B` helpers / tag-reader functions and `1,519` unreachable `OTHER_UNLABELED` functions remain). Major open questions are externally blocked:
- `50.43.1.0`/`50.44.1.0` firmware binaries absent locally.
- No clinical ECG/PSG ground truth.
- Physical Red/IR LED slot assignment (`MEAS2_LEDB == MEAS3_LEDB == 0x6a`).
- No local macOS `xcodebuild`/`XCTest` runner.
