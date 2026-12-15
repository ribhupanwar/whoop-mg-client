# Static firmware load and SLEEPFLAG evidence — 2026-12-13

## Provenance and static mapping

Pinned 50.41.1.0 expanded image SHA-256 74b52a33fa138c1b17a426137f1f21648a83d8d35ddfb00398872327ad8d1e80. Owner ran the read-only full-image map probe from PR #621. It returned one month-table candidate at file 0xc1efc, no truncated calendar matches, and all seven candidate log pointers printable, for runtime-minus-file delta 0x49000. Independent live bounded disassembly corroborates:

- Calendar table bytes at file 0xc1efc match Gregorian ordinary/leap month lengths; absolute literal 0x10aefc minus file offset = 0x49000.
- Reset vector 0x4a4d9 -> file 0x14d8. At 0x14d8..0x14de, literal loads from 0x1520 and 0x1524 yield 0xe000ed08 (VTOR) and 0x49200, store to VTOR and load SP from the vector table. The table is at file 0x200, exactly 0x49200 minus 0x49000. CPACR configuration, barriers, RAM initialization, zeroing and call to file 0x156c follow.
- Exception vectors 0xeb4ed..0xeb56d resolve to file 0xa24ec..0xa256c, whose inspected handlers select MSP/PSP from EXC_RETURN and branch to a common handler. Repeated handler 0x4a541 resolves to file 0x1540. SysTick 0xe1b49 resolves to file 0x98b48, with a bounded call and return.
- Raw literal matches for six reported sleep strings and nine PDAF strings agree with delta. Independently read the pools and executable PC-relative references, not just raw pointer occurrences.

Static link/load relation is strongly corroborated for these code/data anchors: address = file offset + 0x49000. This is not execution on physical hardware, nor a complete section/RAM mapping. Do not set runtime_mapping_verified, manufacturer_authenticity_verified or installation_authorized to true. Preserve original base-zero Ghidra project; a separate correctly based project is needed for complete absolute xrefs and improved function recovery.

## Internal sleep state — executable confirmation

Complete Ghidra base-zero function 0x66bbc (static link address 0xafbbc) reads motion/position inputs and maintains state, counters and 5-/30-element windows. Exact call site 0x58bba in 0x58690 passes output struct +4. 0x59fe0 calls that parent from a larger region whose enclosing function was not recovered by the old import.

File 0x66d1e..0x66d3c independently disassembled: load uint32, clear 0x60000000, conditionally set 0x20000000 from state bit 0 and 0x40000000 from state bit 1. The internal word preserves all other bits. The branch log literals and assigned state values give:

| Internal code | Label | Encoded mask portion |
| --- | --- | --- |
| 0 | WAKE | 0x00000000 |
| 1 | STILL | 0x20000000 |
| 2 | SLEEP | 0x40000000 |
| 3 | UP | 0x60000000 |

Read exact transition strings at file offsets 0x10ad18, 0x10ad84, 0x10adef, 0x10ae5a, 0x10aec3, 0x10af2b. Their literals in the function (0x66ec0, 0x66ed0, 0x66ed8, 0x67064, 0x67074, 0x6707c) correspond to WAKE->STILL, STILL->SLEEP, STILL->WAKE, SLEEP->UP, UP->SLEEP, UP->WAKE. Unknown state fallback at 0x10af92 returns to WAKE. 5/30 windows are counts; their wall-clock cadence is not yet proven. These are coarse states, not REM/deep/light. No thresholds are transplanted.

**Wire mapping remains unverified:** current Python and Swift R18 extract raw inner[73] bits 4-5. The firmware internal mask uses bits 29-30; there may be an intermediate repacking step. Existing handoff claims are not independent proof of that step. Do not relabel R18 or use this internal code for SleepDetect, SleepStager, recovery, or scores until serializer stores and matching-version physical evidence establish the wire mapping.

## PDAF

Complete decompilation at file 0x671c8 (static link 0xb01c8) includes prediction/update, variance and weighted residual/gain calculations and references the PDAF diagnostic strings. Its relation to specific optical/cardio/respiratory metrics, inputs, calibration and consumer reach is still unknown.

## Research implementation

tools/firmware_sleepflag_evidence.py decodes the verified internal word only, and parses the six complete SLEEPFLAG console transition formats to structured research evidence. Does not interpret truncated fragments or claim sleep-stage ground truth. Three synthetic unit tests passed independently; verify repository blob hashes and CI before merge. No changes to production physiological algorithms, BLE, firmware update, raw history or UI.

## Follow-up: tracker parent and rebase boundary

Live xrefs to file 0x671c8 identify three unconditional call sites, 0x63cd0, 0x6427c, 0x64466, all inside file 0x636ec (static link address 0xac6ec). Complete 20,676-character decompilation recovered. It passes arrays of candidate values and associated weights/counts into the PDAF routine in three branches, checks tracker variance for NaN and nonpositive values, and produces an internal status word with conditional masks including 0x1, 0x8, 0x10, 0x100, 0x1000, 0x2000, 0x4000, 0x8000 and 0x10000000. These are internal conditions, not verified R18 wire masks or calibrated physiological measurements. The parent output and serializer remain to be traced.

Live project status still shows imageBase=0 and 1828 functions. A separate raw BinaryLoader import with base 0x49000 and ARM:LE:32:Cortex is needed to recover absolute cross-references without overwriting the original analysis. The bridge exposes read-only firmware project queries, not project creation. No claim of completed rebased analysis or improved clinical accuracy.

## Rebased report V2: completed on the owner PC

Read the complete diagnostic report firmware-rebased-result-v2-20261213-183713-695212.log via the bridge. Report status targeted_report_complete, no analysis timeout warning. ARM:LE:32:Cortex, 2820 recovered functions vs 1828 in the old base-zero analysis (+992, +54.3%). This is an analysis count, not a count of validated physiological algorithms. The Ghidra image-base metadata still reads 00000000; the imported bytes at static mapped base 0x49000 independently hash to the exact pinned expanded image. Thus the earlier seed guard's metadata equality failed despite the mapped image being present. Keep the original project and the security gates unchanged.

Six of eight target queries succeed. 0x14d8 and 0x249ec remain not_found in the function database. The larger caller containing file 0x59fe0 now resolves to static entry 0xa1dd8 (file 0x58dd8); 36294-character decompilation is truncated in this report. Direct Thumb inspection confirms a function prologue at file 0x58dd8. The rebased call site 0xa2fe0 links this parent to 0xa1690, which calls the internal SLEEPFLAG function 0xafbbc at 0xa1bba. Six diagnostic string PARAM references now resolve inside 0xafbbc, and three calls into the PDAF routine 0xb01c8 resolve inside 0xac6ec. All these references are from the rebased report, not raw pointer matches. Full parent decompilation, caller and output-structure-to-wire tracing remain necessary.

### Firmware checksum table evidence

File 0x126f0 initializes a 16-bit rolling checksum to 0xffff and updates it using an indexed ushort lookup at absolute pointer 0x101500 and a right shift of eight bits. With the established static translation this table begins at file 0xb8500. Independently generated the 256-entry little-endian reflected polynomial 0xa001 table and compared bounded Thumb-reader bytes against it at their exact offsets. 500 of 512 distinct bytes match, no mismatch among returned bytes. Missing 12 bytes are at offsets 0xb85a8..0xb85a9, 0xb85c2..0xb85c5, 0xb8642..0xb8643 and 0xb866a..0xb866d; instruction decoding stopped on these data words. This strongly corroborates existing CRC16-MODBUS arithmetic. The current STRAP whoop/crc.py and independent gen5_frame_validation.py already implement it. No checksum algorithm change, and no Format-2 production acceptance: CRC32 peripheral configuration and physical Format-2 captures are still unresolved.

No sensor wire field is promoted from this evidence alone. Manufacturer authenticity, installation authorization and live runtime mapping remain unverified.
