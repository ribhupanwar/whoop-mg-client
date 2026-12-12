# Official and visual reference audit

Inspection date: 2026-12-08 (Asia/Kolkata). Target: WHOOP 5.81.0. STRAP base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`.

## Evidence boundaries

The owner explicitly identifies `IMG_3297.webp` (Sleep) and `IMG_3301.webp` (Health Monitor) as **older STRAP builds**. `IMG_3299.webp` and `IMG_3300.webp` show the complained-of newer STRAP presentation. They are useful restoration references. Their original build, display scale, font settings and uncompressed pixels are not independently known. They are not substituted for verified WHOOP 5.81.0 simulator baselines. Personal screenshots are not redistributed in this repository.

The separate [third-party ledger](THIRD_PARTY_REFERENCE_LEDGER.json) pins actual commits and licenses for all 11 named repositories. No third-party implementation, font, illustration or trademark artwork was imported.

## Accessible references and what was actually inspected

| Reference | Observation | Evidence / limit |
|---|---|---|
| [Official design guidelines](https://developer.whoop.com/docs/developing/design-guidelines/) and its [seven-page PDF](https://developer.whoop.com/assets/files/WHOOP%20-%20Brand%20&%20Design%20Guidelines-bdea3554e94b4ea09e68695b1e8dc8e7.pdf) | PDF text identifies color values and typography roles. Proxima Nova for words, DIN Pro for numbers; platform sans-serif is an allowed fallback. | VERIFIED public guide; not a version-specific 5.81.0 layout specification. No fonts/assets extracted. |
| [App Store listing](https://apps.apple.com/us/app/whoop/id933944389) | Version history lists 5.81.0 on November 30, 5.80.2 November 18, 5.80.1 November 17, 5.78 November 9, 5.77 November 3, 5.76 October 26, 5.75 October 19, 5.74 October 13 and 5.73 October 5. At inspection the listing had moved to 5.83.0. | VERIFIED listing metadata; generic maintenance notes do not prove specific visual changes. Current promotional artwork is not automatically 5.81.0 evidence. |
| [Official 2026 product updates](https://www.whoop.com/us/en/thelocker/2026-whats-new/) | October/November feature announcements were read, including Humans/Moments, activity changes and integrations. | VERIFIED product announcements. Unsupported services are not simulated locally. |
| [Support home](https://support.whoop.com/) | Direct retrieval produced a loading/CSS-error shell. | BLOCKED direct full-page inspection; individual official articles are searchable. |
| [Setup and pairing](https://support.whoop.com/s/article/Setting-Up-Your-WHOOP-4-0?language=en_US) | Search-indexed official content distinguishes pairing in the app, Bluetooth permission, pairing mode and device selection. Direct open again produced the CSS-error shell. | VERIFIED indexed instructions; no claim that a pairing animation was measured. |
| [Charging overview](https://support.whoop.com/s/article/Battery-Pack-and-Charging-Common-Questions?language=en_US) | Official indexed content distinguishes charger/PowerPack behavior and strap battery observation. | VERIFIED published distinctions; no new commands or hardware interpretation introduced. Direct page shell blocked. |
| [App navigation](https://support.whoop.com/s/article/Navigating-the-WHOOP-Mobile-App?language=en_US) | Indexed guide describes the top-right device entry, status/advanced sections and integrations. | VERIFIED indexed source, not a pixel measurement. |
| [Apple Health integration](https://support.whoop.com/s/article/Apple-Health-Integration?language=en_US) | Official indexed text describes bidirectional categories and source-specific limitations. | VERIFIED integration documentation; it does not establish a native WHOOP standalone Watch app or STRAP entitlement success. |
| [WHOOP YouTube](https://www.youtube.com/@WHOOP) | Channel open returned only a limited shell. A search found the official [pairing demonstration](https://www.youtube.com/watch?v=RskQ9qQEt3U), dated August 6, 2026; direct video retrieval failed. | VERIFIED title/author/date metadata; playback, frames, durations and easing NOT VERIFIED. |
| [WHOOP site](https://www.whoop.com/) and [press center](https://www.whoop.com/us/en/press-center/) | Product pages and the public App Screen Images media-kit link were found. | VERIFIED public availability; media assets were not bundled or promoted to 5.81.0 geometry. |
| [PixlPin WHOOP collection](https://pixlpin.com/apps/whoop) | Browser showed 772 listed screens, with 20 public entries and a join/login boundary for the rest. Public thumbnails include onboarding, account entry, pairing and Healthspan. | VERIFIED visible public preview. Not all 772 screens or complete flows were inspected. |
| [PixlPin Healthspan onboarding](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYC) | Actual rendered image inspected: particle orb, dark canvas, horizontal gradient indicator, explanatory text and next action. | VERIFIED visible geometry pattern; application version and logical scale NOT VERIFIED. |
| [PixlPin connecting screen](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYR) | Actual rendered image inspected: device/phone imagery, dotted connection line, connecting title and device identity. | VERIFIED visual state reference. No source artwork copied and no animation timing inferred from a still. |
| [Supplied Mobbin screen](https://mobbin.com/explore/screens/30ae8bec-dabc-4b99-9428-f1b656577e93) | Browser rendered a video-player screen with close, AirPlay, mute, pause, skip and timeline controls. Save/copy lead to signup. | VERIFIED accessible screen. It is not a Sleep or Home reference, and its app version is unknown. |
| Figma community | Focused searches did not produce an accessible, authenticated WHOOP 5.81.0 design specification. | NOT VERIFIED. No invented Figma file or measurement. |
| Reddit / independent walkthroughs | Search found discussion of WHOOP UI changes but no controlled same-device 5.81.0 baseline suitable for acceptance. | NOT VERIFIED as measurement evidence. No borrowed screenshot was called a pixel specification. |

## Confirmed guide colors used as semantic roles

Sleep `#7BA1BB`; Strain `#0093E7`; Recovery green/yellow/red `#16EC06` / `#FFDE00` / `#FF0026`; mint `#00F19F`; neutral blue `#67AEE6`; dark gradient endpoints `#283339` and `#101518`. These values are guide facts. Card geometry, stage colors, icon shapes and timing require separate evidence.

## IPA status

The owner previously supplied a WHOOP archive. This session searched accessible local files and file-library titles for the supplied archive/WHOOP/IPA. It found STRAP build artifacts and prior audit documents, but **not the WHOOP 5.81.0 archive bytes**. A prior report mentioning an archive is not a new binary inspection. Therefore bundle version, extracted localization inventory, font tables, color assets and animation resources are BLOCKED in this pass. No decryption, authentication bypass, subscription bypass or proprietary asset redistribution was attempted.

## Reproducible owner-reference measurements

Run `python tools/visual_regression/measure_owner_reference.py --help` for the exact input contract. [OWNER_SCREENSHOT_MEASUREMENTS.json](OWNER_SCREENSHOT_MEASUREMENTS.json) records input hashes, dimensions, explicit pixel boxes, modal RGB fractions and limitations. Compression and unknown original scale prevent conversion to precise point geometry or a valid SSIM gate against simulator output.
