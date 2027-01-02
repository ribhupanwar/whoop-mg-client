# STRAP V28 — Coverage Reconciliation, Model A/B Execution, 6-Ch Optical AGC & Live `statusWord` Validation

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Firmware: `maverick-50.41.1.0.bin` (`BASE = 0x49000`, SHA-256 `74b52a33...1e80`) · Telemetry: `2,503,129` R18 s (`1,479,554` consecutive `statusWord0..2` pairs; `50.44.1.0` checkpoint, **no binary equivalence assumed**).

---

## P0 — Exact Reconciliation of V26 (`324`) vs V27 (`342`) Core `SIGPROC`

| Count | Value | Explanation |
| --- | ---: | --- |
| V26 `SIGPROC_UNLABELED` | `324` | Excluded `13` string-tagged functions in `f:0x057000..0x076000` |
| V26 total in `f:0x057000..0x076000` | `337` | `332` validated `BL` + `5` prologue-only callbacks |
| V27 raw `BL` targets | `342` | `332` + `10` dropped by V26 start-opcode filter |
| Canonical union | `347` | `342` + `5` prologue-only |
| **Canonical real `SIGPROC` functions** | **`345`** | Dropped `2` non-function padding hits (`0x0a9930`, `0x0ae37e`); recovered **`8` real VFP-entry functions** (`0x0abd10`, `0x0b008c`, `0x0b0984`, `0x0b09b8`, `0x0b1334`, **`0x0b9a9c`** V15 peak-energy tracker, `0x0bc204`, **`0x0bc45c`** V27 filter init) |

---

## P1 — Clean-Room Model A / Model B Execution Flow (`0x0bab28` → `0x0babc8`)

- `0x0ad016` calls `0x0bab28`, preparing **`7` channels × `25` float samples (`0x2bc` B = `1 s @ 25 Hz`)** at `sp + 0x678`.
- `0x0ad028` calls `0x0babc8(r0 = 0x100ae8a0 [Model A+B], r1 = sp + 0xc4 [170 features from 0x0bbae8], r2 = sp + 0x678 [7×25 window], r3 = &hr_out)`.
- `0x0baa90` performs exact z-score normalization (mean + variance loop).
- `0x0babc8` outputs **one scalar float HR** clamped to **`>= 30.0f` bpm** (`0x0ad034..0x0ad042`) — feeding `0x100ae914` (`inner[14]` / `inner[29]`) and the V12 residual GBDT (`0x0b9c44`).
- **Model B (`330` FP16 params, `5→7→8→3→8→8→16`)** resides inside the same `0x100ae8a0` descriptor (zero external refs outside `0x0bb348`). Zero proprietary weights committed.

---

## P3 — 6-Channel Optical AGC (`0x0a4a1c..0x0a64d0`, `6,844 B`) & Live `statusWord0..2` Validation

### Deduplication
- Zero prior hits on `origin/main` for `mystic AGC`, `greedy AGC`, `AGC: model search`, or `AGC %u:`.

### Static `50.41.1.0` Architecture
- Supports **two modes**: **`greedy AGC mode`** (increase + decrease range tests) and **`mystic AGC mode`** (increase range test).
- Performs a **model search** over `(LED current ind, PDA offset ind, PDB offset ind)` (`POSITIVE WARN`, `NEGATIVE WARN`, `PDA/PDB too low → decrease offset`, `PD too high → decrease LED & reset offsets`, `time-gap detected`).
- Maps directly onto `R18 statusWord0..2` (`LED` bits `8..11`, `offset` bits `4..7`, non-reporting pattern `0x0c00`).

### Live `50.44.1.0` Telemetry Validation (`n = 1,479,554` consecutive pairs)

| State / Transition | `n` | HR jump `>=3 bpm/s` | HR jump `>=5 bpm/s` | RR cov `%` | `sq <= -5.2` `%` | `sq > -3.5` `%` | `b5` `%` | `mot` (g) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `steady` | `1,478,348` | `0.83%` | `0.066%` | `58.6%` | `34.9%` | `16.7%` | `47.9%` | `0.0663` |
| **`led_chg` (`ΔLED`)** | `1,091` | `1.00%` | **`0.803%` (`12.2×`)** | `73.0%` | `55.8%` | `18.4%` | `26.2%` | `0.0400` |
| **`offset_only_chg`** | `115` | **`2.65%`** | **`0.885%` (`13.4×`)** | `17.4%` | `6.1%` | `73.9%` | `95.7%` | `0.0970` |
| **`nonrep = 0` (all 3 active)** | `11,947` | **`0.01%`** | **`0.000%`** | **`90.1%`** | **`73.8%`** | **`2.0%`** | **`17.0%`** | `0.0135` |
| `nonrep = 1` | `489` | `1.64%` | `0.409%` | `71.4%` | `57.1%` | `17.4%` | `32.7%` | `0.0639` |
| `nonrep = 2` (normal 1-ch) | `1,467,061` | `0.84%` | `0.067%` | `58.4%` | `34.6%` | `16.8%` | `48.2%` | `0.0667` |
| **`nonrep = 3` (all `0x0c00`)** | `57` | `1.82%` | **`1.818%` (`27.5×`)** | `3.5%` | **`0.0%`** | **`93.0%`** | **`100.0%`** | `0.1295` |

- `Type-40` overlap (`n = 117,586` steady vs `90` `led_chg` vs `4` `offset_only_chg`): `led_chg` inside `(le_-5.2, b5=0)` shows `1.75% >=10 bpm` (`n=57`) vs `0.65%` steady (small-`n` caveat; no production change warranted since transitions represent `0.08%` of seconds).

---

## P4 & P5 — Remaining Sensor Wrappers & `2,748`-Function Call-Graph Triage
- **P4:** `0x064b08` (`temp_sensors_ao.c`, `64 B`) and `0x0c3000` (`ecg_control_ao.c`, `56 B`) are thin active-object initializers; `0x08cdf4` is a 4-way debug-menu enum string lookup; `0x0c3ed4` reads/writes `dorset_inhibit_wpt` (wireless power transfer inhibit).
- **P5 (`2,748` total functions):** `337` core `SIGPROC` seeds → **`91`** 1-hop external callees → **`892`** transitive external callees (`236` in `0x80000` math/DSP, `200` in `0xa0000` libm/newlib, `130` in `0x90000` runtime, `66` in `0x70000`, `260` in `0x00000..0x5ffff`) → **`1,519` (`55.3%`)** completely unreachable from `SIGPROC` (RTOS/BLE/HAL/boot/UI/storage/security — excluded).

---

## Verification
- `tests/test_v28_grand_audit_fixtures.py` and `scripts/check_algorithm_freeze.py --base origin/main`.
- Zero proprietary weights, private captures, firmware modifications, or protected-algorithm edits.
