# Healthspan visual reference pass

Reference: WHOOP's [official Peak product image](https://www.whoop.in/pages/peak),
observed the foreground Healthspan screen in the published product artwork.
Only the public finished appearance was used. No WHOOP image, branding,
private implementation, font files, shader code or asset is bundled.

Targets visible in the source: the countdown above the compact date control,
a dark-centered emerald orb with an outer band of pinpoints, the centered age
label, and the Pace strip immediately below. The orb visually spans about
five-sixths of the reference phone's interior width. The STRAP Canvas has
its own seeded particles and geometry, a nearly circular rim with gentle
motion, low-power and Reduce Motion behavior, and a muted appearance for
unavailable inputs. The Pace ticks intentionally have no marker or value
until STRAP has a validated model.

**Known limitations:** the product artwork is not a complete reference for
scrolling, other data states, or timing. Exact pixel comparison requires a
full-screen reference capture from the same iPhone model, font size and OS,
and native screenshots of this patch. Compare matched static frames first;
use a short screen recording for animation timing. Portable Swift tests here
cover geometry, power/accessibility gating and particle bounds, not iPhone
rendering. The added native UI test checks that the main orb can be found by
accessibility; it has not run locally.


## Lower-screen reference

[WHOOP’s Healthspan white paper, printed page 30](https://assets.ctfassets.net/rbzqg6pelgqa/3ONehqJslbqxI7CQlwGjfT/36429d6f66940e1fd866a772ed5bfc93/WHOOP_2025_White_Paper_Healthspan__6_.pdf#page=30)
shows a status card beneath Pace, then Sleep, Strain and Fitness contributor
groups, an Age trend and a separate Pace trend. It also illustrates a Coach
action and a custom-plan entry. STRAP now follows the section sequence
with a local status card, original contributor names and values, and distinct
Age and unavailable Pace trend states. No sample readings, unsupported Age
Impact or Pace points, Coach-link facsimile, or fake plan action are added.
The white paper is not a same-version iPhone pixel or animation baseline.

### Fitness Age unavailable state

The orb and its status now use the same selected-window evaluation. If the
existing model declines to publish, the status identifies the profile, resting
heart-rate and step coverage, or recorded workout requirement that blocked it.
A historical selection cannot display the current week’s estimate. Missing
inputs aren't filled with fabricated numbers; a measured zero-step day still
counts. The estimator, qualifying windows, source priority, and deduplication
were not changed. The 30-day and six-month views are contributor comparisons,
not the age calculation or a gating countdown.

Portable Swift checks covered the existing nine tests, a new blocker regression
with paired boundary cases, and a 180-case parity comparison against the prior
model, in Asia/Kolkata and America/Los_Angeles. These builds use production model
code with platform-independent fixtures, not SwiftUI or a native iPhone build.
