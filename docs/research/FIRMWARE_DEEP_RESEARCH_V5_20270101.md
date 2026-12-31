# STRAP Firmware Deep Research V5 — Unexplored R18 Fields, Dropouts & Timing (`2027-01-01`)

**Base:** PR `#777` (`885c813c7e2b02e8fa644d3761b21dbd3cf1ee88`)  
**Scope:** Strictly unexplored targets after deduplicating against V1–V4, `V18_FULL_112BYTE_CENSUS_AND_REV11_PROOF_20261212.md`, `FIRMWARE_R18_SLEEPFLAG_AND_STATUS_SOURCE_20261215.md`, and `WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md`.  
**Data:** `217,975` contiguous rich-schema R18 seconds from `primary-archive` (`50.44.1.0` checkpoint; aggregate only) + `maverick-50.41.1.0.bin` (`74b52a33...1e80`, rebase `0x49000`). No binary equivalence assumed. Zero protected algorithm changes; backup PRs `#764`–`#773` untouched.

---

## 1. Deduplication Note (Prior Knowledge Preserved)
- `12,000 / stepCadence` (`r / (4 × 50)` quarter-samples) is **`ALREADY_KNOWN`** (`WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md`). V5 adds independent corroboration on active `RUN` (`ac = 2`, `n = 21`) — previously `0` run blocks existed in that doc.
- `inner[27]` bits 5–6 / `inner[73]` bits 4–5 = `SLEEPFLAG` (`0..3`) is **`ALREADY_KNOWN`**. V5 isolates the **previously unexplained** `inner[73]` bits 2–3 (`[r5 + 0x209] & 3`).

---

## 2. Genuinely New V5 Discoveries

### 2.1 `inner[73]` bits 2–3 (`[r5 + 0x209] & 3`) — **PROVEN `STRAP_FIT_DETECTOR` (`0x000af1dc`)**
**MAJOR CORRECTION to `docs/research/strap_firmware_utilization_matrix.json`** (which previously misclassified `fw_internal_fit_xgb` as `INTERNAL_ONLY` / `"Not transmitted"`):
- `0x058c86: bl #0xaf1dc` (file `0x0661dc`, bracketed by `"SIGPROC: cnt %u, strap-fit runtime: %.2f ms"` at `0xd57a8` / `0xd57af` and referencing `STRAP_FIT_DETECTOR` strings at `0x108be6`/`0x108c2a`).
- `0x058d02`: `strb.w r6, [r4, #0x209]` → `0x04f408..0x04f412` packs `[r5+0x209] & 3` directly into **`inner[73]` bits 2–3** (`V18Sample.strapFitStateRaw` in Swift; `strap_fit_state_raw` added in Python `whoop/records.py` for parity!).
- `0x058cfc..0x058d0c`: When **`r6 == 2`**, it **also** sets bit 11 of `[r4+4]` (`0x800`) → **`inner[25]` bit 3 (`0x08`, `cardiacFlags & 0x08`)**.
- **`217,975 / 217,975` (`100.000%`) cross-firmware confirmation on live `50.44.1.0`:**
  - `fit = 0, cf_bit3 = False`: `216,749`
  - `fit = 1, cf_bit3 = False`: `27`
  - `fit = 2, cf_bit3 = True`: **`182`** (zero exceptions!)
  - `fit = 3, cf_bit3 = False`: `1,017`
- **`0x058bf6`**: `[r4 + 0x20b]` (`inner[73]` bits 6–7, `additional_state_raw`) is **hardcoded `0`** in `50.41.1.0` (never written elsewhere in `0x49000..0x6b000`).

Across `217,975` contiguous seconds in `primary-archive`, **`1,226 / 1,226` (`100.0%`)** nonzero `strap_fit_state_raw` values occur exclusively in `sleepState == 0`:

| `fit_state` (`(b73>>2)&3`) | `n` | `cf_bit3` (`b25&8`) | `sleepState == 0` | RR Coverage | Median `dynAccelG` | Median HR (bpm) | Median PDAF `sq` |
|---:|---:|:---:|---:|---:|---:|---:|---:|
| `0` | `216,749` | `False` (`100%`) | `54.59%` (all 0..3) | `58.84%` | `0.0080 g` | `87.0` | `-5.2126` |
| `1` | `27` | `False` (`100%`) | **`100.0%`** | **`0.00%`** | `0.1349 g` | `117.0` | `-2.8474` |
| `2` | `182` | **`True` (`100%`)** | **`100.0%`** | **`18.13%`** | `0.1293 g` | `106.0` | `-3.1726` |
| `3` | `1,017` | `False` (`100%`) | **`100.0%`** | **`1.47%`** | `0.1511 g` | `115.0` | `-2.8466` |

### 2.2 `inner[24]` Bit 6 (`0x40`) & Bit 7 (`0x80`) Relationships
- **Bit 6 (`0x40`):** `True` (`n = 6,322`) → **`95.95%`** RR coverage vs **`57.41%`** when `False` (`n = 211,653`, **`+38.54 pp`**). Matches `inner[28]` bit 6 in **`217,965 / 217,975`** (`10` mismatches where `b24=1, b28=0`).
- **Bit 7 (`0x80`):** `True` (`n = 8,190`) → `|HR − RR_HR|` MAE = **`9.307 bpm`** vs **`5.704 bpm`** when `False` (**`1.63×` worse**). Appears across all sleep states (`0: 3,671`, `1: 578`, `2: 3,469`, `3: 472`).

### 2.3 `inner[26..27]` (`packedCardiacStateWordRaw`) Remaining Bits
- **Bit 15 (`b27 & 0x80`, `n = 473`):** `heartRate == 0` rate is **`0.63%`** vs **`0.01%`** when clear (`63×`), while median `dynAccelG` (`0.0124` vs `0.0120`) and `sq` (`-4.8755` vs `-4.9032`) are nearly unchanged.
- **Bit 12 (`b27 & 0x10`):** Ultra-rare (`4 / 217,975`).
- **Low 12 bits (`w16 & 0x0FFF`):** Uncorrelated with `HR` (`r = 0.0025`), `sq` (`r = 0.0097`), and `rr_cnt` (`r = 0.0072`).

### 2.4 `header.flags` (`0x4f26a..0x4f27e` + `0x571dc`) & Zeroed `inner[75..95]` (`0x4f42e..0x4f442`)
- `header.flags` bit 7 (`0x80`): `0x4f278` checks `sample_rate == 0x19` (**25 Hz**).
- `header.flags` bit 1 (`0x02` → `0x82`): `0x571dc` returns `*(u8*)(r3 + 0x20d)`; `0` in all `217,975` tail seconds.
- `inner[75..95]` (`outer[0x53..0x67]`): proven hardcoded `0` in the `50.41.1.0` serializer (5 × `str r3=0` + `strb r6=0`).

### 2.5 RR Dropout Run Lengths, `subsecQ15` Timing & `skinTempC` Update Cadence
- **RR dropout runs (`n = 3,705`):** **`73.47%`** are brief (`<= 3 s`, median **`1.0 s`**); `p90 = 55.0 s`, `p99 = 372.8 s`, `max = 2,425 s` (`40.4 min`), **`9.15% >= 60 s`**.
- **`subsecQ15` 1-s stability:** **`99.79%`** exact `Δ = 0` between consecutive 1-s rows (`nonzero = 0.21%`, `p50 = p95 = 0`, max step `3,277` ticks = `100.0 ms`).
- **`skinTempC` update cadence:** `30.72%` unchanged between consecutive 1-s frames (`~69.3%` update rate at `0.01 °C` resolution).
- **`pdMeanA` / `pdMeanB` (`inner[98..99]`):** Negligibly correlated with PDAF `sq` (`r = -0.0432 / -0.0581`) and `|HR − RR_HR|` (`r = 0.053`).

### 2.6 Active-`RUN` Corroboration of `12,000 / stepCadence` (`ALREADY_KNOWN` formula)
- `activityClass == 1` (`WALK`, `n = 4,656` active `1..4` step/s rows): `cad_med = 126.0`, `mean step_delta = 103.9 spm` (`ratio = 1.355`).
- `activityClass == 2` (`RUN`, `n = 21` active `1..4` step/s rows): `cad_med = 67.0` (`12,000 / 67.0 = 179.1 spm` vs observed **`174.3 spm`**, **`2.7%` match**).
- **Existing STRAP presentation bug confirmed (not modified here):** `ios/Strap/Analysis/NativeSensorSnapshot.swift:266` still forwards raw `stepCadence` (quarter-sample period) under `stepCadenceSPM` (as noted in `WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md`).

---

## 3. Unresolved Questions & Next Targets
1. Exact semantic label for `inner[73]` bits 2–3 (`[r5 + 0x209]`) inside `maverick-50.41.1.0.bin` (`0x58...` producer trace).
2. Exact semantic label for `inner[24]` bit 7 (`8,190` occurrences, `1.63×` worse `|HR − RR_HR|`).
3. Fix `NativeSensorSnapshot.swift:266` `stepCadenceSPM` label/conversion in an isolated Swift PR once verified against device profile (`100`/`400 Hz` eDMP).
