# STRAP visual parity report

Evidence snapshot: PR [#485](https://github.com/ribhupanwar/whoop-mg-client/pull/485), inspected head `f21ca34d300225cd37db9c1afd149c4e7893ad74`. This is prior-head evidence, not a claim about a subsequent commit.

| Gate | Observed |
|---|---|
| [Protocol matrix](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47364760056) | 6/6 successful |
| [Algorithm-freeze](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47364760284) | successful |
| [iOS and watchOS](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47364760099) | both jobs successful; iPhone-only and Watch Elite artifact metadata exists, exact head, non-expired; contents/install not inspected |
| [Visual regression](https://github.com/ribhupanwar/whoop-mg-client/actions/runs/47364760131) | iPhone 17 Pro and Air fixture jobs successful; artifacts exist; actual reports and PNGs not independently inspected |

## Acceptance status

SSIM >=0.98, CIEDE2000 <=2, <=1 point geometry are targets, not measured WHOOP parity. Current harness compares compatible captures, records p95/max/mean color error and geometry anchors; p95 gate is not an every-pixel bound. No approved baseline was established by this inspection; capture-only success does not certify visual parity. Human baseline review is required. No screenshots or heatmaps generated in this session; existing CI artifact metadata is available above. Before/after performance (memory, CPU, frame rate) unmeasured. Device iPhone19,7/iOS 27 not represented by simulator results.

## Comparator improvement

Load one fixture pair at a time rather than retaining all decoded images; validate dynamic-mask anchors during captures-only mode and reject wholly offscreen masks. Add negative regression coverage. This reduces retained image count by construction; peak RSS reduction is unmeasured. Thresholds and baseline approval unchanged. New exact-head CI required. This is a tooling change, not a production sync/memory fix.
