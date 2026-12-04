# R17 ("Labrador") ECG Decoder Parity Validation — 2026-12-01

## 1. Upstream Reference Pins

- **STRAP `main` (`ribhupanwar/whoop-mg-client` @ `2ccecc14`):**
  - `ios/Strap/Protocol/MGEcgPacket.swift` (`MGEcgPacket`, `NativeECGStatus`, `MGRawECGPacket`)
  - `ios/Strap/Protocol/R17EcgDiagnostics.swift` (`R17VariabilityCandidate`, `variabilityCandidate(window:scale:)`)
  - `ios/Strap/Protocol/Gen5Frame.swift` (`Gen5Frame.parse`, `FrameReassembler`)
  - `whoop/framing.py`, `whoop/research_r17_ecg.py`
- **NOOP v12+ (`ryanbr/noop`):**
  - `0bec5566c0e1370fc0ea6d03a3e0eab30753a038` (2026-09-29, landed in `v12.0.0` @ `7acce06c3d22cb5dfe959f2c4a43902471d21332`): `ecg: correct the MG Labrador R17 layout, wrist values and START list` — introduced `LabradorR17`, `Whoop5Ecg.parseR17(inner:allowStored:)`, `Whoop5Ecg.r17FromFrame(_:allowStored:)`, shifted status parsing by +6 bytes to `inner[13..25]`, and aligned `rawWaveformStart = 34 = rawTypeOffset(8) + r17SampleStart(26)`.
  - `825db22b07f969fc89b908f2c1ca189f1b1ebad3` (2026-10-24, v12.1.0 staging): `fix(ecg): stop decoding the record's alignment word as a 101st sample` — pinned `samplesPerRawRecord = 100` and `rawWaveformEnd = 234` (excluding bytes `234..235` / `inner[226..227]`).
  - `fc1df821f3826c73080ed78530635cee9e3aedaf` (2026-10-24, v12.1.0 staging): `feat(ecg): decode the flash-banked R16 raw ECG record`.
  - `2a1de7609843b095505274ad6fc811757210be80` (2026-10-25, `main` HEAD; `testing-latest` pre-release `b450dfb93c43740eda71f5d86f83e9142db454bb`).
  - Also `8aa8cab5b5b97e5e25c5b30aa109ce3848846dce` (`docs/PROTOCOL_ECG.md`).
- **OpenStrap Protocol (`OpenStrap/protocol`):**
  - `cebbc68902f82639a903011bffbafcb7f1fac73e` / `dc699ce491c5eec4c924fafe8e29c637ea758b5a` (`lib/src/labrador.dart`, `LabradorR17`).

## 2. Independent Python Implementation

Added research-only module `whoop/research_r17_parity.py` and test suite `tests/test_r17_parity_suite.py`:

- Full Gen5 ("puffin") framing verification (`crc16_modbus` over `[0:6]`, `crc32_ieee` over 4-byte padded inner, exact length check `8 + declared_len`, `IndependentGen5Reassembler` resilient to `0xAA` inside waveforms).
- Independent R17 inner decoder (`decode_r17_inner`, `decode_r17_frame`) implementing NOOP v12+ / OpenStrap semantics (`allow_stored=False` default, full `inner[0..25]` header, `count <= 100`, signed `int16` LE samples at `inner[26 : 26 + 2*count]`, byte-exact `tail`, `0xFFFF` variability sentinel, bit-level `inner[14]` S2 state flags and `inner[18]` unreadable-reason mask).
- Faithful behavioral mirror of STRAP's Swift `Gen5Frame.parse` + `MGEcgPacket.decodeVerifiedInner` + `R17EcgDiagnostics` for cross-decoder differential checks on hosts without a Swift toolchain.

## 3. Verified Discrepancies (Byte Offsets, Evidence, Reproducible Probes)

Run `python -m whoop.research_r17_parity --repro-discrepancies` (exits `1`) or inspect `VerifiedDiscrepancyRegressionTests` in `tests/test_r17_parity_suite.py`:

| ID | Byte Offset(s) | STRAP Behavior | NOOP v12+ / OpenStrap Behavior | Evidence |
|---|---|---|---|---|
| `D1_ALIGNMENT_BYTES_REJECTED` | `inner[226:228]` (`frame[234:236]`) | Rejects entire packet (`nil`) if either byte is non-zero | Decodes `sampleCount` samples and preserves bytes `[26+2*count:]` in `tail` | `MGEcgPacket.swift:22` vs `Whoop5Ecg.swift:682-689` & `labrador.dart:180-206` |
| `D2_FIXED_228_LENGTH_REJECTS_VALID_SHORT_OR_LONG` | `inner.count != 228` | Rejects valid shorter (`26..227`) or extended (`>228`) R17 inner payloads | Accepts any `inner.count >= 26 + 2 * count` (`count <= 100`) | `MGEcgPacket.swift:20` vs `Whoop5Ecg.swift:682-689` & `labrador_r17_test.dart:181-198` |
| `D3_STORED_TYPE47_WITHOUT_ALLOW_GATE` | `inner[0]` (`frame[8]`) | Unconditionally accepts `47` (`0x2F`) alongside `43` (`0x2B`) | Rejects `47` unless `allowStored: true` is explicitly passed | `MGEcgPacket.swift:21` vs `Whoop5Ecg.swift:681,684` & `labrador.dart:169,172` |
| `D4_DROPPED_HEADER_AND_TAIL_FIELDS` | `inner[2]`, `inner[3:7]`, `inner[7:11]`, `inner[11:13]`, `inner[23]`, `inner[26+2*count:]` | Drops `headerSecondary`, `sequence`, `strapSeconds`, `subseconds`, `reserved`, and `tail` | Retains all header fields, `reserved`, and byte-exact `tail` on `LabradorR17` | `MGEcgPacket.swift:5-64` vs `Whoop5Ecg.swift:251-277` |
| `D5_FRAMING_PY_ACCEPTS_REV2_AND_TRAILING_BYTES` | `frame[1]` and `frame[total:]` | `Gen5Frame.swift` rejects `frame[1] != 0x01`, `declared % 4 != 0`, and trailing bytes; `whoop/framing.py` accepts all three | `OpenStrap/framing.dart` flags `frame[1] != 1` via `frameRevOk`; NOOP `Framing.swift:258` rejects trailing bytes | `Gen5Frame.swift:54,65,70` vs `whoop/framing.py:76-87` |
| `D6_ROUNDING_HALF_TO_EVEN_VS_AWAY_FROM_ZERO` | `inner[21:23]` vs `variabilityCandidate` | Swift `Double.rounded()` rounds `.5` away from zero (`2.5 -> 3`); `whoop/research_r17_ecg.py` uses Python `round()` (`2.5 -> 2`) and hardcodes `window=30` | Upstream does not implement `variabilityCandidate` (treats unit as unresolved) | `R17EcgDiagnostics.swift:99` vs `research_r17_ecg.py:215` |

## 4. `inner[21:23]` Variability Investigation

- **Wire format:** `u16 LE` at `inner[21:23]` (`frame[29:31]`), with `0xFFFF` reserved as the unavailable sentinel (`None`/`nil`), distinct from `0`.
- **Empirical firmware timing (NOOP `Whoop5EcgProbe.swift:216-235`):** Across 21 observed MG runs (fw `50.39.1.0`/`50.41.1.0`), `inner[21:23]` frequently stayed `0xFFFF` through the terminal frame and populated 2–9 s (up to +120 s, or never in 5/16 runs) *after* the terminal verdict.
- **Scale & relationship to RR-derived RMSSD:**
  - `R17EcgDiagnostics.swift` / `whoop/research_r17_ecg.py` test `2.0 * RMS_successive_diff(last 30 ECG samples)` (0.30 s at 100 Hz).
  - Our synthetic QRS-train tests (`test_waveform_rms_diff_is_dimensionally_distinct_from_rr_rmssd`) prove that 100 Hz waveform successive difference has units of sample amplitude/step (scales 2x with QRS gain, >100 even at constant 800 ms RR where true RR RMSSD = 0 ms, and 0 on flat inter-beat baseline when RR RMSSD > 50 ms).
  - OpenStrap's static-analysis note ("twice RMS successive difference over 30 callback values") refers to strap-side callback values (~1 Hz / per-beat), not 30 raw 100 Hz ECG samples, and its physical unit/scale factor against RR-derived RMSSD remains **unresolved**.

## 5. Explicit Blockers (No Fabricated Data)

1. **Zero real WHOOP MG R17 / R16 captures in workspace or upstream:** Scanning all 497 `.jsonl` files in `research-inputs/diag_extracted` (575,551 frames: 487,040 V18, 16,429 V26) and all 776 `.jsonl` files in `research-inputs/diag_nov28` (775,385 V18, 26,034 V26) yielded **0** type-43 or rev-17/16 frames. Both NOOP (`Whoop5EcgTests.swift:6`) and OpenStrap (`labrador_r17_test.dart:2`) likewise contain synthetic fixtures only. Empirical scale calibration of `inner[21:23]` against paired RR RMSSD is therefore **blocked** until real MG R17 + paired RR captures are collected.
2. **No Swift/Xcode toolchain on Windows host:** Swift XCTests (`MGEcgPacketTests.swift`, `R17EcgDiagnosticsTests.swift`) could not be executed locally; Swift-side differential checks use a line-by-line Swift-spec mirror (`decode_strap_gen5_frame`, `decode_strap_mg_ecg_inner`, `strap_variability_candidate`).
