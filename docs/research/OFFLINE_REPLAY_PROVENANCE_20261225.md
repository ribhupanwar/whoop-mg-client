# Offline replay integrity repair — 25 December 2026

## Reproduced defects

Main `d32283104a2afe3cc273e3844c0543311fa85680` existing
`tools/v18_relationship_audit.py` processed JSONL and compact files independently,
but did not retire incomplete frames on explicit `session_start` /
`session_end` markers or corrupt JSON records. A synthetic valid inbound
40-byte history marker split into two chunks, interrupted by either session
markers or a corrupt record, was incorrectly reassembled as one CRC-valid
occurrence. The separate existing `whoop.raw_pipeline_diagnostics` reader
correctly reported zero (25 abandoned/pending bytes in the paired witness).
A genuine contiguous split is still counted exactly once.

The prior reader also discarded CRC-checked frame direction metadata and
silently assigned a marker-labeled cohort even when a CRC-decoded legacy
history START disagreed about its firmware. Synthetic inbound 50.44.1.0
with JSON marker 50.43.1.0 was previously grouped as
`marker:50.43.1.0`. Static WHOOP 5.84.0 build817582 reflection metadata
`FrameEnvelopePacketRev1` (main binary file offset 0xaf35294) and
`FrameEnvelopePacketRev2` (0xaf352cc) distinguish source and destination fields
from CRC. They do not authenticate a device or prove a proprietary parser
decision. STRAP already implements source direction independently in
`FrameReassembler.feed_with_metadata`; no framing algorithm is changed.

The Dec10 20,789 distinct R20 physical-capture report (`ce47be18`) predates
`MemberAudit` (`1c06015f`, Dec11). The previously reported R20 corpus is not
invalidated by these findings. No new strict physical corpus recount is claimed.

## Behavior and integration contract

- Start/end session boundaries retire all partial routes and preserve original
  bad-frame, dropped-byte and abandoned-tail counters. Corrupt JSON, malformed
  marker records and lost-route ambiguity also retire incomplete routes; an
  identified corrupt chunk retires only its route. A generic annotation such
  as an activity label does not imply a new connection. No incomplete fragment
  can be stitched across a known boundary. Counter finalization is idempotent
  and does not relabel an abandoned tail a failed CRC.
- The original `wire_crc_verified` and two-argument `wire_observer(route,
  inner)` retain their all-CRC-valid-occurrence semantics. New counters
  `wire_crc_verified_inbound`, `wire_crc_verified_outbound`,
  `wire_crc_verified_unknown` (and not_applicable if present) partition these
  occurrences. This preserves forensic access to unknown-direction historical
  data without treating it as inbound.
- Use `wire_frame_observer(route, frame)` for new direction-aware consumers:
  `frame.inner` and `frame.wire_direction` come from the existing CRC-verified
  reassembler. Inbound direction is transport evidence, not physical peer
  authentication. Count other directions separately rather than infer an
  authenticated physical source. No mirror row becomes independent wire proof.
- Firmware labels are per-member evidence, not proof all samples used that
  firmware. A JSON marker and inbound wire START disagreement produces
  `conflicting_marker_wire_firmware`; disagreement against unknown-direction
  wire evidence is explicitly unverified. Mixed markers/wire identities stay
  mixed. Outbound or unknown-direction STARTs cannot establish a verified
  wire-origin cohort. A matching marker/inbound label retains its existing
  marker cohort name. The report exposes conflicted-member counts separately
  from transport read completeness.

Existing #730 history-marker and #734 R20 shadow replay helpers use the old
two-argument observer. Their occurrence reports remain generic CRC-valid
occurrences and never prove physical identity or hardware ACK. Compatibility
is retained; both existing helper test suites can run against this reader.
For a future specifically inbound-only audit, change those callers to the new
metadata-aware API and report inbound, outbound and unknown counts separately.
No existing draft branches are changed here.

## Validation

`python -m unittest tests.test_offline_replay_provenance tests.test_v18_relationship_audit tests.test_maverick_step_selector -v`

Regression cases include ordinary split, annotation, session boundary, corrupt
JSON, non-object record, invalid route, compact markers, CRC direction,
firmware contradictions, mixed labels and idempotent counter retirement.
The existing positive wire-derived cohort fixture now uses a genuinely inbound
header with recomputed CRC. No test coverage threshold or CRC checks changed.

No live BLE, archive persistence, history ACK/trim, sensor scoring or
physiological algorithms modified. No private capture contents committed.
