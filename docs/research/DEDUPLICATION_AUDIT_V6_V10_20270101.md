# V6–V10 Deduplication Audit Against Complete STRAP History (`origin/main`)

Date: 2027-01-01 · Base: PR #784 (`a7a5e4c4c2e24c5330edbb9e03e2ea614b0bf75d`) · Audited against: `origin/main` (`7dc91a3073c1dc44353881063eb71338ec3149b2`), `docs/research/`, `whoop/`, `ios/`, `tests/`, and open RE PRs `#720`/`#721`.

This audit strictly separates **previously known** findings from **genuinely new** evidence and capabilities across PRs `#779`–`#784`. Earlier PR write-ups inadvertently re-derived several firmware routines without citing the exact prior files on `origin/main`; this document corrects that record explicitly.

---

## Master Deduplication Ledger (`#779`–`#784`)

| PR | Item | Classification | Closest Prior Reference on `origin/main` | Exactly What Is Genuinely New |
| --- | --- | --- | --- | --- |
| `#779` | `NativeSensorSnapshot.stepCadenceSPM` `12,000 / raw` conversion | **VALID BUG FIX** | `docs/research/WHOOP_FIRMWARE_GAIT_AND_CADENCE_UNITS_20261215.md` (PR #641 identified bug; left code unfixed) | Fixes production conversion bug in `NativeSensorSnapshot.swift`, preserves `stepCadenceRaw`, fixes `HealthView.swift` label, updates XCTest |
| `#780` (V6) | `STRAP_FIT_DETECTOR` (`0x661dc`, `0.55`, `0.40`, `(42, 90)`, 60-entry ring, 18 features) | **`ALREADY_KNOWN`** | `docs/research/WHOOP_WAD_FIT_TREE_ENSEMBLE_V106_V110_20261215.md:39-41`, `ACTIVITY_STATIONARY_TRAJECTORY_V165_V170_20261215.md:26`, `whoop/v18_spectral_fit_evidence.py` | Only new: `2,503,129/2,503,129` live `50.44.1.0` exact parity, `sq`-stratified reliability + confounder disclosure, full 2.5M-row `inner[25]` 8-bit census, and Swift `strapFitState2Flag` parity (Python already had it) |
| `#781` (V7) | `R26 channel_state` packing (`0x58038` / `0x0a1038`) | **`ALREADY_KNOWN`** | `docs/research/FIRMWARE_NATIVE_INTEGRATION_20261213.md:86` (exact same bitfield) | Only new: live exact-second `R26[73] == inner[25]&1` proof (`34,580/34,581`), `motion<=0.03f && b73==0` → `20,478/20,478` `morphology_pass == 1`, `bits 12..15` collapse (`2/27 = 7.41%`), `subsecQ15` `705` drift count |
| `#782` (V8) | `SLEEPFLAG` (`0x66bbc` → `inner[27]` bits `5..6`) & `inner[29]` (`0x64514` `[30..210]` clamp) | **`ALREADY_KNOWN`** | `docs/research/FIRMWARE_R18_SLEEPFLAG_AND_STATUS_SOURCE_20261215.md:26,30-31` | — (re-derived; should not be counted as new) |
| `#782` (V8) | `inner[24]` bits `0,1,2,3,4,6,7` & `inner[25]` bits `0,4,5,6,7` (`0x638c0..0x639e6`, GCC pipelined `vcmpe`/`vmrs`, bit 7 `\|HR − FFT_2048_peak × 0.732421875\| > 10.0 bpm`) + `n = 64,491` forensic | **`GENUINELY_NEW`** | Closest prior: `whoop/research_firmware_motion_contract.py:40,312` (knew 2048-pt 25 Hz bin width for `inner[97]`, NOT `inner[24..25]` bit writers or bit 7 threshold) | Complete bit-level writer formulas for `inner[24..25]` (zero hits for `0x639c4`/`0x639dc` on `origin/main` or `#720`/`#721`) + empirical resolution of bit 7 stillness divergence (`5.16×` error vs control, `4.22×` RR CV p75) |
| `#783` (V9) | `0x66910` `inner[27]` 4-bit nibble stream, bit 31 start marker, `460 s` (`0x1cc`) reset, 75-sample diff buffer | **`ALREADY_KNOWN`** | `docs/research/FIRMWARE_V18_CARDIAC_SIDEBAND_20261213.md:10-13`, `R18_SIDEBAND_CONTIGUOUS_REPLAY_20261213.md:7` | Only new: `313,852/313,852` live `SLEEPFLAG == sleepState` parity and `inner[30..31]` always `0` |
| `#783` (V9) | **`inner[26]` 5-byte-stride top-3 FFT spectral-peak burst stream** (`peak1_bpm, peak2_bpm, peak3_bpm, 255+12*ln(p1), 255+12*ln(p2)`) + 684 live `50.44.1.0` bursts lag-5 proof | **`GENUINELY_NEW`** | `R18_SIDEBAND_CONTIGUOUS_REPLAY_20261213.md:7` explicitly noted: *"Mode-dependent byte-26 overwrite remains separate. No byte-26 stream reconstructed."* | First full decoding + live 684-burst reconstruction proof (lag-5 MAE `15.35` / med `2.0` vs lags `1..4, 6..9` `74.70–85.75` / med `67.0–79.0`) |
| `#784` (V10) | `0x62ab8` (`0x0abab8`) `inner[25]` bit 6 (`>5` FFT peaks above `0x3ea1e89b = -10.0 dB`), `414,659 s` `Type-40` validation of `inner[25]` bits `0,4,5,6,7`, `whoop/accuracy/spectral_burst.py` + Swift parity | **`GENUINELY_NEW`** | Zero hits for `0x62ab8` / `0x3ea1e89b` / `parse_spectral_bursts` / `Type-40` bit-by-bit validation on `origin/main` or `#720`/`#721` | New firmware closure for `inner[25]` bit 6, large-scale `Type-40` cross-stream risk table (`bit 5` OFF `3.49%` vs ON `32.75%`, `9.38×`), reusable non-gating Python burst decoder & Swift parity |

---

## Net Summary: Truly New Capabilities Ready for Use
1. **Production bug fix (independent PR `#779`):** `NativeSensorSnapshot.stepCadenceSPM` `12,000 / raw` conversion.
2. **Genuinely new firmware & telemetry discoveries (`#782`–`#784`):**
   - Exact `inner[24..25]` bit-level writer map (`0x638c0..0x639e6` + `0x62ab8`), especially `inner[25]` bits `4, 5, 6, 7`.
   - First reconstruction of the `inner[26]` 5-byte-stride top-3 2048-pt FFT spectral-peak stream (`684` live bursts).
   - `414,659`-second independent `Type-40` cross-stream validation of `inner[25]` bits `0, 4, 5, 6, 7`.
   - Non-gating `whoop/accuracy/spectral_burst.py` + Swift diagnostic parity in `V18Record.swift`.
3. **Retracted novelty claims (credited to prior `origin/main` docs):** `STRAP_FIT_DETECTOR` (`0x661dc`), `R26 channel_state` (`0x58038`), `SLEEPFLAG` (`0x66bbc`), `inner[29]` clamp (`0x64514`), and `0x66910` `inner[27]` nibble/460-s framing were already documented prior to V6–V10.
