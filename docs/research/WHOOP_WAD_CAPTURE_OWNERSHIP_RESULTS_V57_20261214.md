# V57 — actual ownership preflight and multi-source recovery boundary

Read the complete 3380-byte owner-run wad-capture-attribution-v56.log from the scoped bridge; checked the alternating ASCII/NUL encoding before parsing JSON. Results match owner console. The owner command selected the 95D19041 diagnostics ZIP; V56 does not emit its input hash, so archive association is command/filename provenance, not independently pinned bytes.

| Recorded file category | JSONL | STRAPCAP | Total |
| --- | ---: | ---: | ---: |
| No inventory row | 1585 | 3 | 1588 |
| Source absent/invalid | 371 | 0 | 371 |
| Recorded explicit_runtime with size match | 16 | 360 | 376 |
| Recorded verified_registry with size match | 13 | 0 | 13 |
| Recorded size mismatch | 0 | 123 | 123 |
| Total | 1985 | 486 | 2471 |

All required tables present. 888 inventory rows; five not uniquely matched to selected files. V54 excluded 2095 files from its stricter recorded-source association. V56 explains that exclusion denominator, not the per-category R21 record distribution. 1955 historical JSONL filenames meet the naming-only candidate census (1585 missing row + 370 absent/invalid source); no closed-file, modification-time or ownership attestation established. The 13728 unattributed replay counter is all-revision inventory history for the source-absent/invalid category, not an R21 distinct-record count. No category count is a recovered-payload count.

## Critical safety result
Checkpoint source present. Exactly two distinct recorded nonempty source keys across capture inventory and revision/conflict evidence. no_contradictory_recorded_source_keys=false. This does not independently prove two physical bands; distinct persisted identifiers can have other explanations. It *does* invalidate the all-one-recorded-source prerequisite in the existing bulk owner-confirmation guard for this snapshot. Do not ask the owner to confirm every legacy capture belongs to the current paired band based on these reports. Do not erase, rewrite, merge or remap source keys to make the guard pass.

A bounded first 16000-byte read of manifest.json (total 1938563 bytes) exposes the complete global deviceIdentity object and first files entry: bandIdSource is userDefaults:strap.band.preferred.id.v1; preferred and checkpoint identity hashes are both present and equal. This supports current snapshot identity consistency only. The deviceIdentity object has no per-capture attribution; the first files entry has bytes/path/sha256, not a source field. The rest of the manifest was not exhaustively inspected and no historical per-file source map is established by this read. Do not substitute global manifest identity for file provenance.

## Recovery path
Current main already supports late-attribution replay from zero and a guarded explicit owner legacy action. CaptureSourceRegistry maintains a local per-filename source map in UserDefaults (strap.capture.sourceMap.v1); replay refuses a cache/database identity contradiction. Future safe recovery requires separately corroborated per-capture provenance, potentially from that retained local registry and durable source records. The 13 verified_registry rows and 123 size-mismatched rows must be considered separately from 1959 missing-row/source files. An actual source-specific recovery design must preserve original source labels, check conflicting associations and changed files, and never use a snapshot-wide preferred ID, timestamps or payload proximity alone. No source assignment performed. No claim the old snapshot's source map is still available on the installed phone.

No further repeated same-archive full-wire scan is justified merely to restate the existing 20698 source-neutral header-absent R21 bodies. Their per-file distribution and ownership remain unresolved. No original database or capture modification, production changes, band/device operation or classifier inference. The original multi-sport algorithm still is not recovered; even a fully qualified storage repair does not create paired positive workout motion evidence. Keep #640 draft.
