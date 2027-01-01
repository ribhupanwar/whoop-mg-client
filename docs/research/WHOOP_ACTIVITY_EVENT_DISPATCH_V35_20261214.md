# V35 — event allocation, subscription and publish trace

Scope: original WHOOP whole-workout producer, continuing V33; not independent classifier training. Reference expanded 50.41.1.0 image SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. All firmware addresses below are file offsets. No runtime mapping or installed 50.44.1.0 equivalence claim.

## Fresh executable evidence

- Complete indexed decompilation of 0x983d4 plus direct Thumb reads confirm event registration: the object index at +0x1c selects a bit in an eight-byte mask per event ID. The object index and signal range are checked. The neighboring 0x9844c path uses the same table and a bit-removal helper.
- 0x985bc allocates from a size-qualified pool and initializes a 16-bit signal at +0, pool index at +2, and reference byte at +3. The wrapper at 0xa3c7c calls it at 0xa3c82 and returns its result. The signal is the third argument (r2), not an arbitrary payload byte. The Ghidra decompilation has unresolved error paths; the signal-header stores and wrapper were independently read in Thumb.
- At 0x9830c, the publish path loads the halfword signal at +0, validates range, reads the two 32-bit subscriber-mask words at table + signal*8, selects subscriber indices and posts the event through an indirect object method. No workout classification occurs in this generic dispatch evidence.
- At 0xfef8, the call to allocator 0xa3c7c at 0xff44 passes actual signal 0x26, size 0x14. The subsequent 0xff4a writes 0x4a at event +0xd, then 0xff5c tail-branches to publish. This is a concrete false positive for any search that looks only for the number 0x4a. It does not publish signal 0x4a.

## Bounded actual caller census

The current base-zero Ghidra index returned 48 incoming call sites for the allocation wrapper, no reported cap. Direct Thumb windows were inspected at each returned site. The following 46 have constant signal operands (including the conditional pair at 0x28a08); none is 0x4a. The remaining two use object fields:

| Call site | Signal |
| --- | --- |
| 0x346ca / 0x347d2 | 0x69 / 0x6a |
| 0x28a08 | 0x1a4 or 0x1a5 |
| 0x28ef4 / 0x35734 | 0x13 / 0x172 |
| 0x10d64 / 0x10e1e / 0x111f0 | 0x18d / 0x193 / 0x18d |
| 0x11278 / 0x10f7c / 0x11000 / 0x110b8 | 0xac / 0xb0 / 0xb0 / 0xb0 |
| 0x1133a / 0x1138c / 0x113f6 | 0xac / 0x18d / 0x193 |
| 0x03bce / 0x0377c / 0x04922 | 0xbe / 0x26 / 0x26 |
| 0x071aa / 0x073aa / 0x0d016 | 0xcb / 0xca / 0x27 |
| 0x0ff44 / 0x24572 / 0x4aa6a | 0x26 / 0x1a8 / 0x26 |
| 0x3adc8 / 0x3aec8 / 0x101d4 | 0x9a / 0x8f / 0xaf |
| 0x524be / 0x056b0 / 0x0a630 / 0x06ad2 | 0x26 / 0xc3 / 0x26 / 0x20 |
| 0x09f68 / 0x0aa7e / 0x0ab26 / 0x0eb66 | 0x11d / 0x146 / 0xe8 / 0xb7 |
| 0x1159a / 0x11976 / 0x14840 | 0xe8 / 0xb0 / 0x26 |
| 0x15952 / 0x15994 / 0x15e76 / 0x16760 | 0x103 / 0x10b / 0xc7 / 0xdf |
| 0x1f178 / 0x29f20 / 0x28d50 / 0x4de64 | 0x26 / 0x17a / 0x26 / 0x127 |
| 0x528e4 / 0x52970 | dynamic object +0x1f4 / +0x1f8 |

For the two dynamic sites, fresh reads at 0x52926..0x5292e identify one initialization path storing 0x141 and 0x142 into those exact fields. At 0x52906 the event +4 word is a zero-extended object byte, not a verified context pointer. This narrows the candidates but does not establish all runtime assignments.

The index also returned 21 references to the publish routine; 13 are paired with allocation paths, and eight use literal-derived event pointers (one has two alternatives). Read seven mapped literal/header pairs using the retained static +0x49000 mapping. The inspected static halfword signals are 0x24, 0x25, 0x29, 0x1c, 0x3d, 0x0d and 0x6c. Literal reads at 0x4e594 and 0x4ca58 did not supply complete bytes. These two are unresolved. The static mapping is not a live-memory measurement. The census covers only indexed incoming references and the inspected paths, not all Thumb encodings, unindexed instructions, direct per-object posting, static initialization or indirect dispatch. Do not infer absence of event 0x4a from these results.

## IPA separation

The newly retained research-producer report identifies raw-upload/persistence-related wrappers, but no general sport classifier or bridge from R18 class byte to WAD result. A new direct IPA Ghidra function query at 0x1077f6260 failed. V34's separate actual executable trace establishes a packet-description selector and SIP path construction, not a verified WAD producer.

## Decision

The generic event infrastructure and a specific false match are now qualified. The true signal 0x4a publisher, context +0x1a15 writer, general sport classification producer and exact workout start/end rules remain unresolved. Next evidence gate: scan the complete pinned expanded image independently of Ghidra's incomplete index for event construction, static event objects and direct/indirect posting paths, and correlate context pointer provenance. No new model, training, production decoder/threshold change, device connection, firmware write or vendor API request. No new real-data accuracy claim. This documentation-only commit does not require a new local unit test; repository CI and physical validation remain separate. Keep research draft.
