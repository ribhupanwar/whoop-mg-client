# R22 remaining reference writer footprints (2026-12-13)

Reference: pinned expanded image 50.41.1.0 SHA256
74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80.
Offsets below are file offsets or explicitly R22 body-relative (body[0] = inner[13]).
Ghidra read-only decompilation and direct Thumb instruction checks agreed.
Current physical firmware 50.44.1.0 is not assumed equivalent.

* Tag 1, file 0x687ec: tag/subversion stores at 0x687fe/0x68806;
  anchor at body 2, 49 signed i16 deltas at body 6..103
  (0x68814..0x68838; 0xffff8000 lower-bound literal at 0x68878).
  Five u32 signal words at 104..123, three u16 metadata words
  at 124..129, flags at 130..131 (0x6883a..0x68872).
  Body 132..162 not written by this routine.
* Tag 2, file 0x6887c: invokes tag 1 at 0x68886 and overwrites tag.
  Body 132,133 are unsigned input words at output+0x2fc/+0x304
  capped to 255 (0x6888e..0x688aa). Four float32 inputs at
  output+0x25c/+0x260/+0x264/+0x268 are converted with VCVT.U32.F32
  then stored as low u16 at body 134,136,138,140. Body 142..145
  explicitly zeroed by the four-iteration loop (0x688ae..0x688d6).
  Body 146..162 unwritten. No physical units or saturation meaning inferred.
* Tag 4, file 0x689c8: invokes tag 2 at 0x689d4, then writes a
  single u16 from input+0x1a12 both at body 146 and body 126
  (0x689e4..0x689ec); body 150 from input+0x1a16 at 0x689f4.
  Body 148..149 and 151..162 are unwritten by the inspected tag-4
  chain; both regions are preserved independently.
* Tag 5, file 0x689fa: conditional check at 0x68a08..0x68a0e;
  uses the record selected by 0x68eb0 (72-byte stride).
  Copies prefix u32 at body 2, u16 at 6 and 8, anchor bits at 10,
  48 bytes (24 delta positions) at 14..61, suffix u32 at 62,
  u16 at 66, flags at 68 and 69. Direct copy instructions
  0x68a14..0x68a5a. Body 70..162 unwritten by this routine.
  The stored delta positions match existing decoder layout; this
  does not independently establish their physical scale or freshness.

Fallback evidence: tag-3 routine checks both input+0x370 and +0x438
and tail-branches to tag 2 at 0x688fe when both are zero.
Tag-5 routine checks a state byte via 0x68ec4; when not 1,
it tail-branches to tag 4 at 0x68a70. The emitted tag, not a
requested configuration, selects the reader. Dispatch at
0x5a3d4..0x5a428 also links tag writers 6,5,4,3,2,1.
This is static linkage, not a request to change band settings.

Additive native raw comparison via V22ReferenceWireFields and
Gen5V22FirmwareStaticEvidence, already consumed by NativeDeepTelemetry
and its diagnostics summary on PR #627. Preserve raw contradictory
zero/mirror fields and opaque tails; do not reject existing packets
or change generic taggedFields, transport, scoring, or firmware gates.
The standalone Swift 5-language-mode harness compiled the new helper
(with a minimal Gen5V22Record stand-in) and passed 73 assertions on the initial helper; the additional intervening opaque-byte field requires the follow-up local check.
Full native tests and physical R22 emission verification remain pending.
The existing Python R22 static evidence module is not changed here.
