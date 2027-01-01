# Sensor Intelligence V2 — December 12, 2026

## Scope and continuity

Continue existing optical integration PR #573, not a replacement decoder,
legacy backfill or new production scoring formula. Prior validated recovery
and backup evidence remains in #556/#563/#564/#589/#590 and the existing
research documents. No physiological algorithm is imported from a third
party, no private health samples or decrypted executable are committed,
and no device command, firmware write or history trim is performed.

## Public reverse-engineering cross-checks

Consulted the current public references, not every repository or page on
the internet. Forks are not independent evidence simply because they have
different repository names. Read protocol facts and independently implement;
respect the source licenses.

| Reference | Useful finding and disposition |
|---|---|
| [NOOP canonical sensors](https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md) | R26 acquisition counter at wire 21 (inner 13) and status at wire 79 (inner 71); no wavelength mapping. R22 v9 channel 0 current / 1..5 retained; replay age not established. Type51/52 count offsets wire 24/26, samples 28; no hardware confirmation. |
| [wearable5.0 findings](https://github.com/LeonardSEO/wearable5.0/blob/main/FINDINGS.md) | Updated paired-night results and RR-unit analysis. Its wrist-motion, oxygen and score results are scoped to its own reference cohorts, not our band calibration. R20 performance failed on a second awake session. |
| [OpenStrap protocol and analytics](https://github.com/OpenStrap) | Multi-generation decoders, on-device analytics and confidence policy. Do not confuse Gen4 v24 with Gen5 R24. STRAP already has independent R18/R20/R21/R22/R26 decode paths. |
| [goose/NOOP wire provenance](https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md) | Gen5 CRC16+CRC32 and history framing corroboration; already implemented. |
| [whoop5-protocol](https://github.com/Rudra5417/whoop5-protocol) | Independent live/HELLO fixtures on 50.42.1.0, limited historical decoding. Its optional quaternion hypothesis is not evidence against STRAP's dynamic acceleration and three gravity components. |
| [whoop-ble-swift public documentation fork](https://github.com/jaredwerba/Asherlc__whoop-ble-swift/blob/main/Documentation/WHOOP-BLE-Protocol.md) | Additional protocol comparison; verify generation/service identity against local capture, do not inherit conflicting family names. |
| [TROOP](https://github.com/TrapstarKS/troop) | NOOP-derived UI and local storage; no new independent physical sensor or real firmware-update validation established by its README. |

Current NOOP specifies R18 frame 36 bits 4/5 separately for alternate
source and hold; inner 28 accessors already exist. The alternate counter
and override accessors already exist at inner 53–54/56; do not rewrite
step accumulation without continuity evidence. R22 queued-optical
`isRetainedChannel` already exists. Raw status/metadata preservation is
not physical calibration. Do not repeat those decoder additions.

## New retained-capture and binary checks

- Read-only existing Ghidra 12.2 project for WHOOP 5.83.0 build 805928,
  verified reuse of the owner-supplied ARM64 image. The alleged Type51/52
  parser address 0x10192ede4 has one imported data reference from
  0x10d2aecec and no returned direct-call reference. This does not prove
  the association or either proposed count layout. Existing R11 channel
  helper 0x101947ec8 has a direct call from FUN_101853278 at 0x1018532d8.
  No newly proven R19/R24/R25/R28 or Type51/52 schema.
- Private Dec 12 archive, one Dec 7 capture, bounded byte window at
  753664 of length 98304. Reassembled raw notifications by characteristic;
  independent header CRC16 and payload CRC32, exclude incomplete text
  edges and explicit frame mirrors. 159 valid frames, 0 CRC/reassembly
  errors, 54 R26 occurrences / 40 exact distinct R26 payloads. All 39
  consecutive unique transitions have matching +1 second, +1 index,
  subsecond, raw inner 13–14 counter and inner 71–72 state. 7 records
  have morphology byte 1; 33 have 0. This is one uninterrupted acquisition,
  not evidence of all counter transitions or of physiological accuracy.
- Existing post-firmware-research.log, full 92187-byte capture, explicit
  firmware 50.44.1.0. 133 CRC-valid frames, no CRC failures or residual;
  60 consecutive Type40 seconds, 46 distinct historical V18 records.
  57 positive declared Type40 R-R words; median HR*rawRR/60000 = 1.00557.
  Mean absolute instantaneous HR vs 60000/rawRR error 2.690 bpm versus
  3.207 bpm under a 1000/1024 conversion. HR shares the sensor and is not
  independent beat timing, but this supports keeping the native Type40
  millisecond path. No SIG 0x2A37 notifications in this capture.
- wearable5.0 section 8 reports matched raw R18/0x2A37 words and complete
  beat-duration windows consistent with milliseconds on its captured
  WHOOP 5/MG. This conflicts with generic Bluetooth HRS units (1/1024 s).
  STRAP currently uses native milliseconds for proprietary paths and the
  standard unit for HRS. Test same-device raw beat identity and elapsed
  duration, firmware stratified; never switch the generic HRS decoder
  or backfill existing beats on another project's claim alone.

## Implemented in this draft

1. V26 pulse and respiratory windows now require matching raw acquisition
   counter and channel-state word in addition to existing time/index/rate/
   quality gates. Counter wrap breaks the window; zero is valid. Python
   pulse reference mirrors Swift. No new measured HR or R-R source.
2. Derived optical respiratory burst recipe advances to 4 (recipe 3 in
   this draft excluded ambient V20 channels). Preserve raw archive and
   reconstruct only derived evidence under the existing versioned path.
3. V20 clean driven configuration count excludes ambient blocks and
   unused source selectors. Does not establish distinct wavelengths.
4. Feature provider checks retained V20 records (raw body + header) and
   complete decoded V26 records, rather than a few aggregate statistics,
   before treating overlapping seconds as duplicate evidence. V26 decoded
   equality is not a byte-exact comparison of normalized raw representations.
   Different decoded records are quarantined from optical burst replay.
5. Oxygen assessment requires quiet contact and multiple qualified
   illuminated configurations in the same second. Missing/invalid motion
   and dark-only records do not qualify. Existing quality-gated V18 band
   estimate remains separately labelled. No oxygen calibration or score
   coefficient is changed.

Deterministic regression cases cover wrap, channel state changes, same-summary
waveform conflicts, exact repeats, ambient-only data and disjoint quiet /
multi-configuration observations. Native and exact-head CI, paired replay,
memory/time measurements and physical reference validation remain required.

## Scientific validation and next engineering decisions

- [Charlton et al., ECG/PPG breathing review](https://pubmed.ncbi.nlm.nih.gov/29990026/)
  and [Birrenkott et al., respiratory spectral fusion](https://pmc.ncbi.nlm.nih.gov/articles/PMC6051482/):
  compare STRAP's V18 RSA and V20/V26 modulation on identical windows.
  Do not automatically blend disagreeing estimates. Validate held-out
  references using [BIDMC](https://physionet.org/content/bidmc/1.0.0/)
  and an independent respiratory reference on the actual band.
- [PPG-DaLiA](https://archive.ics.uci.edu/dataset/495/ppg-dalia): independent
  ECG HR and wrist motion benchmark. Compare coverage, MAE, bias and
  motion-stratified errors before widening optical pulse acceptance;
  these are different devices/sample rates, not a WHOOP calibration set.
- [PPG + acceleration sleep staging versus PSG](https://pubmed.ncbi.nlm.nih.gov/37338335/):
  validate awake/REM/light/deep separately and report epoch agreement,
  wake specificity and duration errors. Do not identify sleep stages
  with R18 motion/rest flags.
- [WHOOP 5 hardware teardown](https://electronics360.globalspec.com/article/23159/techinsights-teardown-whoop-5-0):
  identifies TDK-InvenSense six-axis IMU and Analog Devices optical/ECG AFE
  vendors. Does not establish the exact part, range-enum mapping or LED
  channel calibration for this MG. Verify component identifiers and
  controlled gravity/rotation evidence before changing the existing scales.
- R18 low13 of word 26, byte24/32/97, step-source transitions and
  optical baseline/status semantics remain the targeted unknowns.
  V21 range and bias evidence stays on #572; R16 ingress #574; controlled
  R22 acquisition #575. R22 retained channels must not be treated as fresh
  observations. Keep unobserved layouts opaque until capture and source
  identity qualify them. Do not repeat complete packet census or solved
  legacy recovery as though these were new tasks.

Release gate: independent same-device evidence, source-aware alignment,
quality/coverage denominators, before/after held-out replay, native tests,
algorithm freeze and an explicit versioned promotion. Current draft
only improves optical evidence eligibility and diagnostics. No clinical
accuracy, battery or throughput improvement is claimed.

## Acquisition configuration identity follow-up

The current NOOP PROTOCOL_SENSORS.md associates bit 0 of the fourth R20
block's leading marker with alternate routing. All 90 previously verified
live R20 frames on 50.44.1.0 had zero block flags, AFE 4, collection 0.
Thus this is reference-backed metadata handling, not a locally observed
fallback transition or a verified physical channel mapping.

The existing R20 decoder already preserves AFE ID, collection configuration
and full per-block flags. Both research pulse and respiratory candidate
builders now include those raw fields in per-slot acquisition identity,
alongside emitter selectors/drives, detector selector, range and offset.
A changed slot cannot rejoin an in-flight window even if its samples are
numerically continuous. Other unchanged slots remain eligible under the
existing agreement rules. Stable nonzero flags do not by themselves reject
a block. The fourth-block bit accessor remains explicitly raw. The derived
respiratory cache recipe advances from 4 to 5. Constructed negative and
positive fixtures cover AFE, collection, known marker-bit and unknown
flag-bit changes. No new producer settings, wavelength mapping, physiological
formula or hardware calibration. Native CI and paired replay are required.

Reference: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
