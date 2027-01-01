# R18 status-word provenance: four-state SLEEPFLAG, not general sport classification

2026-12-15 IST. Research-only #641, follow-up to 7f6a941b. Fresh live STRAP-PC inventory reports saved_image_matches=true for the 1,734,960-byte expanded 50.41.1.0 reference, SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Bounded Thumb reads, indexed Ghidra decompilation of 0x58690/0x66bbc/0x60314/0x636ec/0x64514, literal byte inspection and selected xrefs. No whole-image scan or new APK/IPA analysis. File offsets are not runtime instruction addresses; reference static flash offset 0x49000 is used only for corroborated literal strings. Installed 50.44.1.0 equivalence and firmware authenticity not established.

## 1. Exact source of the two-bit R18 state group

0x589ca..0x589ce loads signal-processing result +0xa3c into output+4. 0x58bb8 sets r1=output+4, then 0x58bba calls 0x66bbc. Full Ghidra decompilation of the latter reveals a four-state update machine and actual output write. The terminal instruction window independently confirms:
- 0x66d1e..0x66d24 clears word bits 29 and 30 using BIC 0x60000000, preserving other bits.
- 0x66d26..0x66d3c reads state byte, maps its bit 0 to word bit 29 and bit 1 to word bit 30.
- 0x4f310..0x4f312 serializes output+4 at complete-frame+0x20, so the four-state code resides in R18 inner byte 27 bits 5 and 6.
- 0x58bcc..0x58be4 extracts those two bits into a separate stored state when the inspected fallback gate is clear; otherwise an already held value is used. 0x4f414..0x4f420 masks output+0x20a and packs it into inner byte 73 bits 4..5. Do not enforce a universal equality between the two fields.

## 2. Actual state names independently verified from diagnostic strings

The literal pools at 0x66ea4..0x66edc and 0x67060..0x67088 include diagnostic format pointers. Direct byte inspection at aligned file offsets and removal of the leading byte when a string starts at an odd offset gives these exact state-transition fragments, matching case assignments and conditional log calls in the decompiled switch:

| Source code | Target code | Diagnostic string file offset | Transition |
|---|---|---|---|
| 0 | 1 | 0x10ad1f | WAKE -> STILL |
| 1 | 2 | 0x10ad8b | STILL -> SLEEP |
| 1 | 0 | 0x10adf6 | STILL -> WAKE |
| 2 | 3 | 0x10ae61 | SLEEP -> UP |
| 3 | 2 | 0x10aeca | UP -> SLEEP |
| 3 | 0 | 0x10af32 | UP -> WAKE |

All six begin SLEEPFLAG. The invalid-state fallback string at 0x10af99 explicitly names WAKE. This proves a reference sleep/motion-state namespace (0 WAKE, 1 STILL, 2 SLEEP, 3 UP), not a four-class general sport classifier, a sleep-stage classifier, or a workout-start/end decision. Do not interpret UP as a verified activity class or assign physiological stage labels. Source routine compares one input float against literal 0.03, derives position-change flags from ordering of three float inputs, maintains 30-entry histories and computes short/long statistics over 5 and 30 entries. Constants 0.04/0.025/0.3 were independently read from literal words 0x66eb8/0x66ecc/0x66ee0. These are internal reference thresholds, not newly verified physical motion units or time durations. No changes to STRAP sleep detection.

## 3. Separate status word at inner 28..31

0x4f314..0x4f316 serializes output+8 into full-frame+0x24. Fresh 0x58bfe..0x58c22 ORs low four bits from context+0x4b4 into the existing output word. On nonzero context+0xef8 branch, calls 0x64514 at 0x58c14, ORs return byte into word bits 8..15, sets bit 7. 0x64514 has a single indexed unconditional-call xref at 0x58c14 in this bounded query; reads float via literal 0x64568 = 0x100ae914. For ordinary finite input it returns zero when <=0; otherwise clamps to 30..210 (upper float literal at 0x6456c = 0x43520000), adds 0.5 and converts to unsigned integer. This is a scalar candidate inserted into the inner-byte-29 position, not a direct general sport-ID assignment. Existing bits are ORed, not overwritten; no universal packet range claimed without reaching-definition proof. Exact physiological source of the float at 0x100ae914 remains unresolved; Ghidra RAM xref request failed. 
On alternate path 0x58d10..0x58d36 conditionally sets bit 7 from signal result+0xb4f and ORs bytes +0xb4c/+0xb4d/+0xb4e into the three high byte positions. Complete 0x60314 and 0x636ec decompilations qualify upstream result construction: +0xb4c copies a rounded current output scalar, +0xb4d/+0xb4e are two scaled float-derived values (factor literal 60 at 0x63e68), +0xb4f is a condition flag involving selected float values. The third byte is conditionally written. These are intermediate result fields; physical meaning, temporal association and complete ownership remain unqualified. Do not interpret the ORed status word as a final sport ID. R18 inner 32 is copied from output+0 (0x4f318..0x4f31a), independently traced through 0x589c4..0x589c8 to result+0xa41; its complete semantic source remains open.

## 4. Step selection and verification

Reference step selection is independently reconfirmed at 0x58a92..0x58abe and 0x4f336..0x4f366: output+0x454 selects software result+0x456 versus hardware step word; reference override byte at inner 56 takes 0x10 on selected branch. Hardware gait is the existing limited namespace. No new step-scale or sport mapping. Fresh host arithmetic checks cover all 4 state codes x all 256 high-byte combinations (1024/1024), preserving all unrelated bits and recovering the exact state from bits 29..30. Twelve finite synthetic scalar boundary examples reproduce the clamped/rounded quantizer. Not device execution or accuracy data. Existing decoder/physiology algorithms unchanged.

## Disposition

New concrete evidence: the actual named producer of inner byte 27 bits 5..6 is SLEEPFLAG, and related state appears conditionally in inner 73 bits 4..5. This rules out that field as the missing 45-way sports label. A distinct scalar/status-word branch and its quantization have also been narrowed. No new R19/R24/R25/R28 serializer or original sports classifier recovered. Do not promote reference sleep flags into a new sleep algorithm; no raw binary, personal capture, firmware modification, native CI, #640 changes or production changes. Keep #641 draft. Remaining original-inference research requires distinct unresolved payload/model evidence or source-attributed time-aligned sensor/automatic-label observations rather than repeated sync and state decoding.
