# V50 — compare retained workout coverage without counting duplicate reports

Fresh bridge inventory exposed 105 diagnostics entries. Read the complete 3354-byte wad-coverage-95D19041-FE64-4838-A013-E7A20E3F29CF.log, checking the UTF-16LE alternating ASCII/NUL pattern before decoding. Also read complete 1679-byte UTF-8/BOM reports wad-reference-coverage-v48.log and wad-reference-coverage-v49.log. All three parsed STRAP_WAD_ARCHIVE_COVERAGE_V47, nested V45 coverage, 14 local fixture groups and passed SQLite fixture. They exactly match the previously read V47 baseline aggregate.

| Metric | Original 6A13A522 backup (owner command) | 95D19041 backup (named report) | V48/V49 unnamed reports |
|---|---:|---:|---:|
| Vendor workout intervals | 59 | 59 | 59 |
| Total vendor seconds | 117215 | 117215 | 117215 |
| Full integer-second HR intervals | 11 | 11 | 11 |
| Plausible HR seconds | 9711 | 9711 | 9711 |
| Invalid HR rows | 0 | 0 | 0 |
| Longest contiguous HR seconds | 1481 | 1481 | 1481 |
| Stored R21 source keys (unverified identity) | 1 | 1 | 1 |
| R21 rows in workout intervals | 0 | 0 | 0 |
| Qualified 10-block windows | 0 | 0 | 0 |

The requested exact wad-coverage-7284D758-DE44-40BE-ABAA-C64B63B01685.log did not appear in either page of the scoped listing; direct read failed. The V48/V49 report schemas carry no input archive hash or name. Do not assign either to that backup or count them as independently verified snapshots. The original two named results are owner-command/filename provenance, not cryptographically pinned input provenance. Do not sum observations across overlapping backups.

## Evidence boundary and next decision
The first two identified snapshots have no archived R21 rows during the vendor workout intervals. This is not proof that their raw captures lack R21, or that the entire database lacks R21. The previous December 12 corpus inventory explicitly notes 195 compact STRAPCAP containers outside the older fixed worker's JSONL scope. Existing full_corpus_replay.py and protocol_census.py cover CRC provenance and revision identity; a future raw-capture-to-vendor-interval audit must compare acquisition timestamps, preserve source attribution, exclude conflicts and partial windows, and include both formats. An existing aggregate count alone does not prove overlap. Prior MG physical V20 wrist-on capture verifies 31 live R21 frames, 29 full rail-free blocks and two disjoint qualified ten-second windows, but is unlabeled and cannot establish classification accuracy.

Stop treating repeated identical backup summaries as classifier progress. First establish the third archive's report provenance or separately evaluate it. Then prioritize matched raw capture intervals or a consented continuous, labeled MG session with known exercise/rest boundaries and independent held-out validation. Use V44 paired evaluation with frozen causal predictions only after sensor and annotation qualification. HR-only availability does not establish correct activity names. Original general sport classifier and exact workout thresholds remain unresolved; no native/production changes, device operation, classifier inference or accuracy claimed. Keep #640 draft.
