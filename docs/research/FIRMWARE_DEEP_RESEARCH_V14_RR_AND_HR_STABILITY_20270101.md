# STRAP Firmware Deep Research V14 — Full 2.5M-Row RR Discontinuity & HR Stability Under `inner[25]` Bits 5 & 6

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**) · Archive: `2,502,730` complete R18 seconds (`50.44.1.0` checkpoint; no binary equivalence with `50.41.1.0` assumed).

---

## Deduplication Check
- Closest prior work: V13 (`PR #787`, Type-40 cross-stream HR error) and V6 (`PR #780`, unstratified 8-bit `inner[25]` census).
- **What is new:** full-archive **beat-to-beat RR discontinuity (`|RR_k − RR_{k-1}| > 250 ms`)**, **extreme HR jump (`>= 5 bpm/s`)**, and **RR coverage** jointly stratified by `(sq, b5, b6)` and `(motion, b5)`.

---

## 1. Full-Archive `(sq, b5, b6)` Matrix (`n = 2,502,730`)

| `sq` band | `b5` | `b6` | `n` | `HR==0` % | RR cov % | HR jump `>=5 bpm/s` | `RR jump >250 ms` % | RR pairs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| **`<= -5.2`** | **`0`** | **`0`** | **`808,881`** | `0.000%` | **`96.09%`** | `0.000%` | **`0.05%`** | `159,602` |
| `<= -5.2` | `0` | `1` | `4,038` | `0.000%` | `46.38%` | `0.000%` | `0.37%` (`7.4×`) | `545` |
| `<= -5.2` | `1` | `0` | `63,289` | `0.000%` | `88.86%` | `0.000%` | `0.35%` (`7.0×`) | `5,442` |
| `<= -5.2` | `1` | `1` | `9,722` | `0.000%` | `68.51%` | `0.000%` | **`0.79%`** (`15.8×`) | `757` |
| **`-5.2..-3.5`** | **`0`** | **`0`** | **`492,650`** | `0.000%` | **`66.71%`** | **`0.009%`** | **`10.47%`** | `109,482` |
| `-5.2..-3.5` | `0` | `1` | `21,844` | `0.000%` | `29.88%` | `0.046%` | `19.82%` | `2,452` |
| `-5.2..-3.5` | `1` | `0` | `360,217` | `0.000%` | `48.16%` | `0.060%` | `19.67%` | `56,717` |
| `-5.2..-3.5` | `1` | `1` | `352,091` | `0.000%` | `28.19%` | `0.052%` | **`27.40%`** | `36,224` |
| `> -3.5` | `0` | `0` | `1,415` | `21.625%` | `22.40%` | `0.542%` | `21.00%` | `100` |
| `> -3.5` | `0` | `1` | `340` | `0.000%` | `10.29%` | `0.588%` | `30.00%` | `20` |
| `> -3.5` | `1` | `0` | `28,502` | `3.568%` | `13.46%` | `0.569%` | `35.58%` | `1,540` |
| `> -3.5` | `1` | `1` | `360,140` | `0.000%` | `9.20%` | `0.294%` | **`44.50%`** | `13,787` |

*(Note: reduced discontinuity is an internal stability signal, not clinical accuracy without ECG.)*

---

## 2. Full-Archive `motion × b5` Matrix (Controls Directly for Wrist Motion)

| Motion band | `b5` | `n` | RR cov % | HR jump `>=5 bpm/s` % | Jump Ratio (`b5=1 / b5=0`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| `still (<=0.02 g)` | `0` | `1,054,759` | **`91.74%`** | **`0.003%`** | — |
| `still (<=0.02 g)` | `1` | `420,879` | `52.29%` | **`0.133%`** | **`44.3×`** |
| `light (0.02..0.10 g)` | `0` | `217,372` | **`60.84%`** | **`0.012%`** | — |
| `light (0.02..0.10 g)` | `1` | `472,459` | `28.06%` | **`0.146%`** | **`12.2×`** |
| `active (>0.10 g)` | `0` | `57,037` | **`25.81%`** | **`0.007%`** | — |
| `active (>0.10 g)` | `1` | `280,623` | `7.11%` | **`0.130%`** | **`18.6×`** |

Even controlling directly for wrist motion, `inner[25]` bit 5 (`b5 == 1`) strongly separates unstable HR jumps (**`12.2×`–`44.3×`**) and RR dropouts (**`-18.7 pp` to `-39.5 pp`**).

---

## 3. Verification & Boundary
- `tests/test_v14_rr_stability_fixtures.py`: PASS.
- Zero protected algorithms modified; diagnostic evidence only.
- **No remaining high-value local targets** without `50.44.1.0` binary firmware or clinical ECG/PSG ground truth.
