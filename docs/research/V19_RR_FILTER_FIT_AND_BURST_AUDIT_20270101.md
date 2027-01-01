# STRAP V19 — 20% RR Filter Leakage Under `b0`, Full 2.5M-Row `STRAP_FIT_DETECTOR` States & Spectral-Burst Negative Result

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Archive: `2,503,129` R18 seconds (`50.44.1.0` checkpoint; **no binary equivalence with `50.41.1.0` assumed**; **no clinical ECG ground truth**).

---

## Deduplication Check
- Closest prior work: V6 (`#780`, unstratified `fit==2` parity), V10 (`#784`, `spectral_burst.py`), V16 (`#791`, `inner[25].b0` firmware proof), V18 (`#793`, raw resting `RMSSD` inflation under `b0`).
- **What is new:**
  1. Measures how much `b0 == 1` leaks past STRAP's existing **20% delta RR filter** (`whoop/accuracy/quality.py:105`) during resting sleep (`sleepState == 2 && dynamicAccelG <= 0.02 g`).
  2. Full `2,503,129`-row motion-stratified breakdown of **all four `STRAP_FIT_DETECTOR` states (`0, 1, 2, 3`)** (previous audits focused on `fit == 2` only).
  3. Reproducible negative result showing `inner[26..27]` spectral burst presence/absence carries practically zero discrimination (`98.85%` active).

---

## 1. Existing 20% Delta RR Filter Leakage (`sleepState == 2 && motion <= 0.02 g`)

| `b0` (`inner[25].bit0`) | Total RR beats | Accepted `%` | Rejected `%` | Post-20%-Filter `RMSSD` |
| ---: | ---: | ---: | ---: | ---: |
| `0` | `898,845` | **`99.66%`** | `0.34%` | **`40.00 ms`** |
| **`1`** | **`15,904`** | **`66.85%`** | **`33.15%` (`97.5×`)** | **`62.82 ms` (`1.57×`)** |

**Takeaway:** The existing 20% delta filter removes `33.15%` of `b0 == 1` beats, yet `66.85%` (`~10,632` beats) still pass with **`1.57×`** higher post-filter `RMSSD`. Do **not** modify STRAP's protected HRV algorithm without ECG/Atria owner-reviewed evidence (`b0 == 1` may overlap true physiological variability/ectopy).

---

## 2. Full 2.5M-Row `STRAP_FIT_DETECTOR` (`0..3`) Stratified by Motion (`n = 2,503,129`)

| Motion Band | `fit` | `n` | `HR==0` `%` | RR cov `%` | `sq <= -5.2` `%` | `b5` `%` | `b0` `%` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `still (<=0.02 g)` | `0` | `1,475,298` | `0.03%` | **`80.4%`** | **`59.0%`** | `28.5%` | `9.9%` |
| `still` | `1` | `37` | `0.00%` | `16.2%` | **`0.0%`** | **`86.5%`** | `46.0%` |
| `still` | `2` | `135` | `0.00%` | `19.3%` | **`0.7%`** | **`98.5%`** | `53.3%` |
| `still` | `3` | `168` | `0.00%` | `7.1%` | **`0.0%`** | **`92.3%`** | `48.2%` |
| `light (0.02..0.10 g)` | `0` | `688,122` | `0.07%` | `38.1%` | `2.4%` | `68.4%` | `40.3%` |
| `light` | `1 / 2 / 3` | `103 / 528 / 1,078` | `0.00%` | `0.2%–1.9%` | **`0.0%`** | **`95.7%–98.3%`** | `56.2%–63.1%` |
| `active (>0.10 g)` | `0` | `331,327` | `0.13%` | `10.3%` | `0.0%` | `82.8%` | `52.5%` |
| `active` | `1 / 2 / 3` | `349 / 2,292 / 3,692` | `0.00%` | **`0.00%–0.03%`** | **`0.0%`** | **`95.7%–99.4%`** | `55.5%–63.9%` |

**Takeaway:** **ANY nonzero fit state (`fit != 0`, `8,382` s = `0.335%`)** — not only `fit == 2` — marks near-total optical degradation across *all* motion bands (`0.0%–0.7%` calibrated `sq`, `86.5%–99.4%` `b5=1`, `<= 0.03%` active RR). Still do **not** assign unsupported loose/tight physical labels.

---

## 3. Negative Finding — Spectral Burst Presence (`inner[26..27]`)
- `914,858 / 925,483` (**`98.85%`**) of `aux12` seconds fall inside an active `<= 460 s` burst (only `55` inactive rows in `Type-40 aux12`).
- Burst presence/absence is **uninformative** for reliability scoring; do **not** add a burst-active flag to reliability tiers.

---

## 4. Verification & Boundary
- `tests/test_v19_audit_fixtures.py` and `scripts/check_algorithm_freeze.py --base origin/main`.
- Zero protected algorithms, production decoders, weights, or private data modified/committed.
