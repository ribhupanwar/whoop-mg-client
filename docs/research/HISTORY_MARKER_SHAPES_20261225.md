# Gen5 history marker shape audit (passive candidate)

## Evidence and scope

- **A:** Authorized WHOOP iOS 5.84.0 build 817582 IPA, SHA-256
  `7384d1d0d72c641dfd4dde4d4d6330a7d883fd4f8e96364a37c2893228f11151`.
  ARM64 embedded Whoop binary file offsets for Swift reflection descriptors:
  `0xaf37bc8` HistoryEndEventPacket, `0xaf37be4` parsing errors including
  excessive/nonzero padding, `0xaf37c4c` ordinary HistoryStartEventPacket,
  `0xaf37c84` HistoryStartSemVerCapableEventPacket and `0xaf37ca0` its parsing
  errors including unsupported revision. Metadata names do not prove wire
  offsets, legal padding counts or revision semantics.
- **Prior capture evidence:** `OPTICAL_V20_V26_AND_IPA_METADATA_20261212.md`
  records a CRC-verified legacy 40-byte START from firmware 50.44.1.0. The
  existing `test_history_start_wire_frame_attributes_cohort_without_marker`
  exercises that layout. The existing `test_metadata_history_end` fixture
  has 24 inner bytes, including three zero trailing bytes. The existing Gen5
  reassembler returns 4-byte aligned padded inner payloads. The unpadded
  21-byte END field prefix occurs in synthetic native regressions; it is not a
  separately demonstrated physical wire shape. Exact accepted extra payloads,
  padding maxima and the subtype-4 / completion payload layouts remain unknown.
- **C:** On pre-change main (`d32283104a2afe3cc273e3844c0543311fa85680`),
  synthetic reassembled CRC-valid ENDs of length 24 (zero tail), 24 (nonzero
  tail), and 28 (extra zero tail) all decode as HISTORY_END with identical count
  and token in `whoop.packets.decode_metadata`. A four-byte truncated START
  also receives the legacy start name. Source paths `BandLink.swift`
  (metadata handling around line 8998), `HistoricalCaptureRecovery.swift`
  (around line 253) and `HistoryTransferEngine.swift` (receipt frameCount)
  do not independently discriminate these shapes. This does not establish a
  physical failure, a successful unsafe ACK or the official parser's exact
  validation policy. Short START/END fixtures in existing history integrity
  tests are synthetic and must not be silently reinterpreted.

## Implemented candidate

Both languages independently expose the same passive bounded shape classifier.
A match expresses only an observed envelope **length and tail shape**, not
field validity, data identity, chronology, revision, complete burst evidence
or successful persistence. Byte 1 of the metadata envelope is sequence, not
revision. Subtype 4 is recognized but no revision value is assumed supported;
subtype 3 remains unverified. An excessive tail stays unverified even if zero.
A nonzero pad in the known tail extent is a separate diagnostic state.

The old decoder, all live history paths, burst accounting, persistence,
generation/writer fences and ACK/trim behavior remain untouched. No score or
protected physiology change. No new proprietary implementation or personal
capture files. No promotion until native MG capture evidence covers all
actual marker shapes; then any proposed transfer admission patch must preserve
all previously verified #693/#722 safeguards and independently test relaunch,
retry, stale generations, interrupted persistence, and exact trim eligibility.

## Running locally

`python -m unittest tests.test_history_marker_shapes -v`

`python -m tools.history_marker_shape_replay /local/path/capture.jsonl`

The census also accepts .strapcap. It uses the existing bounded capture reader
and wire observer; inner-only mirror rows are not proof of CRC, and only the
exact data characteristic participates. It reports aggregate occurrences, not
unique records, known physical-device origin, or capture completeness.
The real-band corpus and exact semver/padding contracts remain required.
Native tests independently use identical vector construction and expected
states; native execution must be verified by iOS CI. The new inspector is not
called by the production transfer path.
