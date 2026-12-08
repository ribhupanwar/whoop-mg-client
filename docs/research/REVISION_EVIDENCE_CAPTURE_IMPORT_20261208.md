# CRC-verified retained revision import

Base: b691b6aae15f76c8529c53ef4fc2ae1ae2729d79. The owner-provided local diagnostic archive motivated this change: the existing revision table was not populated by the ordinary V18 recovery path, despite raw captures containing optical records. Raw captures and private values are not included in Git.

## Implemented
- Explicit Diagnostics & Support > Recover raw research records action.
- Scan recent seven-day local capture files on a utility task. Reassemble only the data-characteristic chunks using the existing CRC16/CRC32 verifier. Preserve supported non-V18 envelopes, including opaque layouts, in the existing revision_evidence table. Never accept a frame mirror as independent CRC evidence.
- Separate structural decode counts for V20, V21, known-layout V22 and V26. Other supported envelope types remain opaque; unknown versions and invalid headers are counted but not imported.
- Per-capture hashed source prevents pooling potentially different devices. Same-file replay is idempotent; cross-capture duplicates are not claimed to be independent physiological observations.
- Bounded transactions, separate fingerprint checkpoints, no completion checkpoint for a changed/cancelled file. An invalid chunk breaks reassembly continuity.
- No BLE commands, no ACK or trim changes, no changes to V18, HRV, sleep, Recovery, SpO2 or other physiological calculations. Import is explicit, not startup work. A concurrent sync may contend for SQLite briefly; existing durable writes remain authoritative.

## Tests and limits
New native fixtures cover CRC rejection, fragmented input, duplicate imports, opaque V22, unsupported revisions, invalid subsecond, mirror-only rejection, cancellation, checkpoint isolation and unchanged physiological history. Exact-head native CI and retained-capture execution are pending. No new sensor acquisition, firmware access, physiological accuracy or calibrated SpO2 is claimed. The app action does not send a research capture command. Live high-rate IMU/PPG availability still needs real hardware observation.

Reference: https://github.com/OpenStrap/protocol ; existing repository Gen5Frame, Gen5V20Record, Gen5IMUBuffer, Gen5V22Record, Gen5V26Record and HistoryDatabase at the base above.

## Archived feature replay follow-up

The import action now runs a bounded streaming analysis of already archived V20/V21/V22/V26 rows, including previously indexed captures. Reuses existing qualified V20 multichannel pulse, V21 rhythm, V26 pulse/respiration/morphology estimators; adds separate acceleration/gyro feature availability and V22 tagged/queued-channel optical coverage. V22 ADC-code spans are research descriptors, not calibrated optical wavelengths or SpO2. Per-capture/revision summaries are exported privately only by explicit Share action. Conflicting seconds reset temporal models; no stitching across capture identity. Missing data stays absent. 250,000-record / 512-group budget is explicit, and partial reports are marked incomplete. This is a research summary, not an epoch-level sleep training dataset or new score producer. Native tests and real private capture replay remain pending.
