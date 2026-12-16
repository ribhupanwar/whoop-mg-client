# Unsupported-revision acquisition and native archive-gate audit parity

2026-12-14. Reference repository head 29eb55918420a2ce46272c5fbf8fe582999a2ad8; native HistoryDatabase.swift blob 9f98422c9ac38f0acd573c773e0e53df6f76ee7f. No native database predicate, raw retention, physiological algorithm, acquisition command or firmware security changes.

## Observed reporting defect

tools/revision_gate_audit.py still mirrored an old historical-only allowlist accepting R9/R10/R11/R12/R19/R25, which the current native switch rejects. It rejected live R16/R17/R21 even when their native write structure was valid. It also counted asserted-only and CRC-rejected explicit frames in the same totals as independently verified raw frames. Neither native structural eligibility nor a CRC assertion establishes actual persistence, a decoded signal, or a measurement.

Current native historical write eligibility is R16/17/18/20/21/22/24/26, subject to exact lengths, per-revision structure, Q15 subsecond and timestamp predicates. Live write eligibility is R16/17/21, with the existing R17 sample-bearing zero-epoch exception. R24 fixture compatibility accepts only 24 or 112 bytes with nonzero epoch; this is not proof of a physical R24 decoder. Unsupported revisions and non-revision packet selectors must not become fabricated measurements.

Corrected offline audit mirrors the complete validator, including reason precedence. It retains separate counts for independently verified, asserted-only, rejected CRC and synthetic observations. The primary gate report remains a non-V18 observation census, not a unique-seconds or storage census. Native write acceptance does not include all surrounding source-attribution, direction, or downstream gates; the report uses existing CaptureReplay CRC provenance and does not independently establish inbound direction. Actual native persistence requires separate verification.

## Bounded physical cross-check

Independently read 19 successful noncontiguous 16,000-byte archive-member windows (304,000 bytes) from retained Nov 17 and Dec 2/7/9 captures. One requested window was unavailable. Only complete JSONL rows and original FD4B0005 chunks, checked inbound Format-1 header CRC16/payload CRC32 separately from the Python audit. 445 complete inbound observations: 414 historical R18 (112 bytes), 13 historical R26 (76 bytes), 1 packet type 40, 5 type 48, 12 type 49. Zero CRC errors, discarded or residual wire bytes, Format-2 frames, or Type51/52. No R9/R10/R11/R12/R19/R24/R25/R28 observations. R18 byte97 zero in 413, interior in one; no physical meaning inferred. This is bounded observation coverage, not a global unique-payload census or whole-archive absence claim. No new verified body layout established. Exact byte97 upstream producer and IPA consumer remain unresolved. No private payloads committed.

## Tests

Five Python unittest methods passed. A separate local Swift harness compiled the exact native validator and its two enums and wrapper (subset Git blob 877dee88765893b5c8783bd8221b8e3a1785f609, matched the source-derived hash), with only the R20/R22 size constants supplied. Compared 4,729 synthetic fixtures including every revision selector, packet routes, zero epochs, invalid subseconds, length boundaries, ECG/IMU/optical structural cases and deterministic random mutations: zero differences in acceptance or rejection reason. The tested Python source and test Git blob hashes match the pushed files. Full repository integration and whole retained-corpus audit execution remain outstanding.
