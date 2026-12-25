# R20 optical shape and observational provenance (shadow-only)

## Evidence and nonclaims

- Authorized WHOOP iOS 5.84.0 build 817582, IPA SHA-256
  `7384d1d0d72c641dfd4dde4d4d6330a7d883fd4f8e96364a37c2893228f11151`.
  Main binary reflection descriptors at file offsets `0xaf37458` (R20 packet),
  `0xaf37474` (block, emitter source/drive and photodiode selector/range/offset),
  and `0xaf374ac` (R20 parsing errors including nonzero/excess padding).
  These names do not establish the vendor's exact implementation, physical
  wavelength identity or accepted future protocols.
- Existing `V20_METADATA_ALIGNMENT_20261210.md` independently reports 21,442
  CRC-verified R20 frames, 20,789 unique inner payloads, all 25 Hz, AFE/config
  4/0 and all trailing byte at inner[2127] zero. The previous implementation
  intentionally retains padding and flags; do not undo raw preservation.
  This is cited retained evidence, not a new re-execution of personal captures.
- Baseline synthetic witness at `d32283104a2afe3cc273e3844c0543311fa85680`:
  actual Python live/history R20 decoders retain nonzero padding values 1 and
  255, yet the quality aggregate has 100 declared / 100 valid samples and zero
  rail/flatline counts, identical to pad 0. The structural per-frame gate in
  `PhysiologicalFeatureProvider.swift` around lines 1916–1936 and research
  producers in `Gen5V20Record.swift` do not check this byte. A shape match is
  not proof of CRC, capture provenance, peer identity or physiological validity;
  unfamiliar tails remain unverified, not automatically declared corrupt.
- Existing `Gen5V20V22Tests.swift` opticalFixture and two-block pulse tests
  generate equal drive/source, detector settings and waveforms in two populated
  blocks and assert two agreeing blocks/four slots. Different block/slot IDs
  may represent physically separate acquisition phases; exact observations
  alone cannot determine independence. The new signature count is diagnostic,
  not a vote-weighting rule or proof of an independent path.

## Candidate

Adds bounded `V20ShadowQuality` in Swift and Python. It reproduces the existing
per-frame clean 25 Hz driven-slot/aggregate quality predicate (including the
0.9 valid-sample threshold) and reports separate **observed-zero-tail compatible
shadow structural eligibility**. Unverified nonzero tails still retain every
raw sample and the old quality result, but cannot meet this additional shadow
claim. Rail, flatline, dark, missing/invalid and other-rate controls retain the
existing structural admission behavior; no thresholds have changed.

Reports clean driven blocks, clean driven slots and count of exact clean
observational signatures: AFE, collection, block flags, known fourth-block
route marker, powered source/drive metadata, photodiode selector/range/offset,
and all valid values for the one-second slot. Unused source selectors do not
manufacture distinct signatures. Timestamps, block indices and hashes alone
are not waveform evidence; exact underlying tuples are compared within each
frame. No slot is discarded on the basis of identity, and the counts must not
be interpreted as independent optical paths or calibrated physiological
agreement.

The existing raw decoders, burst/pulse producers, provider, archive, live BLE,
derived HR, production R-R respiration, SpO₂ and all scoring algorithms are
unchanged. R20 pulse research and optical modulation reporting remain research
evidence, separate from production `Respiration.estimate`. Do not promote
without actual native/physical replay; any later change to optical-burst
admission requires recipe/version invalidation and independent review.

## Validation and local usage

`python -m unittest tests.test_v20_shadow_quality -v`

Native `V20ShadowQualityTests` uses byte-identical synthetic fixture generators
and the same 16 expected route + quality cases. No private capture stored.

`python -m tools.r20_optical_shadow_replay /local/capture.strapcap`
(or .jsonl). The existing wire reader provides bounded CRC-reassembled data
notifications; explicit decoded mirrors are not independently counted. Live and
historical routes remain separate. Reports aggregate occurrences and
per-frame signature sums, not independent evidence or unique frames across a
night. Does not upload or emit waveform, device identity or personal data.
