# WHOOP 5.81.0 static evidence integration

Input: user-supplied executable, version not independently confirmed from Info.plist.
SHA-256: f241025f5fef08612f1dc21a05c0b7d6ba1680f6f272bdcc592f2f07148886b8
Mach-O ARM64, LC_ENCRYPTION_INFO_64 cryptid=1; encrypted range [0x8000, 0xB0E0000).
All 156 24-byte records were compared byte-for-byte with the original executable,
including the UInt64 little-endian ID and inline ASCII length nibble. There are
38 readable event-like and 31 readable command-like associations. 87 records
reference encrypted labels and must remain unknown. File offsets refer to the
string field, not code addresses or wire packet offsets.

## Integration
- Python and Swift expose exact labels and offsets without overriding capture-verified mappings.
- Windows bridge emits explicitly non-wire-verified label metadata.
- iOS logs static labels separately, and resolves only full-width event IDs to existing UInt8 enum values.
- iOS memory warning diagnostics record counts of retained/captured samples and pending history flushes.
  No history eviction, ACK reordering, new command, or protected algorithm change.
- Existing BLE restoration and archive-before-ACK remain in place. Background scheduler work already exists in PR #462.

## Evidence and remaining gates
- IDs 5/6 external 5V and 103/104 wrist event labels: capture firmware, event type, full ID, timestamp and payload; correlate physical state. Do not infer charging/wear transitions solely from a static label.
- Event ID 23 has original label BLE Bonded, whereas Gen5 existing capture-verified ID 31 is BLE_BONDED. Preserve both as separate provenance; do not change readiness.
- Event IDs 48/61/115/116 have labels Reboot CMD / Version Info / Gyro Enabled / Gyro Disabled. No event-triggered device commands.
- Command-like IDs 96/97 are Enter HF Hist / Exit HF Hist; command 34 is Get Data Range. No new write path until hardware-specific arguments, framing, ACK and transfer behaviour are verified.
- Command-like 106 is Set RT IMU and event-like 106 is IMU Cal Data. Keep namespaces separate.
- CoreBluetooth state restoration imports support infrastructure, not the WHOOP scheduling implementation.
- Memory-pressure API imports, autorelease APIs, SQLite and streaming compression imports do not establish their use in the historical transfer path. The new warning logging is independently implemented instrumentation, not a recovered WHOOP algorithm.
- Readable activity-save retry log strings suggest retry and in-flight protection for activity saves, not a verified BLE ACK strategy.
- Sleep, HRV, RHR, Recovery, respiratory rate: only labels/imports; no recovered physiological algorithms. No score or decoder modification based on those strings.
- V21 gyro scale, optical channels, Type 51/52 layout, R17 units and unknown event IDs remain capture-gated.
- Device testing, iOS build, protocol matrix and protected-algorithm CI required before merge.

## Independent validation
Use the original executable only; do not distribute it. For each known label, seek to
file_offset minus 8, read 24 bytes, verify the LE UInt64 ID, and compare the
ASCII bytes at positions 8 through 8+(last byte & 15). The last byte is an
observed Swift small-string tag (0xE0 plus ASCII length). Verify SHA-256 first.
