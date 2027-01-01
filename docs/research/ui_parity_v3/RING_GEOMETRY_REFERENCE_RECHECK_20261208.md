# Ring geometry: focused reference recheck

Date: 2026-12-08. Requested target: WHOOP iOS 5.81.0. This follow-up responds to the owner's instruction to use deeper Internet research for uncertain ring dimensions. It changes no production geometry or calculations.

## VERIFIED image observations; native point sizes NOT VERIFIED

WHOOP's [official App Store listing](https://apps.apple.com/us/app/whoop/id933944389) supplies this [Home promotional image](https://is1-ssl.mzstatic.com/image/thumb/PurpleSource211/v4/f6/48/8b/f6488b79-3101-b200-2116-814a5f5ed2e9/EN-iOS-6.9-1320x2868-Vertical-Frame-01.jpg/1320x2868bb.jpg). The actual downloaded image was visually inspected. No vendor image bytes are committed or bundled.

| Observed element | Approximate image measurement | Scope |
| --- | --- | --- |
| Promotional canvas | 1320 × 2868 px | Export size only |
| Embedded phone display | x281–1040, about 760 px wide | Resized display inside the marketing composition |
| Recovery colored arc bounds | x577–746 / y1291–1459, about 170 px diameter | Diameter/display width approximately 0.224 |
| Colored stroke on right edge | 11 px at y1374–1376 | Stroke/diameter approximately 0.065 |

The [Apple lookup](https://itunes.apple.com/lookup?id=933944389&country=us) reports 5.83.0 / 2026-12-07 at inspection. That does not version-stamp the screenshot. The image filename's 6.9-inch export label does not prove the embedded screenshot's original device or scale.

WHOOP's [Home article](https://www.whoop.com/us/en/thelocker/the-all-new-whoop-home-screen/) links [this second official artwork](https://images.ctfassets.net/rbzqg6pelgqa/2AbdNah3ZLCk6WnJNrT28Z/ef8c32a78ad2e36aa38f220a035f0bff/All-New-WHOOP-Home-Screen-HEADER-1800x1000.jpg). Its actual 1800 × 1000 image was inspected: approximately 246 px ring diameter and 16 px stroke, again about 0.065. It has no phone viewport and therefore supplies no absolute point dimension.

## VERIFIED third-party specifications; vendor parity INFERRED

| Pinned source | Stated geometry | Limit |
| --- | --- | --- |
| [TROOP WHOOP_UI.md](https://github.com/TrapstarKS/troop/blob/ca5aa64cd78522d43f00c9dccdf097fcef0fe227/docs/WHOOP_UI.md), commit `ca5aa64cd78522d43f00c9dccdf097fcef0fe227` | Compact 90 pt diameter, 5 pt stroke, 25 pt Apple numeral; optional 0.232 × viewport width | Described as local reconstruction choices, not measured vendor runtime constants |
| [NOOP design language](https://github.com/ryanbr/noop/blob/2a1de7609843b095505274ad6fc811757210be80/docs/superpowers/specs/2026-06-22-whoop-design-language.md), commit `2a1de7609843b095505274ad6fc811757210be80` | Approximate stroke/diameter ratio 0.10–0.12; equal rings | No absolute Home diameter, gap or numeral size; cited screenshots are in private local folders |

These sources disagree and do not establish either the existing STRAP 84/6/8/26 tuple or the owner's 104/8/18/24 candidates as exact WHOOP 5.81.0 dimensions. Public [PixlPin dashboard filtering](https://pixlpin.com/apps/whoop?type=dashboard) exposed a screen count, but this retrieval yielded no further usable dashboard image and a direct fetch returned HTTP 403. No restriction was bypassed.

## Decision and remaining measurement

Retain the existing 84 pt Home ring, 6 pt stroke and 26 pt numeral in this finishing batch. This is an implementation decision, not a vendor-parity finding. The 8 pt token separates flexible columns; it is not the visible gap between ring edges.

The official image supports further proportional calibration near 0.22–0.23 of the viewport with a thin stroke. A conditional 393 pt viewport would imply about 88 pt / 5.7 pt; a conditional 440 pt viewport would imply about 98 pt / 6.4 pt. These conversions are **INFERRED**, since original logical scale is unknown. Numeral point size cannot be recovered from glyph bounds without font and scaling information.

Exact 5.81.0 geometry, font size, spacing and static-region acceptance remain **NOT VERIFIED / BLOCKED** until equivalent original-scale captures are available. No screenshot was resized and relabeled as a native-point or SSIM pass.
