# Authorized firmware installation coordinator — 2026-12-13

## Evidence and scope

The official WHOOP 5.0/MG article published November 24, 2026 lists 50.44.1.0. The official update guide describes downloading/installing in the WHOOP app. The public developer API does not document a firmware offer or download API. OpenStrap Edge's public installer requires a user-supplied file and does not provide one. Public references:
- https://support.whoop.com/s/article/WHOOP-5-0-MG-Firmware-Release-Notes?language=en_US
- https://support.whoop.com/s/article/WHOOP-3-0-and-4-0-How-to-Update-Your-Product-s-Firmware
- https://developer.whoop.com/api/
- https://github.com/OpenStrap/edge/blob/38bbeb39e7e1ee37938c3e6503d3aed87be4c277/lib/ble/firmware_flash.dart (AGPL-3.0; independently adapted stage/verify/explicit-commit, exclusive lease and no blind retry lifecycle principles; no Dart code copied).

STRAP-PC v1.3.0 and Ghidra 12.2 verified ready; reused pinned WHOOP 5.83.0 build 805928, SHA-256 c2c49c27a2cf53bebeeed9a19b18ef87f7ed5e48500f1c8adf6672bcc691d31e. Read-only decompilation:
- FirmwareArchive candidate 0x10665c308 uses NSTemporaryDirectory, Foundation Data bridging and a file-manager operation with an explicit failure branch. This supports local archive staging, not an OTA URL or package trust.
- GenericFirmwareUpdateProcess candidate 0x10665e988 builds a Combine publisher chain; direct call reference at 0x1066a8fc8 and archive candidate at 0x1066594d4. Other candidate selectors did not resolve as function entries. No authorized request, package format, or signing key proven.
- No private API authentication material, package bytes, or credentials extracted or used.

## Implementation

Add a transport-neutral coordinator using the existing authorized-offer HTTPS downloader and verified-image transfer plan. Enforce fresh same-device evidence, a verified backup receipt, conservative battery floor, a reviewed exclusive transport lease, separate confirmation for staging and commit, and durable device-bound recovery state before any commit. An interrupted stage or uncertain commit blocks a new attempt; successful commit ACK is not installation success. Post-reboot verification requires a new authenticated generation, exact target/model/hardware/device identity, and new durable post-commit records. A corrupt or unflushable journal fails closed.

This is not a new live OTA path. There is **no production provider or concrete BLE adapter**. Device Settings remains unchanged and installation disabled. The receipt must be fed by real backup/integrity consumers, not UI flags. Native tests use only synthetic authorized offers and a fake transport; no physical writes or downloads are attempted.

## Remaining release blockers

1. Obtain a manufacturer-authorized device-specific offer/download interface and independently provision its trust root; a public version label is not authorization. Delivery descriptor verification is not vendor secure-boot signature acceptance.
2. Validate the exact source/target hardware combination and package compatibility on a spare device; integrate a real verified exclusive BLE adapter and backup receipts. Validate filesystem persistence on iOS and exercise power loss/interrupted staging/uncertain commit. Never enable based only on community packet evidence.
3. Bind the post-reboot receipt to real authenticated version reads and durable history sync; add user-visible progress/recovery only after these gates.
4. Run iOS/Watch, protocol, algorithm-regression and visual CI. Native tests and physical hardware verification remain pending.

No scoring algorithm, raw archive, BLE command allowlist, or current working band was modified.

## Follow-up: concrete CoreBluetooth adapter (2026-12-13)

Public API and official firmware guide rechecked: no documented third-party firmware delivery or installation authorization. No guessed private endpoint, extracted credential, unsigned image, or manufacturer key is used. Implemented BandLinkFirmwareTransport on the existing CoreBluetooth delegate, with an empty compile-time approval registry binding the exact model, hardware, source/target version and signed image SHA-256. Claims require fresh device information and battery, a foreground authenticated link, an idle history/command pipeline and no critical sensor lease. Normal command enqueues, history startup and watchdog writes are blocked while the lease owns the connection. Firmware sends require matching ATT and final command-route/sequence/opcode reply, with bounded timeout, no retries and connection retirement before normal command reuse. The recovery journal remains the coordinator's commit gate. The adapter is not reachable from production UI, no release is approved, and real backup/restart evidence and device-specific offer provisioning remain required. Metadata freshness at acquisition is separate from same-generation identity continuity during a long transfer. Battery evidence must remain fresh throughout. Added reply-correlation and empty-approval tests. Native compilation, integration and physical validation remain pending; do not enable this on an owner's working device. No actual image downloaded or sent.
