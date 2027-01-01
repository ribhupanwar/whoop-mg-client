# Legacy history CLI safety boundary

Base d32283104a2afe3cc273e3844c0543311fa85680. This is a separate Python
CLI safety correction, motivated by reviewing independent history-replay
evidence. It is not the cause of a native iOS history incident.

## Direct baseline reproduction

The README advertised `python session.py --seconds 60` as a history drain.
The default reachable `main` launched the legacy `ack_worker`.
`Session._on_notify` accepted any CRC-decoded 0x31/2 inner of at least
21 bytes, extracted the token and queued it; no characteristic, START/END
scope, declared/distinct-count, decoded record, peer/connection generation,
or durable receipt check preceded the positive result write. The capture
file was flushed but not a verified exact-burst durable archive transaction.

With a fake Bleak module and in-memory/mock BLE client, actual legacy
`Session._on_notify` received a synthetic END declaring five frames on
the wrong event characteristic, with zero STARTs or records. Actual
`ack_worker` made one mocked write of opcode 0x17 (positive ACK).
No real band was contacted; no actual trim occurred.

## Repair

This legacy script has no authoritative durable ACK path. Do not duplicate
the native history manager or reinterpret a research backup as permission
to trim. Disable its default history mode before discovery/connection.
Block all direct legacy 0x16 and 0x17 sends before writing, retain raw and
decoded asynchronous END observations, and remove the unconditional ACK
worker. Existing explicit live/HELLO workflows remain. There is no
bypass flag and no retroactive ACK.

The separate existing Windows bridge performs a bounded non-trimming
peek followed by ABORT; its existing tests explicitly reject any 0x17
emission. The existing offline PC history backup checks raw CRC, START
scope, exact distinct counts, identity, and verifies all records after
a FULL-synchronous SQLite commit and reopen, yet deliberately publishes
`trim_authorized=false` and `native_import_verified=false`. It is an
offline research backup, not authority to acknowledge a live device.
Native STRAP remains the intended normal verified history path.

Intentional compatibility change: `session.py --seconds ...` without
an explicit non-history mode now exits with an actionable argument error.
It previously risked trimming incompletely acquired data.

## Actual local receipts

- Before: one wrong-route positive history ACK on fake transport.
- After: focused 31 tests passed (legacy fail-closed, strict offline
  backup, existing hardware-free Windows bridge regressions). Tests
  cover malformed/unscoped, zero-count, repeated and apparently
  complete markers; no ACK/trim write, direct send guard before
  transport, normal mocked HELLO and CLI rejection before scan.
- Complete Python suite: 2,119 tests in 125.278 seconds, OK (12 skipped,
  6 expected failures; no unexpected failures).
- Algorithm regression guard schema 2: all 16 protected regression tests
  present; full suite passed. Git diff --check clean.

No protected algorithm, production iOS/Watch source, firmware, raw local
capture, existing production ACK/trim path, or independent test threshold
changed. No physical device or third-party payload was used.
