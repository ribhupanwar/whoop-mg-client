# STRAP Firmware Deep Research V12 — Ghidra Inventory Resolution & Clean-Room HR GBDT Feature-Family Architecture

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`). **No binary equivalence with `50.44.1.0` assumed.**

---

## 1. Correction of Incomplete Ghidra Inventory

An earlier V11/deduplication status note checked `C:\STRAP-MCP` only to `-Depth 3` and incorrectly reported no `.gpr` Ghidra projects present. Direct inspection of `C:\STRAP-MCP\firmware\ghidra-projects` confirms **both projects exist locally**:

| Artifact | Path | Modified |
| --- | --- | --- |
| Unrebased project | `C:\STRAP-MCP\firmware\ghidra-projects\Maverick_50_41.gpr` + `Maverick_50_41.rep\` | `2026-12-21` |
| Rebased (`0x49000`) project | `C:\STRAP-MCP\firmware\ghidra-projects\Maverick_50_41_Base49000_20261213-182243-639179.gpr` + `.rep\` | `2026-12-15` |
| Analysis log | `C:\STRAP-MCP\firmware\ghidra-analysis.log` (`16,228 B`) | `2026-12-13` |
| Firmware images | `maverick-50.41.1.0.bin` (`1,734,960 B`), `maverick-50.41.1.0.zbin` (`1,152,584 B`) | `2026-12-13` |

`50.43.1.0` / `50.44.1.0` firmware binaries remain absent locally.

---

## 2. Clean-Room Feature-Family Analysis of the `0x0b9c44` 200-Tree Residual HR GBDT

> **Proprietary-data policy:** Zero model weights, split thresholds, or copied feature tables are included. Only structural pipeline metadata and call-graph categories are reported.

### Deduplication Note
- `0x0b768c` (`f:0x6e68c`) was previously referenced in `docs/research/R18_SPECTRAL_SOURCE_CHAIN_20261214.md:61` as consuming a 780-byte internal feature structure.
- **What is new here:** linking `0x0ad304..0x0ad398` (`f:0x64304..0x64398`) → `0x0b768c` → `397`-float (`0x634 B`) buffer → `255`-index selector (`va 0x121d6a`) → `0x0b9c44` (`200`-tree, depth-8, 12-bit quantized residual HR GBDT) with its exact warmup gate and rolling-statistic helper profile.

### Pipeline Stages (`0x0ad304..0x0ad398`)
1. **Warmup gate (`0x0ad304`):** `cmp r6, #0x3c; bls #0xad3a8` — requires **`> 60` seconds** of history before invoking the 200-tree residual corrector.
2. **Feature builder (`0x0ad326 → 0x0b768c`, `0x634 B = 397` floats):**
   - Copies initial feature slots directly from `[r0 + 0x44..0x9c]` (pass-through baseline inputs).
   - Populates `87` distinct computed `[r4, #off]` derived slots via rolling-window statistical helpers:
     - `0x0b5fe4` (**`47` calls**): rolling window mean accumulator (`sum / count` when `count >= (end - start + 1) / 2`, else fallback default `[r2 + 0x0c]`, stride `0x14 = 20 B`).
     - `0x0b617c` (**`22` calls**): floating-point min/max/clamp helper.
     - `0x0b60a4` (**`16` calls**), `0x0b602c` (**`9` calls**), `0x0b6068` (**`7` calls**): companion stride-`0x14` rolling window statistics.
     - `0x0a91b4` (**`8` calls**), `0x0a915c` (**`6` calls**), `0x0b63f0` (**`5` calls**), `0x0b6374` (**`4` calls**), `0x0a9230` (**`3` calls**), `0x0b61f0` (**`3` calls**): summary/normalizer helpers.
3. **Feature selection density (`va 0x121d6a`, `255` unique indices from `0..396`):**

| Slot Range | Selected Count | Density |
| --- | ---: | ---: |
| `0..49` | `19` | `38.0%` |
| `50..99` | `3` | `6.0%` |
| `100..149` | `14` | `28.0%` |
| `150..199` | `32` | `64.0%` |
| `200..249` | `49` | **`98.0%`** |
| `250..299` | `48` | **`96.0%`** |
| `300..349` | `45` | **`90.0%`** |
| `350..396` | `45` | **`95.7%`** |

`187 / 197` (**`94.9%`**) of slots `200..396` are selected, compared with only `22 / 100` (`22.0%`) in slots `0..99` — showing the model relies heavily on multi-window derived statistics rather than raw pass-through channels alone.

4. **Reliability & STRAP implications:**
   - The `> 60 s` warmup explains why early-start HR tracking relies purely on baseline/PDAF candidates without GBDT residual correction.
   - Because `0x0b9c44` feeds a `[30, 210]` bpm residual directly into the PDAF pool (`0x0b01c8`), residual model disagreement with raw FFT peaks directly motivates monitoring `signalQualityLogVariance` alongside `inner[25]` bit 5 (`V13`).
   - **No production code or protected algorithm modified.**
