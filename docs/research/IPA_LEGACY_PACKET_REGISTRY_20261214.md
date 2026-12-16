# IPA legacy packet registry reconstructed from actual ARM64 words

2026-12-14. Owner report ipa-payload-dispatch-trace-5830.log
61464 bytes, SHA256 14a4ce619374bf2b68d5dc8b1ac44c7ceb01dc8928c6fe092f644cf55686720c.
Pinned executable hash c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e.
13/13 attempted decompilations completed, no truncation or time cap.

0x1018512c8 supplies the format registry and calls 0x101847748.
0x1018510b0 supplies the legacy initializer 0x10189ae78,
once storage 0x10bdc3680 and dictionary 0x10c0a5b28, then
branches to 0x10185157c. Both use a generic Swift result adapter
at 0x101847748, calling the selected witness at +0x20.
The previous two addresses are dispatchers, not direct body readers.

Complete 104-word initializer window 0x10189ae78..0x10189b014
has SHA256 acfd16b3ba4bcc63457d7c7d95bcb1a2d8229968f86ff9e3a5c7b220e209f614.
Independent ARM64 disassembly and bounded symbolic reconstruction
establish ten stack triples at SP+0x30, stride 24:
type, metadata, witness-getter return. The allocation call receives
10 at 0x10189af6c; loop at 0x10189af88 loads the key and 16-byte
metadata/witness pair, inserts into dictionary, increments stride
by 0x18 and stops at 0xf0. Dictionary published at 0x10189aff0.

| Type hex | Type metadata | Witness getter |
| --- | --- | --- |
| 23 | 10b53ac18 | 10187ce6c |
| 24 | 10b53ae00 | 10187fc30 |
| 31 | 10b53dc38 | 1018932a0 |
| 30/32 | 10b53c1e0 | 101889ec8 |
| 2f/2b | 10b53dfb8 | 1018932e0 |
| 33/34 | 10b54cc18 | 101893320 |
| 28 | 10b54e9e8 | 101893360 |

Decimal types 51/52 share one descriptor and witness getter.
These are keys in the binary-version-4 legacy payload registry.
They are not revision 51/52, not the R28 revision, not proof of
current Gen5 routing or emission, and not established body lengths.
The relevant getter bodies, conformance witness patterns and actual
payload decoders still require tracing; direct bridge exact queries
continue to fail. No new physical frames or physiological values.

CRC audit compares first inner byte against the legacy numeric
registry, without admitting or reinterpreting any packet. This
counts observation occurrences, not unique records. A match is not
a decoder-success claim. Existing Gen5 revision counters and
format-2 quarantine remain unchanged. Six isolated unit tests pass,
all 256 type bytes tested. Actual owner trace reconstructs all ten
entries; three mutated or incomplete/conflicting trace cases rejected.
Tested Git blob hashes 130d6ee25a6aa84a8e0735be99e99d172b36a38c
and 4bfc63643150a92b839b12db41a301ab5de72004. Full integration CI
pending. No production physiological code or band changes.

Header checksum helper 0x10188d374 uses initial 0xffff, byte XOR
and right-shift table recurrence. Polynomial equivalence requires
the full table; do not assert it solely from recurrence.
