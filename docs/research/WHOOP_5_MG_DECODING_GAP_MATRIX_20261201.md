# WHOOP 5 / MG Decoding Gap Matrix (Research-Only, 2026-12-01)

Issue #417. Discovery-only audit. No protected algorithms modified. No production changes.

## Status legend
- **decoded**: offset/units verified by captures/tests
- **partial**: some fields verified, others unknown
- **hypothesized**: plausible, unverified
- **not available on this hardware**: confirmed absent
- **unverified**: no independent proof

## Current STRAP decoder inventory (verified paths)
| Feature | Code path | Status | Notes |
|---|---|---|---|
| V18/R24 live HR/RR | `whoop/` BLE parsers + tests | decoded | V18/R24 HR/RR intervals verified in captures |
| V21 100Hz IMU | V21 decoder | decoded | 100Hz accel/gyro verified |
| V22/V26 optical reconstruction | optical parsers | partial | pulse waveform verified; morphology/quality partial |
| R16 ECG | R16 parser | partial | calibration unverified |
| R17 native HRV candidate | R17 parser | unverified | units/semantics unverified |
| R22 v9 | R22 parser | partial | variants remain |
| Type 40/47/52 history | history decoders | partial | Type 51/52 IMU + Gen5 layouts unverified |
| Optical pulse/respiration | optical pipeline | partial | SpO2 ADC/LED channels partial |
| SpO2 | SpO2 module | partial | calibration/quality rejection unverified |
| Stress/sleep/recovery | stress/sleep/recovery modules | partial | thresholds unverified vs WHOOP |

## Gap Matrix
| Feature | Current path | External source (URL+rev/date) | Decoded offsets/units (if verified) | Sample/firmware | Confidence | Missing proof | Licensing | Proposed test |
|---|---|---|---|---|---|---|---|---|
| Type 51/52 IMU + Gen5 layout | `whoop/` history | OpenStrap/protocol (rev see docs/research/OPENSTRAP_CONSOLIDATED_ADOPTION_20261128.md) | not verified | none captured | low | raw captures of Type 51/52 frames | MIT/Apache (verify per repo) | offline frame CRC + golden decode test |
| V20 optical pulse | optical decoder | OpenStrap/edge | partial (pulse) | V22 verified only | medium | V20 captures | per repo license | fixture-based parser test |
| V22/R22 variants | R22 parser | community repos (whoop-ble-swift, zhoop) | partial | R22 v9 only | medium | additional variant captures | check licenses | variant dispatch tests |
| R17 native HRV units | R17 parser | NOOP/OpenStrap | unverified units | candidate only | low | unit-verified captures vs WHOOP export | per repo | paired HRV comparison test |
| R16 ECG calibration | R16 parser | academic ECG/PPG papers | partial | no calibration ref | low | reference ECG capture | N/A | calibration fixture test |
| Optical intensity/morphology/quality | optical pipeline | PPG papers | partial | none | low | labeled quality captures | N/A | quality-gate unit tests |
| Respiration from PPG | respiration module | respiration papers | hypothesized | none | low | reference RR comparison | N/A | offline replay test |
| SpO2 ADC/LED/calibration | SpO2 module | OpenStrap/NOOP | partial | none | low | calibrated captures | per repo | SpO2 fixture tests |
| Nighttime HRV/RHR window | HRV/RHR module | hrv-rhr-window-evidence doc | partial | retained captures | medium | paired official export | N/A | replay metric test |
| Motion/wrist-contact filtering | sensor pipeline | IMU papers | hypothesized | none | low | labeled motion captures | N/A | filter unit tests |
| Stage transitions / bathroom awakening continuity | sleep module | sleep forensics docs | partial | retained nights | medium | labeled nights | N/A | sleep replay tests |
| Stress 0.0 vs missing vs invalid | stress module | stress engine docs | partial | none | medium | labeled stress captures | N/A | confidence unit tests |
| Sleep staging validation | sleep module | sleep staging papers | partial | retained captures | medium | WHOOP official exports | N/A | parity test |
| Recovery/Healthspan/VO2max validation | recovery/healthspan | VO2/Healthspan paired benchmark doc | partial | paired protocol | medium | official exports | N/A | paired benchmark test |
| Local Research Bridge transport | PR #416 | PR #416 | scaffold only | n/a | high (scaffold) | pairing/security review | repo license | transport tests |

## Top-10 opportunities (ranked)
1. Complete Type 51/52 + Gen5 IMU/history decoding (high impact, medium risk, needs captures).
2. Verify R17 native HRV units/semantics vs official exports (high impact, high risk, needs paired data).
3. R16 ECG calibration + morphology quality (medium impact, medium risk).
4. SpO2 ADC/LED channel + calibration + quality rejection (high user benefit, high risk).
5. Respiration from PPG amplitude/baseline/freq modulation + RR fusion (high impact, medium risk).
6. Nighttime HRV/RHR reference window + motion/contact filtering (high impact, low risk).
7. Sleep staging + short awakening continuity (high impact, medium risk).
8. Stress confidence/missing vs invalid semantics (medium impact, low risk).
9. V20/V22 optical variant dispatch (medium impact, low risk).
10. Recovery/Healthspan/VO2max validation methods (documentation/test harness, low risk).

## Additional captures needed (two separate bands)
- Timestamps (UTC + device local), firmware versions, wrist side
- Official WHOOP app exports (sleep, recovery, HRV, RHR, strain, SpO2, stress, Healthspan/VO2max)
- STRAP archives: V18/RR/PPG/IMU raw, diagnostic archive, history frames Type 40/47/51/52
- Paired session metadata (activity, sleep windows)
- Official metrics not obtainable without user export: Recovery score, Healthspan, VO2max, stress timeline, sleep stages as scored by WHOOP, HRV/RHR official nightly values.

## Sources (pinned)
- docs/research/OPENSTRAP_CONSOLIDATED_ADOPTION_20261128.md
- docs/research/OPENSTRAP_NOOP_DECODER_PARITY_AUDIT.md
- docs/research/WHOOP_FINAL_REVERSE_ENGINEERING_GAP_AUDIT.md
- docs/research/STRAP_RESEARCH_ADOPTION_GAP_AUDIT.md
- docs/research/STRAP_PROTOCOL_FAMILIES_AUDIT_20261128.md
- docs/research/SPO2_OPENWHOOP_GAP_AUDIT.md
- docs/research/RESPIRATION_OXYGEN_EVIDENCE_20261127.md
- docs/research/WHOOP_5802_VERIFIED_GAPS.md
- PR #416 (Research Bridge scaffold)
- PR #414 (Gen5 frame CRC validation)
- Issue #417

## Stop rule
No independently verified new decoding found beyond existing documented partials. Unresolved hypotheses listed above require captures/exports. No fabricated packets or accuracy claims.
