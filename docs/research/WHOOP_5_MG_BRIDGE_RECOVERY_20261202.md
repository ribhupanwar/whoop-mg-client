# WHOOP 5 / MG Native Sensor & BLE Bridge Recovery — Evidence Report

Status: research + instrumentation. No protected algorithm modified. No fabricated
measurements. No private captures committed. Generated 2026-12-02.

This report separates **verified facts** from **hypotheses** and from **blocked**
items, and records exactly what this change set delivers versus what still needs
real hardware.

## 1. Scope and guardrails

- Protected HRV, RHR, RR filtering, Recovery and historical step algorithms are
  untouched (see `docs/ALGORITHM_FREEZE.md`). `scripts/check_algorithm_freeze.py`
  and the algorithm-freeze CI job remain green.
- All new code is additive: a live packet decoder (`whoop/live.py`), a
  transport-agnostic bridge engine (`whoop/bridge.py`), a Bleak CLI (`bridge.py`),
  and opt-in raw capture in `session.py`.
- No WHOOP cloud credentials are used. No network endpoint is opened. Raw health
  bytes stay on the host that runs the bridge.

## 2. Packet / record coverage matrix (before -> after)

Legend: **D** decoded, **P** partial, **H** hypothesis, **N** not available on
this hardware, **U** unverified. "Live" = foreground while connected; "Hist" =
archived `0x2F` records.

| Packet / record | Type / version | Before | After | Code path | Evidence |
|---|---|---|---|---|---|
| Compact live HR + R-R | `0x28` (Type 40) | partial (HR only, in session.py) | **D** HR + up to 4 R-R, off-wrist flag | `whoop/live.py:decode_type40` | synthetic + documented offsets |
| Live IMU + HR (R10) | `0x2B` rec `0x0A` (Type 43) | none | **D** accel+gyro+HR+motion | `whoop/live.py:decode_r10` | synthetic + documented offsets |
| Live raw 2-ch (R11) | `0x2B` rec `0x0B` | none | **D** raw int32 (meaning unconfirmed) | `whoop/live.py:decode_r11` | synthetic; meaning **U** |
| Live IMU stream | `0x33` (Type 51) | none | **D** 10-sample accel | `whoop/live.py:decode_imu_stream` | synthetic + documented offsets |
| Historical IMU stream | `0x34` (Type 52) | none | **D** 10-sample accel | `whoop/live.py:decode_imu_stream` | synthetic + documented offsets |
| Count-dependent IMU | rev 51/52 | WIP (untracked) | **D** paired accel+gyro | `whoop/type51_52.py` | synthetic |
| V18 1 Hz summary | hist v18 | **D** | **D** (unchanged) | `whoop/records.py` | real captures (retained) |
| V20 optical | hist v20 | **D** | **D** (unchanged) | `whoop/records.py` | partial |
| V21 six-axis IMU | hist v21 | **D** | **D** (unchanged) | `whoop/records.py` | shape-verified, no capture |
| V22 research | hist v22 | **P** | **P** (unchanged) | `whoop/records.py` | tag dispatch only |
| V26 optical | hist v26 | **D** | **D** (unchanged) | `whoop/records.py` | real captures (retained) |
| R16 ECG | stored | **P** | **P** | research module | calibration **U** |
| R17 ECG/HRV | `0x2B`/`0x2F` rev 17 | **P** | **P** | `whoop/research_r17_*` | units **U** |

Key distinction enforced in code and tests: a command opcode of decimal 51 /
`0x51` is **not** packet Type 51 (`0x33`). `whoop/live.py` dispatches on the
inner packet type byte, never on a command opcode.

## 3. Root-cause analysis of the missing streams

The diagnostic archive reportedly contains V18 ~1,009,509 and V26 ~33,602
historical records but zero V20/V21/V22, one Type 43 live frame and zero
Type 51/52 frames. Independently verifiable causes from the code path:

1. **V20/V21/V22 zero historical records — capture/operating-mode, not decoder.**
   These records are only emitted by the band under specific sensor modes. The
   current session (`session.py`) only issues `GET_DATA_RANGE` +
   `SEND_HISTORICAL_DATA` and never enables raw/IMU streaming modes, so the band
   has no reason to produce V20/V21/V22 in a default drain. The decoders exist and
   are shape-gated; absence is upstream of decoding. **Resolution:** the new
   opt-in raw-capture path + bridge capture the bytes needed to confirm; the
   activation command sequence is the remaining hardware-verified step.

2. **Type 43 (0x2B R10) one live frame — subscription/realtime mode.** Live R10
   only arrives when the realtime raw stream is active. A default history drain
   does not enable it. **Resolution:** bridge + `--realtime`/raw capture
   instrument this; full activation sequence needs hardware confirmation.

3. **Type 51/52 (0x33/0x34) zero frames — mode not enabled.** These IMU-stream
   frames require the IMU stream to be turned on. No code path currently sends
   that activation command, so zero is expected. **Resolution:** capture
   instrumentation delivered; activation opcode is **blocked on hardware**.

4. **No evidence of capture filtering dropping these.** The reassembler is
   length-driven and does not filter by type; `whoop/bridge.py` records
   `bad_frames`/`dropped_bytes` per characteristic. If frames were arriving and
   being dropped, the summary would show it. So the most likely cause is the band
   not emitting them in the current operating mode, not a decoder/filter bug.

**Unresolved / blocked:** the exact raw-data activation command sequence
(`START_RAW_DATA`, `TOGGLE_IMU_MODE`, payload selectors, ACK handling, shutdown)
is not verified against this hardware in this workspace. Sending unverified
commands is explicitly avoided. The bridge provides the capture path to obtain
the evidence needed to verify it.

## 4. What this change set delivers

- `whoop/live.py` — clean-room live decoders for Type 40/43/51/52 with fail-closed
  behavior (implausible counts, truncation, out-of-range R-R, wrong packet type).
- `whoop/bridge.py` — transport-agnostic capture engine: raw-before-decode,
  monotonic + wall timestamps, per-characteristic CRC/framing/loss stats, local
  decode of verified layouts, JSONL + summary, bounded duration, clean disconnect.
- `bridge.py` — Windows Bleak CLI (discover/connect/subscribe/capture/export).
- `session.py --raw` — opt-in raw notification capture preserving original bytes.
- `whoop/type51_52.py` + tests — count-dependent IMU (rev 51/52) decoder.
- Tests: `tests/test_live.py`, `tests/test_bridge.py`, `TestType5152` in
  `tests/test_records.py`.

## 5. Evidence classification

- **Verified by replay/synthetic:** all live decoders (Type 40/43/51/52), bridge
  capture path, CRC-failure tracking, raw-byte preservation, clean disconnect.
- **Verified on real hardware (retained, not re-captured here):** V18, V26.
- **Synthetic-only:** R11 channel meaning (raw only), V21 (shape only).
- **Hypothesis:** V20/V21/V22 production trigger modes; R17 variability unit.
- **Blocked by missing capture:** raw-data activation sequence; Type 51/52 live
  emission; R16 calibration; SpO2 calibration; paired WHOOP exports for
  HRV/RHR/RR/SpO2/stress/stage accuracy.

## 6. Reproduce

```
python -m unittest discover -s tests -t .        # full protocol suite (CI job)
python -m unittest tests.test_live tests.test_bridge -v
python bridge.py --seconds 30 --out capture.jsonl --raw   # needs a real band
```

## 7. Hardware captures still needed

- Two separate bands, timestamps (UTC + local), firmware versions, wrist side.
- Official WHOOP app exports (sleep, recovery, HRV, RHR, strain, SpO2, stress,
  Healthspan/VO2max) for paired accuracy.
- Raw diagnostic archives including Type 40/43/51/52 and V20/V21/V22 while the
  raw/IMU modes are enabled, to verify the activation sequence and layouts.