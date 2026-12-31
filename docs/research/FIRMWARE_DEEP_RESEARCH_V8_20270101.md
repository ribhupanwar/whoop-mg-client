# STRAP Firmware Deep Research V8 — Complete `inner[24..27]` Cardiac Flag Map & Bit 7 FFT-Disagreement Proof

Date: 2027-01-01 · Base: PR #781 (`b573bc0b9199ee004876208304e915c86c27f8fc`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · Telemetry checkpoint: `50.44.1.0` (no binary equivalence assumed).

All statistics are sanitized aggregates from authorized read-only local archive (`n = 2,503,129` R18 rows). No raw rows, timestamps, or device IDs are committed.

---

## 1. End-to-End Call Chain (`SIGPROC` → R18 `inner[24..27]`) — CONFIRMED

```text
0x0a189e  bl #0xa9314   (SIGPROC HR tracker)
  ├─ 0x0a93f0  bl #0xac6ec  (2048-pt 25 Hz FFT cardiac flag builder; writes r6 -> [sp+0x1104] == caller sp+0x58)
  │    stack offset check: push {r4..fp,lr} (0x24) + vpush {d8..d10} (0x18) + sub sp (0x10ac) + arg11 (0x1c) = 0x1104
  ├─ 0x0a93fc  bl #0xaf910  (updates inner[26..27] bits)
  └─ 0x0a9432  str [sp+0x58] -> [r4_out + 0xa3c]  (serialized to R18 inner[24..27])
0x0a1bba  bl #0xafbbc   (SLEEPFLAG: WAKE/STILL/SLEEP -> inner[27] bits 5 & 6)
0x0a1d08  orr #0x800    (STRAP_FIT_DETECTOR == 2 -> inner[25] bit 3)
0x0a1c14  bl #0xad514   (clamps [0x100ae914] to [30.0, 210.0] bpm, rounds +0.5f -> inner[29] when [r7+0xef8] != 0)
```

---

## 2. Exact `inner[24..27]` Bit Map (`50.41.1.0`)

| R18 Byte | Bit | `u32` Mask | Exact Firmware Condition | Address |
| --- | ---: | --- | --- | --- |
| `inner[24]` | `0` | `0x00000001` | `[r4+0x23c] != 0 && [r4+0x23d] != 0` | `0x0ac8ce..0x0ac8d6` |
| `inner[24]` | `1` | `0x00000002` | **3-axis accel rail clip** (`>= +7.9628 g` or `<= -7.9667 g`) | `0x0ac8ea..0x0ac944` |
| `inner[24]` | `2` | `0x00000004` | Warmup counter `<= 9` (first 10 s) | `0x0ac94c..0x0ac952` |
| `inner[24]` | `3` | `0x00000008` | Float `[r4+0x214]` changed | `0x0ac984..0x0ac9b6` |
| `inner[24]` | `4` | `0x00000010` | Float pair `[r4+0x21c..0x220]` changed | `0x0ac95a..0x0ac980` |
| `inner[24]` | `6` | `0x00000040` | `> 21 / 30` (`> 70%`) entries `> 2` in 30-s ring | `0x0aca8a..0x0aca92` |
| `inner[24]` | `7` | `0x00000080` | `[sp+0x88] == 3` | `0x0acb40..0x0acb56` |
| `inner[25]` | `0` | `0x00000100` | `[r3+0xd78] != 0` (mirrored to **R26 byte 73**, `34,580/34,581`; bypasses R26 morphology gate) | `0x0ac8c0..0x0ac8ca` |
| `inner[25]` | `3` | `0x00000800` | `STRAP_FIT_DETECTOR == 2` (`2,503,129/2,503,129`) | `0x0a1cfc..0x0a1d0c` |
| `inner[25]` | `4` | `0x00001000` | `[sp+0x678] < 5.0f` (ch1 PPG spectral peak/floor ring `< 5.0`) | `0x0ac9a6..0x0ac9c4` |
| `inner[25]` | `5` | `0x00002000` | `[sp+0xa74] < 10.0f` (ch2 PPG spectral peak/floor ring `< 10.0`) | `0x0ac9be..0x0ac9d2` |
| `inner[25]` | `6` | `0x00004000` | `[sp+0x30] > 5` (return of `0x0abab8` `> 5`) | `0x0ac9e2..0x0ac9e6` |
| `inner[25]` | **`7`** | **`0x00008000`** | **`\|HR_bpm − FFT_2048_peak_bin × 0.732421875\| > 10.0 bpm`** | `0x0ac80c..0x0ac9dc` |
| `inner[27]` | `4` | `0x10000000` | `[r4+0x23e] != 0 && [r4+0x23f] != 0` | `0x0ac8da..0x0ac8e6` |
| `inner[27]` | `5` | `0x20000000` | `SLEEPFLAG` state `STILL` bit (`0b01`, 30-s window, `motion_short < 0.04f`) | `0x0afd26..0x0afd30` |
| `inner[27]` | `6` | `0x40000000` | `SLEEPFLAG` state `SLEEP` bit (`0b10`, 30-s window, `motion_long < 0.025f`) | `0x0afd32..0x0afd3c` |

*Compiler-pipeline note (`0x0ac9a6..0x0ac9dc`):* GCC schedules `vcmpe.f32`/`vmrs` pipelined across three independent comparisons (`0x0ac9a6` → `0x0ac9ba` → `0x0ac9c2` for `0x1000`; `0x0ac9be` → `0x0ac9c8` → `0x0ac9d0` for `0x2000`; `0x0ac9cc` → `0x0ac9d6` → `0x0ac9da` for `0x8000`). That is why bits `5` and `7` legitimately co-occur `58,372` times in the archive.

---

## 3. Resolution of the `inner[25]` Bit 7 Divergence Paradox (`n = 64,491` HR+RR s)

Constant `0x3f3b8000 = 0.732421875 = 25 × 60 / 2048` exact to IEEE-754 single precision — confirming a **2048-point FFT @ 25 Hz**.

| Metric | `inner[25] & 0x80` (`n = 64,491`) | Low-motion good-`sq` control (`n = 100,000`) |
| --- | ---: | ---: |
| Signed `HR − RR_HR` median (bpm) | `+8.76` (`p10=-17.63`, `p90=+24.92`) | `-0.11` |
| `\|HR − RR_HR\|` median (bpm) | **`12.71`** | `2.23` |
| `\|HR − RR_HR\|` mean (bpm) | **`16.32`** (**`5.16×`**) | `3.16` |
| `\|HR − RR_HR\| >= 20 bpm` | `21.84%` (`ratio>=1.4`: `7,285`; `<=0.72`: `3,053`) | — |
| RR CV (`len >= 2`) median / p75 | `0.0219` / **`0.0827`** | `0.0108` / `0.0196` |
| Run length median / p90 / max | `1.0 s` / `4.0 s` / `48 s` (`53,591` runs) | — |

This completely resolves the V6 paradox: bit 7 is **not** a contact or motion-dropout bit; it is the firmware's **live HR-tracker vs 2048-pt PPG FFT peak disagreement flag (`> 10.0 bpm`)**, catching transient multimodal/ectopic/harmonic divergence even at `0.0081 g` stillness and `60.95%` RR coverage.

---

## 4. `inner[29]` Secondary HR Clamp (`0x0ad514`)

- Called at `0x0a1c14` when `[r7+0xef8] != 0`, packed into `inner[29]` (`r4[8] >> 8`).
- Clamps float `[0x100ae914]` to **`[30.0f, 210.0f]` bpm** (`0x43520000 = 210.0f`), adds `0.5f`, converts to `uint8` (`0` if `<= 0`).

---

## 5. Verification & Remaining Frontier

- `tests/test_r18_diagnostic_quality.py`: added `test_v8_cardiac_flags_and_fft_bit7_fixture_invariants()`.
- No protected physiological algorithm or production decoder modified.
- **Note for future optional integration:** `inner[25]` bit 7 (`cardiacFlags & 0x80`) is a strong additive diagnostic candidate for flagging transient PPG HR↔RR divergence during stillness (not auto-gating without retained-history regression validation).
- **Remaining genuine unknowns (V9):**
  1. `inner[25]` bit 0 source (`[r3+0xd78]`): exact physical trigger upstream of `0x0ac8c0`.
  2. `inner[26..27]` 15-minute ring (`0x0afa6c`, `0x384 = 900 s`) & `SLEEPFLAG` (`0x0afbbc`) vs STRAP sleep onset/termination.
  3. `R26` upper-nibble `[r1+0x21c..0x21f]` flags (`7.41%` morph pass when nonzero, `n = 27`).
  4. `50.44.1.0` firmware binary remains **BLOCKED** (absent locally).
