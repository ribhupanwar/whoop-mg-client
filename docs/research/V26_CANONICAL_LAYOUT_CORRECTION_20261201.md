# V26 optical wire-layout correction — research gate (2026-12-01)

## New evidence

The current canonical `ryanbr/noop` BLE reverse-engineering document describes
type-47/v26 as **one u32 base at wire offset 23 followed by 24 signed adjacent
deltas starting at wire offset 27**, reconstructing **25 samples**. It explicitly
retracts the earlier interpretation of 24 independent absolute i16 samples,
and says wire offset 21 is a burst counter, **not** an optical channel selector.
The record alone does **not** establish 24 Hz or a wavelength/channel sweep.

Source: https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md

The older fork `Samirad-code/noop-whoop` still documents the superseded
24-absolute-sample, 24 Hz, 26-channel interpretation:
https://github.com/Samirad-code/noop-whoop/blob/main/docs/BLE_REVERSE_ENGINEERING.md

## STRAP impact / code audit

- `whoop.records.decode_v26` and `V26_SAMPLE_COUNT=25` already use a
  base-plus-24-deltas layout. **Do not change sample count to 24.**
- `whoop.research_noop_v26.parse_noop_v26_frame` is explicitly research-only,
  but currently interprets frame[21] as a channel and frame[27:75] as 24
  absolute i16 samples. This is **superseded evidence**, not an independent
  decoder that can validate production.
- `whoop.research_v26_cross_decoder.cross_decode` builds synthetic frames
  from the STRAP deltas and feeds them to the old parser. Its passing
  equivalence test is tautological: it does not prove two independent
  firmware layouts or an optical channel selector.
- The historical NOOP 24-Hz lag-to-bpm/trough-to-ms results were explicitly
  retracted as timing validation by the canonical document.

## Required next verification

1. Use a CRC-validated **real** 88-byte v26 wire frame, not synthetic
   repacking, and verify the u32 base at frame 23 and signed deltas at 27.
2. Compare decoded sample arrays with `whoop.records.decode_v26` using
   correct outer/inner offset conversion; do not confuse wire and inner.
3. Test signed-delta rails, clipping, record seams, and clock-derived timing.
4. Keep sample-rate and wavelength claims unknown until supported by
   independent capture timing/channel evidence.
5. For R20, parse descriptor and padding structure instead of flat i32
   samples. Cross-check per-slot valid counts before interpreting waveform.
6. Do not change production HRV, SpO2, respiration or sleep calculations
   based on these research-only interpretations.

Secondary R20 source:
https://github.com/hunterchen7/openwhoop/blob/main/docs/spo2-research.md

**Status:** documentation/research correction only; no real-device parity
claim, no production decoder modification, no metric accuracy claim.
