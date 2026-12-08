# STRAP Visual Regression V3 — execution report

Base: `b691b6aae15f76c8529c53ef4fc2ae1ae2729d79`. Current implementation branch: `feat/ui-pixel-parity-v3-max`. This report distinguishes capture/navigation success, STRAP-to-STRAP differences and actual WHOOP reference parity.

## Acceptance contract

A valid static-region comparison requires identical device, OS runtime/build, Xcode, appearance, language, timezone, viewport, safe areas, display scale and fixture content. Approved STRAP baselines require explicit review under [the existing workflow policy](visual-regression/README.md). There were no approved native baseline directories at the starting revision. A green `captures-only` workflow is **not** an SSIM or WHOOP parity pass. No baseline is automatically accepted because a test failed.

The comparator retains SSIM >= 0.98, CIEDE2000 p95 <= 2 and named geometry-edge deviation <= 1 pt. It refuses incompatible capture profiles. It produces overlays, color heatmaps and geometry metrics without resizing inputs. Dynamic fields are declared in `tools/visual_regression/fixtures.json`; no unrecorded physiological value is filled to improve similarity.

## Implemented capture additions

The existing 20 native fixtures are retained. Twelve additional fixtures cover Home collapsed, HR-first Sleep hours, Sleep distribution, Health metric detail, lower Health cards, green/red Recovery, metric history, activity prestart, empty saved activity history, and populated activity detail/HR using an isolated in-memory fixture. The existing Recovery fixture covers yellow. Tests verify floating Coach/tab separation, full Health headings and value separation, metric detail reachability, date navigation, chart selection, and the ability to reach saved activity history without starting a fabricated workout.

Recovery state overrides accept only fixed explicit fixture scores, under DEBUG + design preview + visual-capture. They never mutate the store or persist values. Preview-only detail/history dates are fixed to avoid a changing calendar invalidating chart images. Live views use real time. Device entry still uses the simulator's actual empty state.

## Local evidence

- Changed/new Swift files parse with the installed Swift 6.0.3 compiler. This is not Apple SDK typechecking or rendering.
- Actual Foundation-only device presentation source passes 31 synthetic cases; saved-activity display helpers pass 13 cases. Scripts and raw JSON are in `docs/research/ui_parity_v3/`.
- Home sleep presentation has dedicated native tests for specific ongoing-card priority, provisional wake, onset, completed, past-day and preview behavior. A direct exact-source Swift execution also checked the overlap and past-day cases.
- The intended local protocol suite passed: 856 tests, 2 skipped, 7 expected failures. All 7 comparator unit tests passed after installing the existing pinned requirements in an isolated dependency directory. Exact-head native results are recorded below after completion. An initial `pytest` attempt could not run because pytest is absent; the repository's actual gate uses standard-library `unittest`. Initial comparator execution lacked scikit-image and is not counted as a pass.

## Reference comparison limits

The four owner-provided images are 707×1536 compressed WebP files with unknown original logical scale/font settings. They guide hierarchy and color restoration. Reproducible modal color measurements are in `OWNER_SCREENSHOT_MEASUREMENTS.json`. They cannot honestly be compared to a differently sized simulator render and called a 1-point/0.98 acceptance pass. No personal screenshots are committed.

Public WHOOP sources establish some semantic colors and visible screen patterns. The exact 5.81.0 IPA bytes and a complete same-device reference capture set were unavailable. All accessible named repositories were inspected with pinned commits. PixlPin public preview and the supplied Mobbin screen were actually viewed; restricted collection content was not bypassed.

## Uncaptured states

Actual paired/bonding/charging/off-body/history streaming, active physical GPS/Watch workouts, paused/resumed workouts, ongoing real sleep and hardware-triggered processing require controlled device fixtures or real hardware evidence. Source checks alone do not establish their rendered correctness. The production Watch target and standalone-save/sync paths are preserved, but Watch screenshots and 60 FPS/Instruments measurements remain separate requirements.

## Execution ledger

Pending exact-head native CI and artifact inspection. This line is an honest intermediate checkpoint, not a final acceptance claim. Human-reviewed native baselines and exact-target WHOOP references remain prerequisites for declaring the full mission accepted.
