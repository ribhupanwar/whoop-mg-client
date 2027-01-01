# STRAP Firmware Deep Research V11 — Undocumented 200-Tree, 12-Bit Quantized Residual HR GBDT (`0x0b9c44`)

Date: 2027-01-01 · Base: PR #785 (`055baeba9d9ecfad35c2f486156bf130d8ee2992`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · **No binary equivalence with `50.44.1.0` assumed.**

## Deduplication Check (`origin/main` + Open PRs)
- **Zero hits** across `origin/main` (`docs/`, `whoop/`, `ios/`, `tests/`) for `0x0b9c44` (`f:0x70c44`), `0x0ad36c` (`f:0x6436c`), `0x16dda8`, `0x154830`, `0x1938e4`, `0x1934e4`, `0x3efa1c3f`, `0.4885`, `30.172`, or `-15.495`.
- Closest prior references (distinct models/targets):
  - `docs/research/MAVERICK_5041_PHASE2_MOTION_CONTRACTS_AND_UTILIZATION_20261215.md:31`: documented the **CNN/LSTM HR model** at `0x000babc8` (`f:0x71bc8`) feeding `0x100ae914`.
  - `docs/research/WHOOP_WAD_FIT_TREE_ENSEMBLE_V106_V110_20261215.md`: documented the **18-feature `STRAP_FIT_DETECTOR` tree ensemble** at `0x667e0` (`va 0x0af7e0`).
- **This PR documents a distinct, previously undocumented 200-tree residual HR GBDT at `0x0b9c44` (`f:0x70c44`) invoked directly by `SIGPROC HR` (`0x0ad36c`).**

## Clean-Room Architectural Specification (`maverick-50.41.1.0.bin`)
> **Proprietary-data policy:** Only structural dimensions, instruction addresses, and scalar dequantization constants are recorded. Zero tree weights, feature tables, split thresholds, or model blobs are extracted or committed.

| Property | Value | Evidence |
| --- | --- | --- |
| Entry point | `va 0x0b9c44` (`f:0x70c44`) | Single `BL` caller at `0x0ad36c` (`f:0x6436c`) |
| Architecture | Binary-heap GBDT regressor | `left = 2*idx + 1`, `right = 2*idx + 2` (`0x0b9cfe..0x0b9d06`) |
| Tree count | **`200` (`0xc8`)** | `cmp r5, #0xc8` (`0x0b9ccc`) |
| Max nodes / tree | **`511` (`0x1ff`, depth 8)** | `cmp r3, #0x1fe; bls` (`0x0b9d08`); feature-offset stride `0x1ff` (`0x154830`) |
| Leaf sentinel | `feature_id == 0xff` | `cmp r2, #0xff` (`0x0b9cb6`) |
| Input feature vector | **`255` unique indices** from `397`-float vector (`min=7, max=396`) | Selector table `va 0x121d6a` (`f:0xd8d6a`), copy loop `cmp r8, #0xff` (`0x0ad35e`) |
| Quantization | **12-bit unsigned (`0..4095`)** packed bitstream | `mov sb, #0xc`, `ubfx r1, r1, #0, #0xc`, div `4095.0f` (`0x457ff000`); bit-offset stride `0x17f8 = 511 × 12` (`0x16da88`) |
| Base score | `0.488497f` (`0x3efa1c3f`) | `0x0b9c56` / `0x0b9d1c` |
| Leaf dequantization | `-15.4955f + (q12 / 4095.0f) × 30.172f` (`0xc177ed60`, `0x41f16034`) | `0x0b9cbe..0x0b9cc6` (additive per-tree residual) |
| Split dequantization | `min[feat] + (q12 / 4095.0f) × range[feat]` | Tables at `va 0x1934e4` (`min`), `va 0x1938e4` (`range`) (`0x0b9cd6..0x0b9cea`) |
| Output integration | `clamp([sl] + residual, 30.0f, 210.0f)` → `0x0a8ae0` → PDAF (`0x0b01c8`) | `0x0ad370..0x0ad398`, `0x0ad466` |

## Significance & Limits
- Confirms `maverick-50.41.1.0.bin` runs **at least three distinct on-device ML models** inside the PPG/HR/fit pipeline: (1) `STRAP_FIT_DETECTOR` 18-feature ensemble (`0x0af7e0`), (2) HR CNN/LSTM (`0x0babc8`), and (3) this **200-tree, 12-bit quantized residual HR GBDT (`0x0b9c44`)** feeding the PDAF tracker (`0x0b01c8`).
- Does **not** prove `0x0b9c44` is present or unchanged in `50.44.1.0` (binary absent locally).
- **No production code or protected algorithm modified.**
