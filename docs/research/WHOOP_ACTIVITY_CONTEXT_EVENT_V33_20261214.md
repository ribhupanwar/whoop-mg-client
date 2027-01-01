# V33 — firmware context event and acquisition-copy provenance

Scope: trace the original WHOOP whole-workout/sport producer rather than fit another independent classifier. No live band connection, device command, firmware change, vendor model export, new activity algorithm or production code change.

## Fresh firmware reads

Pinned expanded reference firmware 50.41.1.0 SHA256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Addresses below are file offsets; installed 50.44.1.0 equivalence and live memory mapping are not established.

- 0x47380..0x4738e calls 0x983d4 twice with second arguments 0x4a and 0x61. Fresh Thumb at 0x983d4 shows event-ID range validation, object index validation and an indexed bit-mask OR/store using eight-byte slots. This supports the subscription/registration interpretation, not a sport enum or callback execution proof.
- At 0x473b4..0x473c8 the handler loads a halfword from its second argument, keeps that argument in r5 and branches on IDs 1 and 0x4a. The 0x4a branch at 0x47414 reaches state-dependent paths. At 0x47482..0x47486 it stores the word at r5+4 through the PC-relative literal pointer. At 0x4748a it sets the local object byte +0x218. A retained literal report identifies the pointer-slot literal 0x1009213c at 0x4754c and again at 0x479bc. The upstream publisher of event 0x4a and initialization of its payload object remain unidentified. The nearby counters 0x27 and 0x12c are not verified workout timing thresholds.
- At 0x476d8..0x476de it reads the context pointer from that slot and calls 0x1ea0 with context+0x1c. Fresh 0x1ea0 disassembly reads a global state byte; only when the byte equals 4 does it branch to 0x7782c, otherwise it returns 2.
- 0x7782c..0x77840 checks a nonnull destination, sets the source from a literal, sets length 0x1bc (444), calls 0x400 and returns 0; null returns 4. Fresh complete Ghidra function at 0x400 (page SHA256 not independently recorded) establishes a copy from the second argument to the first. Thus the successful transfer covers context offsets [0x1c, 0x1d8), **not** the class byte at +0x1a15. Do not mistake a bulk sensor-input copy for a writer of the class field.
- At 0x476e4..0x476fa the code reloads context, stores the local +0x21b byte to context+0x1a40, then conditionally calls 0x58dd8 depending on local byte +0x219. That processing-call route corroborates the previous producer trace. Neither +0x1a40 nor the 444-byte copy supplies a proved writer of +0x1a15.

The retained rebased function report for 0x58dd8 (entry 0x000a1dd8) also shows a conditional whole-context copy of 0x1a44 bytes and subsequent copy of the input region at +0x1c into the output at +0x44. The whole-context copy is a possible propagation path, not proof of where the class field originates. A fresh 0x60314 decompilation also shows a separate feature/output structure of 0xb50 bytes and returns a rounded byte, but no link from that output to the context +0x1a15 field is established in this pass.

## IPA and retained report boundary

A focused live Ghidra xref for WhoopHome.ActivityDetectedModel descriptor 0x10aa578b0 failed. The newly present owner-generated ipa-packet-consumer-trace-5830.log (8125 bytes, pinned 5.83.0 executable hash) identifies an indexed research-data upload wrapper at 0x101c4552c and status packet persistence wrappers at 0x100040a3c / 0x100040a44. Those are transport/storage leads, not evidence that research uploads contain the general activity classifier or that the server assigns sport IDs. The report explicitly does not establish packet semantics or absence.

The firmware xref at 0x473b4 returned no references in the base-zero project. The slot xref query at 0x1009213c failed and a later function query returned busy. These results cannot exclude indirect event publishers. V32's physical transitions evidence and unexecuted local IPA WAD scanner remain separate; no additional physical replay was conducted.

## Next concrete target

Find construction and publication of event 0x4a payloads, then resolve the allocation/initialization and writes reachable through their context pointer, including whole-structure copies and indirect calls. On the IPA side obtain original WAD consumer call-chain evidence, not just DTO fields. Do not identify R18 inner[55] as a general sport ID or adopt arbitrary start/end rules. No general classifier producer, per-sport labels, exact workout boundaries or current runtime deployment location have yet been recovered. No new accuracy claim, no production changes and no test execution applicable to this documentation-only update. Keep research draft.
