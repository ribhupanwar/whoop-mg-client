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
