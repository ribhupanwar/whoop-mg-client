# Battery and refresh presentation follow-up

Date: 2026-12-08 (IST). Inspected starting head: `161bda82ca8363c5f3e287c30e45ae2c7b9528c3`, PR #520. This is a UI-only follow-up; the delivery head and Apple CI evidence belong in the parent execution ledger.

## Reproduced source gaps

Home and Device Settings used `BandBatteryGlyph`, whose previous implementation selected SF Symbols in quarter-level buckets. The requested independently drawn battery appearance was absent. Home's refresh indicator drew `arrow.down` inside an arc; it did not contain a W. Both implementations were unchanged by the first #520 commit. Historical documents claiming original artwork/full parity were not treated as evidence of current source.

## Implementation and evidence limits

| Element | Implemented geometry/behavior | Provenance |
| --- | --- | --- |
| Battery body and terminal | 21 × 10.5 pt nominal frame; 19 pt body; 1.5 × 4 pt terminal; 1 pt outline; Dynamic Type scaling | Independent vector construction informed by historical internal geometry notes. Not independently measured from a versioned 5.81.0 capture. |
| Battery fill | 16 × 7.5 pt inner track, continuously proportional to the actual reported percentage; rendering clamps only out-of-range draw widths | Existing `BandBatteryPresentation` value is preserved. Display geometry does not change the source value, read cadence, freshness window or BLE behavior. |
| Availability/freshness | Missing value draws a dash; a reported zero draws an empty interior. Stale levels remain muted and keep the existing “last” text. | Existing availability/currentness semantics. Synthetic cases are visually labelled sample. |
| Status color | Current low readings reuse existing `<20%` low state; the `<10%` subset uses the critical palette. Confirmed charging uses positive color and an independent bolt. Stale low readings do not raise a current low warning. | Presentation-only color choice; no measurement or battery calibration change. |
| Charging animation | Bolt opacity varies only when explicitly enabled, charging is confirmed, Reduce Motion is off, and fixture capture is off | Independent motion choice, not measured vendor timing. No animation changes the actual fill level to 100%. |
| Refresh monogram | Complete independent five-point letter W, 14 × 10 pt, 1.6 pt rounded stroke; stroke bounds included in its own frame | Newly drawn generic letterform; no copied vendor artwork. It is never trimmed or masked by pull progress. |
| Refresh track/arc | Existing 30 pt frame and 1.6 pt stroke; dark full track plus bright rounded arc, contained inside the declared bounds | Geometry retained from existing STRAP refresh constants. Public full-screen loader reference supports the visual vocabulary only. |
| Reveal and rotation | Whole W fades in over pull fraction 0.10–0.30; circle begins after 0.35; active sync retains 0.84 arc and one revolution per second | Independent sequence/retained timing. The animation schedule may request up to 60 updates per second; this is not a measured 60 FPS claim. Reduce Motion and fixture mode stop rotation. |

The public [PixlPin loading-screen reference](https://pixlpin.com/apps/whoop?screen=01M6297YZB9KDZPP8VG1QVGEYT) depicts a centered W, dark circular track and bright arc. It is an unversioned full-screen still, not an observed pull gesture. It cannot establish 5.81.0 pull-refresh scale, reveal sequence, frame rate or timing. All such choices above remain explicitly inferred.

Home retains its existing `HomeHistoryRefresh` predicates, reconnect/read-history action, cancellation/timeout handling, success publication and accessibility label. `BandDevicePresentation.swift`, BandLink and all model/transport/persistence sources are untouched by this lane.

## Native capture fixtures

`DeviceGlyphCaptureView` is excluded from release compilation. Its `.deviceGlyphFixture` route requires `--design-preview`, `--visual-capture` and `--preview-device-glyphs`, and the destination checks preview/capture again. It directly constructs eight `BandBatteryPresentation` values and eight connection presentation enum values. It does not create a fake connected `BandLink`, write defaults/history, transmit commands or change recording state.

- Battery cases: full, normal, low, critical, reported zero, charging at the retained 37% sample level, stale low reading, and missing.
- Connection cases: searching, connecting, authenticating, ready, synchronizing, reconnecting, disconnected and permission denied.
- Static refresh stages: complete letter before arc, partial pull arc, active-sync arc.

These fixtures demonstrate drawing/state composition. They do not demonstrate real pairing, charging transitions, reconnect reliability or owner-band acceptance.

## Verification

Executed locally after implementation:

- `git diff --check`: passed.
- `python -m unittest tests.test_whoop_ui_parity tests.test_home_ring_geometry tests.test_device_control tests.test_visual_regression -v`: 15 tests passed. These are existing source/command contracts; they are not native SwiftUI renders.

Added six native XCTest methods in `PresentationGlyphGeometryTests.swift` for complete W stroke containment at scaled/translated frames, letter-before-circle sequencing, empty/active refresh states, continuous percentage fill, missing-versus-zero/clamped drawing, and body/terminal/bolt bounds. Native execution is pending at this local checkpoint: no Swift compiler or Apple SDK is available here. Record actual Apple results at the final published head; do not infer a pass from source presence.

The visual test lane owns the fixture manifest and native screenshot capture tests. Expanded/collapsed Home refresh captures plus the isolated presentation gallery must be inspected on both device profiles before visual acceptance. The existing baseline policy is unchanged; captures alone do not establish approved pixel parity.
