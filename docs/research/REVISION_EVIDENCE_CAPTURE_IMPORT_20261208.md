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

## All retained revisions and exact-window vital comparison

2026-12-08 follow-up: the archive report now inventories all non-V18 revisions retained by the importer (9/10/11/12/16/17/19/20/21/22/24/25/26). Strict native R16/R17 ECG parsing supplies sample/lead counts and raw quality/code descriptors. Other unsupported historical layouts stay opaque, including historical R10 collisions with the known live-only R10 candidate. No unvalidated Gen4 offsets are reused for Gen5. V22 embedded time and motion words remain raw descriptors. V18 remains in its normal history table.

Optional local night audit reads official physiological_cycles columns with explicit units (Skin temp (celsius), Blood oxygen %), explicit sleep onset/wake and source timezone; conflicting/overlapping references and known non-WHOOP sources are excluded. Query the same exact reference window from retained V18 history. Compare the existing quiet skin field median and three independent oxygen candidate summaries (mean, burst, high-signal), with separate auxiliary channels, coverage and no imputed values. At most 60 archive-overlapping nights by default, maximum 120. The report is descriptive agreement with a vendor estimate, not absolute calibration, and does not alter production scores, local sleep boundaries, HealthKit or measured-vital UI. No paired reference values or personal captures are committed. No real retained replay or native test result is claimed for this patch.

Sources: https://github.com/OpenStrap/protocol ; https://github.com/OpenStrap/research/blob/main/PROTOCOL.md ; https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md ; https://github.com/adidshaft/atria/blob/dev/docs/14-spo2-skin-temperature-decoder-validation.md ; https://support.whoop.com/s/article/Calibration-Timeline ; https://www.whoop.com/us/en/thelocker/how-whoop-tracks-skin-temperature/ . Public CSV header schema cross-check: https://github.com/tanarchytan/whoop-dataset (schema only; no third-party personal rows used).
