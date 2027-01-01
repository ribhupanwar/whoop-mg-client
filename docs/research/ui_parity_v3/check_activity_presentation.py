#!/usr/bin/env python3
"""Run display-only saved-activity edge cases against the exact Swift helpers."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


DRIVER = r'''
let start = Date(timeIntervalSince1970: 2_000)
var session = WorkoutSession(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
    activityKind: "run", activityLabel: "Running", startedAt: start,
    endedAt: start.addingTimeInterval(120), phase: .saved)
func point(_ offset: Double, latitude: Double = 28, hr: Int? = nil) -> WorkoutRoutePoint {
    WorkoutRoutePoint(latitude: latitude, longitude: 77, unix: 2_000 + offset,
                      accuracyMeters: 4, heartRate: hr)
}
var checks = [String]()
func check(_ condition: Bool, _ label: String) {
    precondition(condition, label)
    checks.append(label)
}
session.route = [point(0), point(10), point(26), point(30)]
check(SavedActivityPresentation.routeSegments(session).map(\.count) == [2, 2], "long GPS gap splits the drawing")
session.route = [point(0), point(15)]
check(SavedActivityPresentation.routeSegments(session).map(\.count) == [2], "15-second display boundary is inclusive")
session.route = [point(0), point(5), point(10), point(15)]
session.exportPauses = [.init(start: start.addingTimeInterval(6), end: start.addingTimeInterval(9))]
check(SavedActivityPresentation.routeSegments(session).map(\.count) == [2, 2], "recorded pause prevents line joining")
session.exportPauses = nil
session.route = [point(0), point(5), point(7, latitude: .nan), point(10), point(15)]
check(SavedActivityPresentation.routeSegments(session).map(\.count) == [2, 2], "invalid coordinate breaks route continuity")
session.route = [point(0), point(10), point(9), point(15)]
check(SavedActivityPresentation.routeSegments(session).map(\.count) == [2, 2], "nonmonotonic timestamps split route")
session.route = [point(-1), point(0), point(5), point(121)]
check(SavedActivityPresentation.routeSegments(session).flatMap { $0 }.map(\.unix) == [2_000, 2_005], "outside-session GPS is not drawn")
var incomplete = session
incomplete.endedAt = nil
check(SavedActivityPresentation.routeSegments(incomplete).isEmpty, "missing end has no invented route domain")
check(SavedActivityPresentation.heartRate(incomplete).isEmpty, "missing end has no invented HR domain")
session.route = [point(0, hr: 90), point(5, hr: 95)]
session.exportHeartRate = [.init(unix: 2_020, bpm: 110), .init(unix: 2_000, bpm: 100),
    .init(unix: 2_020, bpm: 999), .init(unix: .nan, bpm: 90), .init(unix: 1_999, bpm: 90),
    .init(unix: 2_121, bpm: 90), .init(unix: 2_040, bpm: 0)]
let readings = SavedActivityPresentation.heartRate(session)
check(readings.map(\.unix) == [2_000, 2_005, 2_020], "HR retains recorded nonuniform timestamps and valid bounds")
check(readings.map(\.bpm) == [100, 95, 110], "deduplication preserves first timestamped HR then route fallback")
check(readings.count == 3, "HR gaps are not interpolated")
let before = session
_ = SavedActivityPresentation.routeSegments(session)
_ = SavedActivityPresentation.heartRate(session)
// The fixture contains NaN, whose equality is intentionally false. Verify
// the preserved arrays by their individual recorded finite values/counts.
check(session.route.count == before.route.count && session.route.map(\.unix) == before.route.map(\.unix)
      && session.exportHeartRate?.count == before.exportHeartRate?.count,
      "drawing helpers leave the saved source arrays intact")
let formatted = Duration.seconds(3_661).formatted(.time(pattern: .hourMinuteSecond))
check(!formatted.isEmpty, "saved-history Foundation duration formatting available")
let result: [String: Any] = ["checks_passed": checks.count, "checks": checks,
    "scope": "Synthetic saved-session presentation; no metric recalculation, native UI or hardware execution"]
let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: data, as: UTF8.self))
'''

FIXTURE_DRIVER = r'''
#if DEBUG
let fixture = VisualCaptureFixtures.savedActivity(captureMode: true)
if ProcessInfo.processInfo.arguments.contains("--visual-capture") {
    precondition(VisualCaptureFixtures.savedActivity(captureMode: false) == nil)
    guard let fixture, let end = fixture.endedAt else { fatalError("Missing explicitly enabled fixture") }
    precondition(fixture.activityLabel.contains("UI FIXTURE"))
    precondition(fixture.route.isEmpty)
    precondition(fixture.phase == .saved && fixture.metrics.elapsedSeconds == 1_500)
    precondition(end.timeIntervalSince(fixture.startedAt) == 1_800)
    precondition(fixture.exportPauses?.count == 1)
    let samples = fixture.exportHeartRate ?? []
    precondition(samples.count == 72)
    precondition(samples.reduce(0) { $0 + $1.bpm } / samples.count == fixture.metrics.averageHeartRate)
    precondition(samples.map(\.bpm).max() == fixture.metrics.maximumHeartRate)
    for sample in samples {
        let offset = Int(sample.unix - fixture.startedAt.timeIntervalSince1970)
        precondition(!VisualCaptureFixtures.Activity.pauseSeconds.contains(offset))
        precondition(!VisualCaptureFixtures.Activity.missingHeartRateSeconds.contains(offset))
    }
    guard let routed = VisualCaptureFixtures.savedActivity(captureMode: true, includeSyntheticRoute: true) else {
        fatalError("Missing explicitly enabled route fixture")
    }
    precondition(SavedActivityPresentation.routeSegments(routed).map(\.count) == [60, 33, 55])
    precondition(routed.route.allSatisfy { $0.latitude == 0 && (0...0.0271).contains($0.longitude) })
    let output: [String: Any] = ["explicit_capture": true, "sample_label": fixture.activityLabel,
        "hr_samples": samples.count, "default_route_points": fixture.route.count,
        "optional_route_points": routed.route.count, "route_segment_lengths": [60, 33, 55],
        "wall_seconds": 1_800, "active_seconds": fixture.metrics.elapsedSeconds]
    let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
} else {
    precondition(fixture == nil)
    print("{\"without_capture_flag_rejected\":true}")
}
#else
print("{\"release_fixture_excluded\":true}")
#endif
'''


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[3])
    parser.add_argument("--swift-compiler", default=shutil.which("swiftc"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not args.swift_compiler:
        parser.error("Swift compiler required; pass --swift-compiler /path/to/swiftc")
    model_path = args.repo / "ios/Strap/WorkoutSession.swift"
    view_path = args.repo / "ios/Strap/ActivityDetailView.swift"
    model = model_path.read_text().split("\nfinal class WorkoutHistory {", 1)[0]
    # CoreLocation is an unused import in these data declarations; omit only
    # that import for Linux. All declaration bodies remain exact source.
    model = model.replace("import CoreLocation\n", "")
    view = view_path.read_text()
    helper = view[view.index("enum SavedActivityPresentation {"):view.index("\n/// Each dot uses its saved timestamp.")]
    generated = model + "\n" + helper + "\n" + DRIVER
    with tempfile.TemporaryDirectory(prefix="strap-activity-presentation-") as temporary:
        source = Path(temporary) / "main.swift"
        binary = Path(temporary) / "activity-check"
        source.write_text(generated)
        subprocess.run([args.swift_compiler, str(source), "-o", str(binary)], check=True)
        run = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
        result = json.loads(run.stdout)
    result["source_sha256"] = {
        str(path.relative_to(args.repo)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in (model_path, view_path)
    }
    result["generated_source_sha256"] = hashlib.sha256(generated.encode()).hexdigest()
    fixture_path = args.repo / "ios/Strap/VisualCaptureFixtures.swift"
    if fixture_path.exists():
        theme = (args.repo / "ios/Strap/Theme.swift").read_text()
        flag_start = theme.index("    static let capturingFixture: Bool = {")
        flag_end = theme.index("    }()", flag_start) + len("    }()")
        motion = "enum StrapMotion {\n" + theme[flag_start:flag_end] + "\n}\n"
        fixture_source = model + "\n" + helper + "\n" + motion + fixture_path.read_text() + FIXTURE_DRIVER
        with tempfile.TemporaryDirectory(prefix="strap-capture-fixture-") as temporary:
            source = Path(temporary) / "main.swift"
            binary = Path(temporary) / "fixture-check"
            source.write_text(fixture_source)
            subprocess.run([args.swift_compiler, "-D", "DEBUG", str(source), "-o", str(binary)], check=True)
            disabled = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
            enabled = subprocess.run([str(binary), "--visual-capture"], check=True, text=True, capture_output=True)
            subprocess.run([args.swift_compiler, str(source), "-o", str(binary)], check=True)
            release = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
            result["visual_capture_fixture"] = {
                "without_flag": json.loads(disabled.stdout),
                "explicit_capture": json.loads(enabled.stdout),
                "release": json.loads(release.stdout),
                "source_sha256": hashlib.sha256(fixture_path.read_bytes()).hexdigest(),
                "scope": "Exact model/fixture/flag construction; no SwiftUI, storage or hardware"
            }
    result["compiler"] = subprocess.run([args.swift_compiler, "--version"], check=True,
                                        text=True, capture_output=True).stdout.strip()
    output = json.dumps(result, indent=2) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(output)
    print(output, end="")


if __name__ == "__main__":
    main()
