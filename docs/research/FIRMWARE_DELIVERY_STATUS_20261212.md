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
