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

## Remaining gates (not implemented)
1. Authorized model-specific availability and package delivery interface, verified against actual hardware revision and firmware revision.
2. Manufacturer-trusted package signature validation, authenticated metadata and bounded download with integrity, size and version checks; no third-party binary mirrors or entitlement bypass.
3. Independent device-transport and interruption validation; preserve history backup, exclusive transport, battery/compatibility checks, fail closed on uncertain commit and verify the same device with fresh durable records after reboot.
4. Test on a dedicated spare device before enabling hardware installation. No automatic flashing, downgrade, erase or entitlement manipulation. Existing local simulator and draft #580 remain separate.

Native tests and physical validation required. The STRAP-PC tunnel was offline during this change. No BLE, sync, physiological algorithm or firmware write changes.
