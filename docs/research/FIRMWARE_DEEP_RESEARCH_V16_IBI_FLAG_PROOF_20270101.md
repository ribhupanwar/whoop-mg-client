# STRAP Firmware Deep Research V16 — Instruction-Exact Proof of `R18 inner[25]` Bit 0 (`== R26[73]`) & `inner[24]` Bit 7 HR Seed (`0x0ac438` → `0x100abfd0`)

Date: 2027-01-01 · Base: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`, **independent PR**)  
Firmware analyzed: authorized `maverick-50.41.1.0.bin` (`BASE = 0x49000`, SHA-256 `74b52a33...1e80`).  
**No binary equivalence with `50.44.1.0` is assumed.**

---

## Deduplication Check
- **Closest prior work:**
  - `V7` (`PR #781`): empirically proved `R26[73] == inner[25] & 1` (`34,580 / 34,581`) and `motion <= 0.03f && b73 == 0` → `20,478 / 20,478` `morphology_pass == 1`.
  - `V10` (`PR #784`): empirically measured `inner[25]` bit 0 `Type-40` error (`4.29×` vs OFF).
  - `V15` (`PR #790`): proved `inner[24]` bit 7 (`state == 3` in `0x0abbf0`) uses `arg6 + 0xda0` as its direct HR fallback.
  - `STRAP_RE_LAB_V2_REMAINING_DISCOVERY_20261223.md:60` referenced `f:0x65638` (`va 0x0ae638`) in an AC/DC filter note.
- **What is genuinely new:**
  - Zero prior hits on `origin/main` for `0x0ac438` (`f:0x63438`), `0x100abfd0`, `0x100acd48`, `0x3eaaaaab`, or `max_ibi / min_ibi > 1.5f`.
  - Resolves the **exact producer** of both `inner[25]` bit 0 (`== R26[73]`, `0x100abfd0 + 0xd78`) and the `inner[24]` bit 7 fallback HR (`0x100abfd0 + 0xda0`), and corrects the description of `0x0ae638` (`f:0x65638`).

---

## 1. Complete Call Chain & Exact RAM Addresses (`50.41.1.0`)

1. `0x0a189a..0x0a189e`: calls `0x0a9314(r0 = 0x1009b488, r1 = 0x1009a920)`.
2. `0x0a936c`: loads `r6 = 0x100abfd0` (passed as `r2` to `0x0ac438` at `0x0a9382..0x0a9388`, and as `arg6` / `sp + 0x10f0` to `0x0ac6ec` at `0x0a93e8..0x0a93f0`).
   *(Stack offset check for `0x0ac6ec`: `push.w {r4..fp, lr}` `0x24` + `vpush {d8..d10}` `0x18` + `sub.w #0x10a0` + `sub #0xc` = `0x10e8`; `sp + 0x10f0` = caller `sp + 0x08` = `r6` = `0x100abfd0`.)*
3. `0x0ac472..0x0ac47a`: calls `0x0ae638(r0 = 0x100abfd0, r1 = 0x190, r2 = sp + 8)`:
   - Enforces `r1 == 0x190` (`400` samples) at `0x0ae648`.
   - Zeroes `0xb8`-byte output struct at `sp + 8` (`count` at `+0x00`, up to `45` float IBIs at `+0x04..+0xb3`, flag byte at `+0xb4`).
   - Computes peak/trough intervals at `0x0ae9d6..0x0aea12`: `((r1[1] - r1[0]) + (r0[1] - r0[0])) / 100.0f` (`0x42c80000`), outputting intervals in **seconds** (confirmed by `60.0f / mean_ibi` below).
4. `0x0ac482..0x0ac52a`: **IBI clamp & spread check** (`out[0xb4]` at `sp + 0xbc`):
   - `min_ibi_clamp = 0.333333f` (`180 bpm`, `0x3eaaaaab`) when `[r4+0xe52] != 0 && (state & ~2) != 1`, else `0.5f` (`120 bpm`).
   - `max_ibi_clamp = 2.4f` (`25 bpm`, `0x4019999a`, `0x0ac4d2`).
   - Clamps each IBI to `[min_ibi_clamp, 2.4f]`; sets `out[0xb4] = 1` if:
     1. **Any IBI was clamped** (`< min_ibi_clamp` or `> 2.4f`, `0x0ac578..0x0ac5ac`), **OR**
     2. **`max_ibi / min_ibi > 1.5f`** (`0x0ac510..0x0ac52a`).
5. `0x0ac52e..0x0ac536`: `memcpy(0x100abfd0 + 0xcc4, sp + 8, 0xb8)` → writes `out[0xb4]` to **`0x100abfd0 + 0xd78` = `0x100acd48`**.
6. `0x0ac53a..0x0ac562`: writes **`0x100abfd0 + 0xda0` = `0x100acd70`**:
   - If `[r4+0xe52] != 0 && (out[0xb4] == 0 || r6 != 0)`:
     - If `count > 0`: **`60.0f / mean_ibi`** (`(1.0f / s16) * 60.0f`, `0x42700000`).
     - Else: holds previous `[0x100abfd0 + 0xd9c]`.
   - Else: `0.0f`.

---

## 2. All Three Consumers of `0x100acd48` (`[r6 + 0xd78]`)

| VA | File offset | Consumer |
| --- | --- | --- |
| `0x0ac8bc` | `0x638bc` | Sets `inner[25]` bit 0 (`0x100` in `[r4, #4]`), which `0x0a1a92..0x0a1a96` extracts (`ubfx r3, r3, #8, #1`) into `R26[73]` (`[r4 + 0x208]`). |
| `0x0adc90` | `0x64c90` | Converts `[r3 + 0xd78]` to float and writes `[sp + 0x304]` inside the V12 HR GBDT feature pipeline (`0x0ad36c`). |
| `0x0b6e08` | `0x6de08` | Selects float multiplier `1.0f` when `[r3 + 0xd78] != 0`, else `[pc + 0x330]`. |

---

## 3. Unified Explanation of V6 / V7 / V10 / V15 Observations
1. **`inner[25]` bit 0 == `R26[73]`** (`34,580 / 34,581` live parity) is **not** wrist contact — it is the **PPG time-domain IBI clamp-or-spread flag** (`any IBI clamped to [0.333333/0.5, 2.4] s` OR `max_ibi / min_ibi > 1.5f`).
2. **`inner[24]` bit 7 (`state == 3`, PR `#790`)** falls back directly to **`60.0f / mean_ibi`** (`[0x100acd70]`) when both FFT bins and the 3-channel consensus motion-harmonic bin are zero.
3. Because `r6 != 0` permits `[0x100acd70]` even when `out[0xb4] == 1` (`0x0ac546`), the time-domain IBI fallback can remain active during irregular/clamped PPG beats.

---

## 4. Correction Note
- Prior `STRAP_RE_LAB_V2_REMAINING_DISCOVERY_20261223.md:60` grouped `0x65638` (`va 0x0ae638`) with AC/DC struct helpers. Direct disassembly confirms `0x0ae638` is the **400-sample (`0x190`) PPG peak/trough IBI extractor** outputting `count`, up to `45` intervals in seconds, and initial flag byte `out[0xb4]`.

---

## 5. Verification & Boundary
- Documentation-only PR; zero code/decoder/protected-algorithm changes.
- `scripts/check_algorithm_freeze.py --base origin/main`: PASS (16 protected tests).
- No proprietary model weights, private data, or raw captures committed.
