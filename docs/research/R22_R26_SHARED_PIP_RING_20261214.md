# R22 tag-5 and R26 common PIP ring origin

2026-12-14 (India). Pinned expanded Maverick 50.41.1.0 image SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
All instruction addresses are base-zero file offsets, not proven runtime
addresses. Current physical band firmware 50.44.1.0 is not assumed equivalent.

## New reference linkage

* Producer 0x693d8 writes a 72-byte ring entry at base+0x7e4 with slot
  stride 0x48. Thumb 0x69430..0x69472 stores original sequence/time
  words and acquisition metadata; 0x69488..0x694a6 writes 24 clipped
  signed deltas, and 0x694a8..0x694b4 wraps the slot index at 40.
* Selector 0x68eb0 returns base+0x7e4+72*slot. In state 1,
  0x68ed0 copies the selected entry to output+0x3b8..0x3ff.
  0x68f82..0x69002 directly verifies the flag, selected address,
  individual header/footer stores and 48-byte copy.
* R26 serializer at 0x4f79e writes AA01, declared length 0x50,
  revision 0x1a at frame[9], then at 0x4f7cc..0x4f7dc copies
  72 bytes from output+0x3b8 to frame+11 (=inner+3).
  The aligned tail at inner[75] is outside this copy.
* R22 outer writer 0x4f7e0 writes revision 0x16, length 0xb4
  and its own sequence/time header; copies 163 bytes from
  output+0x314 to frame+21 (=inner+13), 0x4f818..0x4f836.
* Tag-5 writer 0x689fa uses the same ring selector 0x68eb0.
  0x68a14..0x68a62 copies ring bytes 4..71 into R22 body 2..69.
  The intersection is exactly 68 bytes.

| Ring offsets | R26 inner | R22 tag5 inner |
|---|---|---|
| 4..7 | 7..10 | 15..18 |
| 8..9 | 11..12 | 19..20 |
| 10..11 | 13..14 | 21..22 |
| 12..15 | 15..18 | 23..26 |
| 16..63 | 19..66 | 27..74 |
| 64..67 | 67..70 | 75..78 |
| 68..69 | 71..72 | 79..80 |
| 70..71 | 73..74 | 81..82 |

The comparison uses raw bytes (including raw seconds/subseconds), not
normalized floating point, scaled ADC, or wrapper sequence/time. Same
raw origin may have different payloads; do not drop or choose a winner.
Exact matches indicate matching transmitted fields under the reference
layout, not proven independent physical measurements, timestamp
calibration, or permission to erase original records.

## R22 v8 and R28 limitations

Inspected dispatch 0x5a1cc..0x5a1e4 and 0x5a3d4..0x5a428 links
writers 1..6 and queue routine 0x68bec. That routine invokes tag-9
writer 0x68b78 for channel IDs 0..5, with channel 0 emitted directly
and the others buffered. Counters cap at 60; the exhausted-queue
path at 0x68e86..0x68e9a resets the queue and calls tag 4. These
are not proof that tag 8 cannot exist elsewhere or on other firmware.
Public NOOP sensor/configuration material does not establish v8's body.
WHOOP 5.83.0 IPA xref queries for Spectrum Information Packet string
0x109e6f3a0 and SIP upload string 0x109e84190 return no indexed
references; that does not establish absence of an inlined parser.
Type 51/52 remain unconfirmed on physical output. No new layout guessed.

## Integration and validation

Add PIPReferenceOverlap, bounded to 128 retained raw origins by default
(max 512), to existing NativeDeepTelemetry. Counts are only cache coverage;
identical replays do not multiply a pair; contradictory observations in
either route quarantine the key until eviction. Show exact/different/
conflicting and unpaired counts in existing diagnostics. Device switch,
drain reset and bounded archive hydration already instantiate a fresh
NativeDeepTelemetry. No changes to accepted routes, raw archives, metric
confidence/recipes, firmware, or BLE controls. The new route is called
only from the existing validated deep-frame ingestion path.

All four pure-helper XCTest methods passed in an isolated Swift 6.2.1
Linux toolchain package (Swift 5 language mode), 0 failures, using
synthetic data. Tested source blob 8ca51d57bb81b7416d19342f4519b07bb9d56a35,
test blob dc77b22d748dc112ff04c5fa05c43d986a63d004. One additional
native integration test has not run locally. Full iOS/Watch CI and
matching physical R22/R26 paired capture remain required. No personal
capture rows or proprietary binaries included.
