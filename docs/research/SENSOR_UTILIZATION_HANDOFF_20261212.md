# STRAP maximum sensor utilization — durable handoff

Baseline: integrated draft #591, fea52064. This is a research tracker, not a release certification.
Goal: account for all received bytes; use every independently qualified meaningful field;
retain opaque bytes and padding without inventing physiological semantics. Keep algorithms
local and frozen unless a separately reviewed validation permits changes.

## Completed work to reuse, not repeat
- #590 archive integrity merged per prior verified handoff; preserve raw-before-ACK and replay.
- #591 integrates #572 motion, #573 optical, #574 ECG; V18 status words, V20 driven/dark
  qualification, V21 independent counts/clipping/configuration continuity, V26 acquisition
  identity, R16 ingress/persistence and R17 flatline rejection.
- #571 ac620661 preserves wire-error and partial-byte counters across route resets.
- Existing documents SENSOR_INTELLIGENCE_V2_20261212.md, SENSOR_INTELLIGENCE_V2_CROSS_REVISION_20261212.md,
  SENSOR_INTELLIGENCE_V2_MOTION_20261212.md, SENSOR_INTELLIGENCE_V2_ECG_20261212.md
  contain the bounded evidence and rejected hypotheses. Do not reinterpret it as full calibration.

## V18 inner-relative byte accountability at fea52064
Source: ios/Strap/Protocol/V18Record.swift and whoop/records.py.
The following classification is a source audit, not proof of physical semantics.
| Inclusive offsets | Current Swift representation |
|---|---|
| 0–12 | type, revision, flags, index, time and subsecond |
| 13 | no explicit V18 decoded field identified |
| 14–23 | HR, RR count and declared interval slots; padding validated |
| 24–32 | cardiac/quality fields and raw auxiliary bytes |
| 33–48 | dynamic acceleration and gravity axes |
| 49–51 | steps and cadence |
| 52 | no explicit V18 decoded field identified |
| 53–56 | alternate counter, activity class and override |
| 57–60 | no explicit V18 decoded field identified |
| 61–66 | temperature fields |
| 67–74 | optical status words, band state, oxygen candidate |
| 75–96 | no explicit V18 decoded field identified |
| 97–101 | auxiliary diagnostics and optical pSNR bytes |
| 102–104 | no explicit V18 decoded field identified |
| 105–108 | log variance |
| 109–111 | no explicit V18 decoded field identified |

These groups cover exactly 112 bytes. 34 bytes have no explicit decoded field in this
Swift source audit (13,52,57–60,75–96,102–104,109–111); this does not establish that they
are lost from raw storage, unused elsewhere, or physically meaningful. Audit Python,
archive persistence and IPA evidence before classifying them further. Decoded fields
may also contain unqualified bits; do not equate coverage with utilization.

## Pending gates and research
- P0: #591 exact-head Python, iOS, visual and algorithm freeze checks; paired replay.
- P0: #571 V18 low13 word at 26, bit15, offsets 24/32/97, optical status semantics,
  step-source transitions, and above unmapped ranges. Keep contradictory hypotheses visible.
- P0: V20/V26 channel identity, wavelength and scaling; same-device qualified optical windows;
  independent SpO2/respiration validation, no uncalibrated ratio promoted.
- P0: BLE independently reproduce verified client behavior: HELLO, subscriptions,
  routing, reconnect, historical/live acquisition, durable persistence before trim,
  sequence and recovery. No executable transplant or speculative firmware command.
- P1: V21 physical range/bias and controlled gravity/rotation; R16/R17 timing, voltage,
  lead quality and completed reference ECG; Type51/52 physical captures.
- P1: #575 R22 acquisition remains separate owner-run opt-in with restoration safeguards;
  no physical R22 observed, no production setting changes.
- P2: unsupported R9/10/11/12/19/24/25/28; require real frames or reliable parser evidence.
  Do not confuse Gen4 revisions with Gen5.

## Owner PC evidence inventory (verified bridge listing in prior turn)
- live-optical-r20_20261211_232605.log (886825 bytes)
- firmware-imu-research.log (573199 bytes)
- missing-ecg-r16-r17_20261211_235120.log (212071 bytes)
- STRAP-diagnostics-6A13A522-505D-4CE3-A315-18B4A51DCFCB.zip (455117535 bytes)
- STRAP-diagnostics-7284D758-DE44-40BE-ABAA-C64B63B01685.zip (414368836 bytes)
- WHOOP_5.83.0_decrypted.ipa, build 805928; Ghidra 12.2 hash-verified read-only
  ARM64 project, 210741 functions; reuse rather than reanalyze.
- PC working branch previously feat/whoop-583-ble-az-parity; do not edit it for #591.
- Public references: NOOP canonical protocol, OpenStrap, wearable5.0, whoop5-protocol,
  OpenWHOOP, whoop-rs; use independent evidence and distinguish forks.
- Ask owner only for specific controlled physical capture when existing evidence is insufficient.

No raw personal samples, executable or credentials committed. No claim of new byte
semantics, physical calibration, native tests or completed BLE parity from this tracker.
