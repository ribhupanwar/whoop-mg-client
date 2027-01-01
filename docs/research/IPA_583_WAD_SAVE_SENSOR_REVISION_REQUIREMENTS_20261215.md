# WHOOP 5.83.0 — WAD save and sensor upload-readiness requirements

2026-12-15 IST. New local read-only analysis of owner-provided 218,610,240-byte executable, independently rehashed SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Actual Mach-O section reads, aligned branch and adjacent ADRP/ADD census, LLVM ARM64 disassembly with original virtual addresses. This is separate from independent STRAP classifier #640. No new firmware disassembly, vendor service request, vendor code execution, credential use, physical capture, or production changes.

## 1. Explicit WAD save feature and executable discriminator

ProcessNowFeature nominal descriptor 0x10a985814, field descriptor 0x10acf8408, 12 enum field records. Reflection order index 9 is saveWADActivity, 10 ecgProduction, 11 ecgClinical. Actual description routine 0x101c5df50 loads byte jump table at 0x109925c20, base 0x101c5df8c. Index 9 jumps to 0x101c5dfec, constructs String from exact literal 0x109e85ac0 = "WAD Activity Save"; index 10/11 take separate ECG labels. This independently qualifies runtime feature discriminator 9. It is an internal feature enum, not a sport ID or wire revision.

## 2. Actual shared upload-readiness selection

In 0x101c5eef0, 0x101c5ef2c reads feature byte from supplied metadata. 0x101c5ef34..0x101c5ef60 distinguish cases 10 and 11; all other cases including 9 select packed requirement 0x1f0. At 0x101c5ef74 direct call to 0x101c26fb0 with w0=0x1f0, w1=0 for case 9; 0x101c5ef78 constructs the same packed requirement and at 0x101c5ef9c tail-calls the helper with w1=1. This is not a WAD-exclusive policy; many non-ECG features use it. Helper 0x101c26fb0 calls 0x101c265a0 at 0x101c270bc and tests packed high byte against 0x100 at 0x101c270c4. The selected branch passes the resulting collection and supplied inputs into 0x101c2878c and iterates results. Complete dictionary key/timestamp selection semantics not yet independently qualified.

Independent descriptive routine 0x101c5de84 performs identical feature selection, invokes 0x101c5ddcc at 0x101c5df14. The latter tests high byte against 0x100; matching path constructs exact literal 0x109e85be0 "All Must Upload through target date: ", alternate literal 0x109e85c10 "One Must Upload through target date: ". Calls 0x101c267e0 to stringify selected requirements. This corroborates policy meaning rather than treating packed word as a sport label. Actual applicability depends on available sources and runtime branches; not an assertion every revision must physically exist or every case requires a distinct network operation.

## 3. Exact requirement list, interpreted with executable revision names

0x101c265a0 extracts bits 4..7 with UBFX at 0x101c265bc. For packed 0x1f0 nibble 15 it calls 0x1018a34d0 at 0x101c26684; helper returns static array 0x10b53e110. Count at +0x10 = 8; capacity word at +0x18 = 16; exact element bytes at +0x20: 00 03 06 07 0a 0b 0c 0d. It copies the array elements, appends additional static one-element array at 0x10b59abb8 (count 1, element 0x80) via 0x101c544b4. The append helper reads count, copies byte elements and updates count.

0x101c267e0 calls that same requirement-list routine; it iterates each element. Nonnegative bytes are passed to 0x1018a321c, which uses byte jump table 0x1098d2650, base 0x1018a3244, and returns Swift small strings. Actual selected branch constants yield the following:
| Internal element | Revision name |
|---|---|
| 0 | R9 |
| 3 | R12 |
| 6 | R18 |
| 7 | R19 |
| 10 | R22 |
| 11 | R24 |
| 12 | R25 |
| 13 | R26 |

Special signed byte 0x80 is masked with 0x7f at 0x101c26850 and described via generic String(describing:) import 0x1096f9860, metadata 0x10b53a4c0; the static descriptor pointer resolves 0x10a9764b0 PacketTypeIdentifier with five reflected cases processedData/consoleLog/events/dataSettings/rawData. This is a separate packet-type requirement, apparently case 0 processedData, not revision R128 or sport ID. Its exact wire encoding, concrete runtime records and reachability remain to be qualified. R21 and R28 are not listed in this particular common readiness policy. This does not exclude either as additional or opportunistic classifier inputs.

## 4. Forced upload and historical-pull evidence

Actual adjacent ARM64 address-construction references:
- 0x101c5fac4 owner, 0x101c5fc28 reads feature byte, calls the verified description at 0x101c5fc30 and identical requirement-formatting helper at 0x101c5fcb0. 0x101c5ffb0/4 references "[ProcessNowReadyToUploadTrigger] Firing forced upload trigger for this feature: ".
- 0x101c5f884 owner at 0x101c5f978/7c references received strap sensor data up to target date; 0x101c605b0 owner at 0x101c60a78/7c references just uploaded metrics timestamp.
- 0x101c60c5c at 0x101c60d50/54 references historical-pull attempt for feature; 0x101c61434 at 0x101c61808/0c references already uploaded metrics timestamp.
- HistoricalDataManager 0x1004a7414 at 0x1004a7450/54 references forced backend metrics upload; 0x1004a7a68 at 0x1004a7a84 calls 0x1004a59e0 with w0=1 before referencing historical-pull log at 0x1004a7a88/8c. Exact downstream call semantics not inferred solely from logs.
These are new positive executable references to processing-readiness and upload-related routines; not proof of a live WAD event or a recovered cloud inference function.

## 5. Interpretation and next gate

Prior #640 V71-V75 verifies stored sensor packet concatenation, generic interval submission lacking numeric sportId, and separate upload routing of biometric, research, IMU, optical and other revision groups. Prior #641 establishes general prediction retrieval and numeric ID decode. New evidence narrows the WAD-save-related upload readiness policy to R9/R12/R18/R19/R22/R24/R25/R26 and an additional tagged packet-type requirement. The list is shared, not the exact classifier feature vector. It does not imply R24 contains a sport ID, R22 contains a 45-way decision, or R21/R28 are unused by the prediction service. Reference firmware R18 gait byte is a limited namespace, not general sport ID. Next discriminating targets: qualify PacketTypeIdentifier case wire mapping and the unresolved R19/R24/R25 content; identify actual reaching definitions in authorized retained packet data before/after independently labeled ordinary workouts; distinguish WAD save processing from original detection and prediction. Current paired target-class sensor coverage is inadequate, installed firmware parity not validated, and cloud model remains unrecovered.

No new firmware binary access succeeded in this turn; original PC tunnel state not reverified. Local static IPA analysis succeeded using an isolated temporary ELF wrapper for LLVM disassembly after an existing scratch file was unwritable. No private model weights, vendor executable, or personal data committed. No native CI run, production code, #640, BLE, physiology, scoring, thresholds, or persistence changes. Keep #641 draft.
