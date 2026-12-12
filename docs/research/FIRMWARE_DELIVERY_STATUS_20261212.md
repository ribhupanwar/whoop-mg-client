# Firmware availability and safe delivery — 2026-12-12

## Observed state
The owner reports that STRAP history sync is working again after a band firmware update. Before/after firmware revisions, update path, timestamps, same-band history coverage and raw transport evidence have not yet been independently verified. Firmware change, reboot and renewed device authorization are competing explanations; do not attribute the recovery to one without evidence. Preserve the functioning band and the current sync implementation.

## Sources and constraints
- Official release article, last published 2026-11-24: https://support.whoop.com/s/article/WHOOP-5-0-MG-Firmware-Release-Notes?language=en_US — the indexed article labels 50.44.1.0 the current public release and describes phased rollout. Direct retrieval during research returned a loading/CSS error shell. No successful direct live fetch is claimed.
- Official update instructions: https://support.whoop.com/s/article/WHOOP-3-0-and-4-0-How-to-Update-Your-Product-s-Firmware
- Public API reference: https://developer.whoop.com/api/ — no documented device firmware availability/download/install API located.
- Community compatibility observations: https://github.com/OpenStrap/edge/issues/673 and https://github.com/OpenStrap/edge#whoop-firmware-compatibility — some 50.43.x devices report successful command replies without history delivery. This does not prove the cause for the owner's device or predict every firmware release.

## This change
Add an explicit foreground comparison of the observed local firmware version to a public current-version label. GET one official article only; no identifiers, health data, credentials, persistent cookies, redirects or background polling. Bound response size and duration; reject missing/ambiguous labels, unrelated article, wrong HTTP status/content type and loading shell. Offer the existing official browser link on failure. Public version comparison is not device eligibility, update authorization, signature verification, or an update recommendation. No package URL is invented or derived from release notes.

## Follow-up: authenticated package delivery and Gen5 wire boundaries
The owner screenshot confirms WHOOP MG firmware 50.44.1.0 with successful history sync on 2026-12-12. Preserve this known-working baseline; the exact internal cause of the previous outage is not established.

Public protocol evidence was inspected directly:
- OpenStrap protocol #85: https://github.com/OpenStrap/protocol/pull/85 — pure Gen5 command builders.
- OpenStrap Edge #703: https://github.com/OpenStrap/edge/pull/703 — developer-gated user-supplied image transfer; no package source or download.
- Edge #781: https://github.com/OpenStrap/edge/pull/781 — unanswered commit persists past screen dismissal.
- NOOP: https://github.com/ryanbr/noop/blob/main/docs/PROTOCOL_UPDATES.md (retrieved blob 8ac13f74497db662440b2cfda47d66c78128b6b1). Wire and image-container facts scoped to 50.42.1.0; no validated installation path, signature or rollback contract.

Added independent STRAP-side authenticated delivery contract and bounded HTTPS binary downloader. The signed manifest is a proposed STRAP integration format, NOT the vendor's decoded manifest format; it requires an independently provisioned trusted signing key and host from a manufacturer-authorized provider. There is no shipped provider, vendor key, image URL or production download invocation. Exact source/target version, model, hardware, expiration, response size and SHA-256 are checked. These checks are not proof of the band's boot signature. No image has been downloaded.

Added isolated Gen5 packet preparation and strict correlated response classification using the cited public references; no BLE sender, command guard modifications, transfer coordinator binding or live installation. Successful commit acknowledgement is image acceptance only, not proof of boot or sync. Hardware installation remains blocked. The current Device Settings screen explicitly distinguishes package download and hardware installation readiness. Regression tests added; not run locally.

Fresh 5.83.0 Ghidra/IPA inspection could not run because the STRAP-PC tunnel is offline. No new decrypted IPA finding is claimed.

## Remaining gates (not implemented)
1. Authorized model-specific availability and package delivery interface, verified against actual hardware revision and firmware revision.
2. Manufacturer-trusted package signature validation, authenticated metadata and bounded download with integrity, size and version checks; no third-party binary mirrors or entitlement bypass.
3. Independent device-transport and interruption validation; preserve history backup, exclusive transport, battery/compatibility checks, fail closed on uncertain commit and verify the same device with fresh durable records after reboot.
4. Test on a dedicated spare device before enabling hardware installation. No automatic flashing, downgrade, erase or entitlement manipulation. Existing local simulator and draft #580 remain separate.

Native tests and physical validation required. The STRAP-PC tunnel was offline during this change. No BLE, sync, physiological algorithm or firmware write changes.

## Connected PC follow-up — WHOOP 5.83.0 build 805928

STRAP-PC v1.3.0 and Ghidra 12.2 connected. Reused the read-only existing project (210,741 functions), main ARM64 binary SHA-256 `c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e`. This supersedes the earlier connectivity blocker, but does not establish OTA availability.

Direct 5.83.0 evidence:
- All 6,753 ZIP member names were paged through. `WhoopFirmwareUpdate_WhoopFirmwareUpdate.bundle/LocalizedStrings/en/WhoopFirmwareUpdateStrings.strings` (3,280 bytes) and `WhoopLocalNotifications_WhoopLocalNotifications.bundle/LocalizedStrings/en/WhoopFirmwareUpdateNotificationsStrings.strings` (1,104 bytes) exist under Payload/Whoop.app. Contents not read. Root members StartFirmwareLoad, LoadFirmwareData and ProcessFirmwareImage are each 20 bytes; their names and sizes alone establish neither firmware image nor executable command semantics.
- Ghidra exact-name decompilation of `gFirmwareUpdateStrapBatteryMin`, entry `0x101c1c2cc`, returned `0x14` (20). This agrees with the published initial charge guidance. The official support guide separately recommends charging to at least 50% before retrying. The independent STRAP lab retains its more conservative threshold and no write capability.
- Exact-name lookups for startFirmwareImageTransfer, processFirmwareImage, transferFirmwareImageChunk and verifyFirmwareImage did not resolve; these may be enum cases, inlined functions or stripped/mangled names rather than callable function symbols.

Older repository evidence is useful solely as a search index, not as current address or transport proof: docs/research/whoop_5802/strings_5802.json records FirmwareUpdatesInteractor.swift, GenericFirmwareUpdateProcess.swift, Publisher+waitForDeviceToDisconnect.swift and Publisher+processFirmwareImage.swift. docs/research/phase17/ghidra_ui_strings.json records a firmware_updates_cache name and a transfer publisher source path. Relocate in 5.83.0 instead of reusing old addresses.

The current bridge has inventory and exact function/address/xref access, but no general symbol/string enumeration or allowed IPA localization read. A local operator should export a bounded, read-only firmware-specific symbol/string index (addresses, enclosing function and non-secret metadata only) from the pinned project; use it to follow the availability, package validation and update lifecycle. Do not export credentials, signing keys, private account identifiers or unredacted signed URLs. No authorized package source was established, and no image was downloaded or flashed. Do not infer an entitlement or manufacture a package from an app resource.

Official public guide: https://support.whoop.com/s/article/WHOOP-3-0-and-4-0-How-to-Update-Your-Product-s-Firmware . OpenStrap release notes https://github.com/OpenStrap/edge/releases describe a user-supplied-image installer, explicitly not providing or downloading images. That implementation does not resolve authorized delivery. Keep manufacturer trust, exact hardware compatibility, fresh session evidence, exclusive transport and physical spare-device acceptance as release gates. No changes to the known-working band.

### Second connected follow-up: exact-address search bootstrap

- Current 5.83.0 `gCurrentFirmwareFilename` at `0x101c1c044` decompiles to an Objective-C bridge of a Swift string constant. Its contents were not readable via the current bridge. It is a filename accessor, not evidence of an OTA URL. Both this accessor and the battery-minimum function had two direct DATA references; no executable caller was resolved through those references. Exact-name retryFirmwareUpdate returned not_found; queries for getFirmwareUpdatesInteractor and firmwareUpdatesStatusPublisher encountered bridge errors.
- Older 5.80.2 string inventory additionally identifies `FirmwareUpdatesAPIService.swift`, `FirmwareUpdatesRepository.swift`, `checkForFirmwareUpdate(whoopDeviceDescriptor:whoopDeviceInformation:)`, `getFirmwareUpdateImage`, `FirmwareArchive`, `WhoopZipArchive`, and the result-reporting method. These are search leads, not relocated addresses or proof of 5.83.0 authorization, API requests, package format or authentication.
- Official release notes document staged rollouts; official update guide documents Internet download and device-specific availability. OpenStrap Edge expressly requires a user-supplied image and provides no download source. Neither supplies a manufacturer-authorized third-party OTA interface.

Added `tools/ghidra/StrapFirmwareIndex5830.java`. This manually run, read-only Ghidra 12.2 script checks the exact executable SHA-256; scans fixed firmware terms in existing symbols and defined strings; outputs only term labels, addresses, bounded direct/one-hop xrefs and containing function entry points. No raw strings, code, URLs, credentials or device data are exported. Bounded scan, capped results and completeness flags; no program mutation, network or BLE operations. The script creates one new local report at `C:/STRAP-MCP/diagnostics/firmware-ghidra-index-5830.log` and refuses to overwrite it.

Local execution (not remotely available through the present bridge):
1. Open the already analyzed Whoop program for 5.83.0 in Ghidra CodeBrowser; do not re-import or reanalyze.
2. Download the Java script from this branch and place it in a Ghidra script directory (or add the directory in Script Manager).
3. In Window > Script Manager, refresh, select StrapFirmwareIndex5830.java and Run. If a prior report exists, preserve/rename it locally before rerunning; never replace it automatically.
4. The existing diagnostics reader can then retrieve the report in bounded windows. Use the containing function entry points to inspect specific functions with the bridge's existing read-only decompiler. Review provenance and authorization before any production integration.

The source was added and reviewed against documented Ghidra APIs; it has not been compiled or executed in Ghidra because the connected bridge exposes no script execution. No new live firmware source or installation success is claimed. No UI, BLE or algorithm changes in this follow-up. Do not interpret older firmware-specific community packet layouts as proof of compatibility with 50.44.1.0.

### Owner-generated 5.83.0 address index

The owner successfully ran StrapFirmwareIndex5830.java and supplied firmware-ghidra-index-5830.log. The reported program SHA-256 matches the pinned binary, and the scan reports 210,741 functions, symbols_complete=true and strings_complete=true. The interactor term was capped; the scan covers defined strings and symbols, not every encoded string or indirect runtime call.

Executable function entries located by the index:
- checkForFirmwareUpdate: 0x1000394d0.
- FirmwareUpdatesInteractor matching symbol: 0x10049ac34.
- gCurrentFirmwareFilename: 0x101c1c044.
- gFirmwareUpdateStrapBatteryMin: 0x101c1c2cc.

Representative metadata addresses (not executable entry points):
- FirmwareUpdatesAPIService: 0x10bbe2c78.
- FirmwareUpdatesRepository: 0x10bbe39b0.
- FirmwareArchive: 0x10bbe2d30.
- GenericFirmwareUpdateProcess: 0x10bbe2dc0.
- HarvardFirmwareUpdateProcess: 0x10bbe3038.

Defined string matches include startFirmwareImageTransfer at 0x109e6e1b0, transferFirmwareImage at 0x109e6e190, verifyFirmwareImage at 0x109e6e170, and processFirmwareImage at 0x109e02940 and 0x109e6e800. These are not demonstrated command payloads or callable functions.

No defined symbol/string matches were reported for getFirmwareUpdateImage, reportFirmwareUpdateResult, WhoopZipArchive or firmware_updates_cache. This is not proof of absence from executable behavior. Older-version names must not be substituted as current implementations.

Connected follow-up: direct decompilation at both newly located function entries, exact-name checkForFirmwareUpdate and its cross-reference query returned bridge execution errors. The pinned project remains reported ready and the prior analysis job complete. The owner may still have CodeBrowser open; a project lock is a hypothesis, not an established cause. Close only the local Ghidra project/CodeBrowser before repeating read-only headless queries. No new authorized provider, package download, firmware writer or physical update has been established. No firmware or algorithm code changed in this documentation update.

### Successful remote decompilation: Gen3 stub versus current interactor

Remote Ghidra queries succeeded again after the owner was asked to close the GUI. No project-lock diagnosis is asserted.

- 0x1000394d0 resolves to WHPApp::checkForFirmwareUpdateGen3. The body returns without an update when its feature flag test fails; otherwise it logs a deprecated-method message and returns. It is not the current Gen5 firmware availability or download implementation.
- 0x10049ac34 resolves to WHPAppDelegate::startFirmwareUpdatesInteractor, forwarding to 0x10049ab6c.
- 0x10049ab6c reads the primaryWhoopStrap reference, performs Swift runtime/type-related calls and invokes a function indirectly through a table. This is initialization/dispatch evidence, not a resolved request endpoint or installer.
- 0x10009f690 uses swift_getTypeByMangledNameInContext2, so following that call is type resolution, not firmware download. Metadata references queried near APIService/Repository/GenericFirmwareUpdateProcess are DATA references only and do not identify callable methods.

Added tools/ghidra/StrapFirmwareMethodIndex5830.java to resolve the next analysis layer. It validates the pinned executable SHA-256 and exact class name through Swift context-descriptor relative pointers. It examines only bounded aligned neighborhoods around the owner-provided metadata references; reads the non-generic class descriptor layout documented in Swift ABI Metadata.h and MetadataValues.h; validates vtable/override counts and executable function entry points; and exports only fixed labels, addresses, bounded call graph and code cross-references. Generic or unsupported layouts and unresolved pointers are reported, not guessed. It does not export raw data, credentials, URLs, code, firmware images or device data. Run locally from the existing Ghidra CodeBrowser Script Manager. Output: C:/STRAP-MCP/diagnostics/firmware-method-index-5830.log.

Sources: https://github.com/swiftlang/swift/blob/main/include/swift/ABI/Metadata.h and https://github.com/swiftlang/swift/blob/main/include/swift/ABI/MetadataValues.h. The new Java source has not been compiled or run; actual results depend on the target compiler layout and available Ghidra references. The earlier successful address report does not prove this script's output or resolve an authorized provider. No UI, firmware transport, algorithm or device changes in this research follow-up; manufacturer authorization and physical installation remain blocked.

### Owner-run method-index result — unresolved

The supplied firmware-method-index-5830.log reports the expected SHA-256 and 210,741 functions. All seven targeted classes returned descriptor_not_resolved; expanded_functions=0. The Java script executed but failed to recover class descriptors; this is a research-tool failure, not proof the methods are absent. One unverified explanation is that the Ghidra scanner excludes metadata in executable-mapped memory blocks, or its seed neighborhoods are not actual descriptors. A subsequent remote cross-reference read failed, and the bridge does not support raw Mach-O section reads or arbitrary local Python execution.

Prepared a separate, owner-run Python Mach-O reader (strap_swift_firmware_index.py, delivered as a conversation attachment, not a committed repository source in this update). It uses the direct Swift type-reference table rather than guessing class addresses. It validates the SHA-256 and executable size, parses the Mach-O section mappings and exact class/module names, and only reports candidate executable addresses from non-generic supported descriptors; it also includes a bounded neighborhood fallback for the earlier report's addresses. Indirect/tagged pointers, unsupported layouts and non-code pointers are not guessed. Output is a new firmware-swift-abi-index-5830.log, containing only labels, addresses and scan statistics. No network, credentials, firmware extraction or device operation. Python compilation and seven synthetic tests passed (direct signed relative pointers, async/non-code exclusion, generic skip, module mismatch, oversized vtable, indirect skip, fallback, invalid header). Actual IPA scan has not run. Source SHA-256: 87e58656fe0c240ede607e9f06952732c17e9d615c6af3be9f04a5cb44bc37dc.

References: Swift ABI TargetTypeMetadataRecord, TargetTypeContextDescriptor, TargetClassDescriptor and MethodDescriptor definitions in https://github.com/swiftlang/swift/blob/main/include/swift/ABI/Metadata.h and https://github.com/swiftlang/swift/blob/main/include/swift/ABI/MetadataValues.h. The new scan is still research, not validated OTA behavior. Manufacturer-authorized package delivery and physical installation remain unresolved. No BLE, UI, algorithm or band changes.

### Owner-run Mach-O Swift ABI index — six classes resolved

Read firmware-swift-abi-index-5830.log directly through STRAP-PC diagnostics. Complete report: 3,985 bytes, SHA-256 b3e5e762249d794c27c6514a1a0401a64b1e004aa6d382bde0f1f451831694dd. The executable SHA-256 matches the pinned 5.83.0 main binary. The reader enumerated 31,498 __swift5_types records and 21 __swift5_types2 records (31,519 total). This succeeds where the earlier seed-neighborhood Java descriptor search recovered no classes.

The report identifies six non-generic classes with the expected module. These are static candidate VAs, not yet decompiled method identities:

| Class | Class descriptor | Metadata accessor candidate | Method / override candidates |
|---|---|---|---|
| FirmwareUpdatesAPIService | 0x10aa1bb38 | 0x106658874 | None (vtable count 1) |
| FirmwareUpdatesRepository | Unresolved | — | — |
| FirmwareArchive | 0x10aa1bd74 | 0x10665c5dc | slot 2: 0x10665c308 |
| GenericFirmwareUpdateProcess | 0x10aa1bddc | 0x106661400 | slots 4, 11, 12, 13: 0x10665d48c, 0x10665e068, 0x10665e988, 0x106660c68 |
| HarvardFirmwareUpdateProcess | 0x10aa1c278 | 0x1066a9c60 | override slots 0, 1: 0x1066a8784, 0x1066a8f60 |
| FirmwareUpdatesInteractor | 0x10aa1b8e8 | 0x1066525c8 | slot 16: 0x106650ffc |
| FirmwareUpdateStatusPublisher | 0x10aa1b604 | 0x10664a070 | slot 0: 0x106646aa4 |

Nine candidate methods (seven regular and two overrides) plus six metadata accessors. Final/static/inlined methods, unsupported method descriptors and indirect dispatch are not recovered by this scan. No matching repository record is not proof that the repository is absent. APIService has a verified-by-parser class descriptor but no qualifying method entry, so a downloader has not been resolved.

Attempted remote decompilation of the archive method and all four generic-process candidates. Each returned the same bridge execution error, as did the previously successful gFirmwareUpdateStrapBatteryMin query. Ghidra status still reports ready, the pinned project hash matches and the previous job is complete. This suggests a general decompiler-access issue, not five proven invalid candidate addresses. A GUI project lock remains only a hypothesis; inspect/close the local CodeBrowser if it is still open and restore normal headless access before interpreting any candidate. No fresh full analysis requested.

No firmware URL or manufacturer-authorized delivery contract recovered; no image downloaded, no physical installation, no change to UI, BLE, sync, algorithms or device. Record the addresses for subsequent read-only decompilation rather than implementing an unverified OTA writer.
