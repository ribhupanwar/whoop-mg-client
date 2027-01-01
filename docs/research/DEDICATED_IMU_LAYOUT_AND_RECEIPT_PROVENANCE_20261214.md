# Dedicated IMU layout hypotheses and receipt provenance

2026-12-14. The public NOOP sensor protocol identifies complete-frame
count positions 24/26 and sample start 28 (inner 16/18/20). Its current
documentation explicitly leaves signedness, scale, cadence, timestamp and
matching device output unconfirmed. The Rust poop 0.0.2 reader likewise
keeps raw u16 words; see:

- https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_SENSORS.md
- https://docs.rs/crate/poop/0.0.2

An earlier unqualified alternate report uses inner 20/22/24. Read-only
Ghidra queries in the pinned WHOOP 5.83.0 project establish eight indexed
data references to IMUPacket descriptor 0x10a978bb8, not a decoder call
chain. Executable address 0x10192ede4 has a single imported data reference
at 0x10d2aecec and no indexed function or direct call. Further descriptor
references at 0x10a978bd8/0x10a978bf4, 0x10b54cc20, 0x1098e04f0 and
0x10af23fc0 do not establish the count positions. The firmware R21 writer
family is not evidence for the separate Type 51/52 layouts. No new
dedicated stream producer or client parser was qualified in this pass.

Independent CRC16 and CRC32 validation of two 12,000-byte log prefixes:
firmware-imu-research.log contained one complete Type43/R21 frame;
post-firmware-research.log contained ten Type40 frames. No CRC/length
rejects or unconsumed data-characteristic bytes in those bounded prefixes.
No Type51/52 observed. These are not full capture censuses.

## Practical correction

Existing BandLink calls recordDecoded with the phone Date() as
rawIMUUnix for both dedicated packet types. This conflates receipt and
acquisition time, including historical Type52. Route counts now remain
unchanged while a new optional diagnostic section stores the explicitly
labelled phone receipt time separately per packet type. This does not
retroactively identify or repair acquisition timestamps in older exports.

At the existing CRC-validated data-characteristic parsed-inner boundary,
compare both hypotheses independently using bounded exact aligned spans.
Record primary-only, alternate-only, both, or neither per packet type.
A constructed 32-byte inner with count A=2 at 16 and A=1 at 20 fits both
hypotheses, demonstrating that exact span agreement alone does not prove
a layout. No alternate decoding or automatic selection is introduced;
the existing DedicatedIMURawRecord reader and acceptance policy remain
unchanged. No inferred timestamps, signedness, calibration, sensor metric,
ACK or firmware-operation changes. Raw archives remain untouched.

Three isolated Swift 6.2.1 XCTest cases passed again, zero failures,
source blob 24861ed954c1fb42c43c33532e73fb29246fb156, test blob
01b9f83b440340e2f09e356ae9694aeef686f8f6. Includes competing matches,
wrong routes, malformed counts and bounded lengths, and Codable receipt
round trip. Added native integration test for receipt provenance,
characteristic scoping and legacy decoding; full native execution
and genuine physical Type51/52 capture remain required.
