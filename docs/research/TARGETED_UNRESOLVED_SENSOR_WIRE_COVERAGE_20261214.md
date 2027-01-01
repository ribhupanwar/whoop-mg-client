# Targeted unresolved sensor wire coverage

2026-12-14. R28/R19/R24/R25 static and public source cross-check.

The 5.83.0 IPA category metadata and prior retained-corpus reports establish
R28 as Spectrum Information Packet and R24 as Processed Steps Data, not
their body schemas. Existing Gen5 wire identities and physical counts are
unchanged by this patch. The inspected 50.41.1.0 firmware serializer family
identifies R16/17/18/20/21/22/26; it does not prove the absence of other
writers. No additional R19/24/25/28 serializer qualified this pass.
Do not port WHOOP 4 R24/R25 fields into Gen5 records.

Public reference cross-check:
- https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
- https://github.com/ryanbr/noop/blob/main/docs/BLE_REVERSE_ENGINEERING.md
- https://github.com/OpenStrap/protocol

The reviewed public Gen5 layouts do not establish these missing payload
schemas. No feature-flag writes, packet injection, unauthorized firmware
operations or guessed offsets were performed.

## Native diagnostic gap and correction

BandLink calls recordParsedInner after the capture-writer path and before
decoder dispatch. Existing RawPipelineDiagnostics tracks parsed layouts,
global JSONL frame admission, and sampled byte distributions. It does not
associate that admission signal with each targeted unresolved layout.
A new independent, optional, bounded TargetedSensorWireCoverage section
records fixed targets R9/10/11/12/19/24/25/28, R22 tag 8 in the exact
176-byte historical wrapper, and dedicated types 51/52. Type 51/52 do not
use byte 1 as a revision selector. Distinguish transport type, normalized
characteristic, exact inner length and applicable subversion. The fixed
target aggregate remains complete even if the 64-layout budget is exhausted;
overflow is explicitly counted. The existing byte-evidence budget is not
changed. A nil section in old diagnostics is unavailable, not zero.

All observations are counts, not unique records. Existing wroteJSONL is the
writer-reported admission signal, not proof of on-disk durability, and not
a substitute for the separate passive notification-spool admission/flush
diagnostics. A false value does not prove raw bytes were lost. Receipt is
not decoding success or Gen5 sensor semantics. Existing invalid-version
quarantine, raw capture, ACK, persistence, route and scoring behavior are
unchanged. Health diagnostics show targeted receipt/admission totals with
explicit labels. No new raw payload, personal measurements or identifiers
are exported.

Three isolated Swift 6.2.1 Linux XCTest methods passed (Swift 5 language
mode). Source blob c944c0fa5fd5c95e6f086860780ed7fa28268067; tests blob
792261c2700b18419cc1c98ba185c0e01b8a912f. Synthetic target layouts,
multiple characteristic/type/length combinations, type-51/52 selector
negative controls, exact tag-8 wrapper, overflow and Codable round trip.
One native integration test added; native iOS/Watch/visual CI remains
required. Physical emission and real retained-data replay of new target
layouts not established.
