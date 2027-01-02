# STRAP Firmware Deep Research V7 — R26 `channel_state` Bitfield, `inner[25]` Bit 0 Link, R18 Tail & `subsecQ15`

Date: 2027-01-01 · Base: PR #780 (`a6d63fddac5c67fd771a4441ccfbea507fae2fce`) · Firmware reference: `maverick-50.41.1.0.bin` (SHA-256 `74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80`, rebase `0x49000`) · Telemetry checkpoint: `50.44.1.0` (no binary equivalence assumed).

All statistics are sanitized aggregates from authorized read-only local archive (`34,583` 76-byte R26 records; `34,581` exact-second R26↔R18 pairs). No raw rows, timestamps, or device IDs are committed.

---

## 1. Exact `R26` `channel_state` Bitfield (`0x0a1038`, offset `71..72`) — CONFIRMED

### Single Firmware Writer
- `0x0a2fac..0x0a2fcc` calls `0x0a1038(ch, state_ptr)` for channels `0, 1, 2` and writes `strh.w r0, [r5, #0x202 / #0x204 / #0x206]`.
- R26 ring writer `0x0b2454` copies `[r8+0x202]` (`uint16_le`) to slot offset `+0x828` (wire bytes **`71..72`**, matching existing `whoop/records.py:45` and `ios/Strap/Protocol/Gen5V26Record.swift:119`).
  - *Audit note:* An intermediate local scratch script briefly read offset `70` (which grabbed the MSB/exponent byte of the preceding `float32` at `67..70`, producing apparent `0x3b..0x41` exponents). Production Python and Swift decoders were already correct at offset `71`.

### Exact Bit Layout (`0x0a1038`, file `0x58038..0x580a4`)
| Bits | Firmware source | Archive distribution (`n = 34,583`) |
| --- | --- | --- |
| `0..1` | channel index (`0..2`) | `0` in all `34,583` rows |
| `2` | `ch == 2 ? ([0x10098d88] != 0) : 0` | `0` |
| `4..5` | `cfg[0x20] & 0x3` (`0x10098c48 + 0x28*ch`) | `0, 1, 2, 3` |
| `6..7` | `cfg[0x24] & 0x3` | `0, 1, 2, 3` |
| `8..11` | `cfg[0x1c] & 0xf` | `11`: `31,722` (`91.73%`), plus `5, 7, 8, 9, 10` |
| `12` | `[r1 + 0x21c]` | `0` in `99.92%` of rows |
| `13` | `[r1 + 0x21e]` | (with bits 12..15 nonzero: `n = 27`, |
| `14` | `[r1 + 0x21d]` | `morphology_pass = 2/27 = 7.41%`!) |
| `15` | `[r1 + 0x21f]` | |

---

## 2. Exact `R26` Byte `73` ↔ `R18 inner[25]` Bit `0` Link (`34,580 / 34,581`)

- Firmware `0x0a1a8a..0x0a1a96` extracts `ubfx r3, [r4+4], #8, #1` (**`inner[25]` bit 0**) and writes `[r4+0x208]`, copied by R26 writer `0x0b245c..0x0b2460` to **`R26` byte `73`**.
- **Exact-second live verification (`50.44.1.0`):** **`34,580 / 34,581` match (`99.9971%`)** — `(0,0)=26,954`, `(1,1)=7,626`, `(0,1)=1`.
- Combined with `V6` (`inner[25]` bit 0 has `temp_med = 33.59 °C`, `rr_cov = 26.91%`, `hr_rr_mae = 21.504 bpm` across 601k s), this definitively rules out "contact" as bit 0's meaning: **bit 0 is a PPG quality/gate flag that directly bypasses the R26 morphology check (`0x0b222e..0x0b2234`)**.

---

## 3. Exact `R26` `motion <= 0.03f` & `b73 == 0` Morphology Invariant (`34,583` rows)

R26 `bytes[67..70]` (`float32_le`, `[r8+0x18]`) is compared against `0.03f` (`0x3cf5c28f`) right before `b73 == 1` (`0x0b2216..0x0b2234`):

| `motion > 0.03f` | `b73` (`inner[25]&1`) | `morphology_pass == 1` | `morphology_pass == 0` |
| --- | --- | ---: | ---: |
| `False` | `0` | **`20,478`** | **`0`** |
| `False` | `1` | `291` | `2,093` |
| `True` | `0` | `521` | `5,957` |
| `True` | `1` | `315` | `4,928` |

When `motion <= 0.03f` **and** `inner[25] & 1 == 0`, **`morphology_pass == 1` holds in `20,478 / 20,478` (`100.000%`)** of retained R26 frames.

---

## 4. R18 Serializer Tail (`0x4f446..0x4f47c`) & `subsecQ15` Drift

- `inner[96]` (`outer[0x68]`) = `[r7+0x14]`; `inner[97]` (`outer[0x69]`) = `[r5+0x448]`.
- `inner[98..99]` (`outer[0x6a..0x6b]`) = `rev16([r5+0x44b])`; `inner[100..101]` (`outer[0x6c..0x6d]`) = `rev16([r5+0x449])` (byte-swapped halfwords).
- **`inner[102..104]` (`outer[0x6e..0x70]`) and `inner[109..111]` (`outer[0x75..0x77]`) are hardcoded `0`** (`r6 = 0`).
- **`subsecQ15` jumps (`400k s` tail):** `705` jumps occurred with `(didx == 1, didx < 0 = False, flag_chg = False)`, and `4` with `(False, False, False)`. Phase jumps reflect routine `recordIndex += 1` drift, not header-flag transitions or counter resets.

---

## 5. Verification & Next Frontier

- `tests/test_r18_diagnostic_quality.py`: added `test_v7_r26_channel_state_fixture_invariants()`.
- No production decoders or protected algorithms modified (`whoop/records.py` and `Gen5V26Record.swift` already use offset `71`).
- **Remaining V8 frontier:**
  1. Trace exact firmware writers for **`inner[25]` bit 7** (low-motion `0.0081 g`, `60.95%` RR cov, `+7.37 bpm` HR↔RR divergence paradox!).
  2. Trace exact firmware writers for **`inner[25]` bits 4–6** and **`inner[24]` bit 7**.
  3. Trace **`inner[26..27]` bit 15** (`63x` HR=0 rate) and **`R26` `[r1+0x21c..0x21f]`** upper-nibble collapse flags (`7.41%` morph pass).
