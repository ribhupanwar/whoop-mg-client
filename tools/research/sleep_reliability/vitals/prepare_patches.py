#!/usr/bin/env python3
"""Prepare review-only patches from main's pinned source; never edit app files."""
from pathlib import Path
import argparse
import difflib
import hashlib
import json
import subprocess

DEFAULT_REPO = next((p for p in Path(__file__).resolve().parents if (p / ".git").exists()), Path.cwd())
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--repo", type=Path, default=DEFAULT_REPO)
parser.add_argument("--ref", default="8d226f5c7a53ac6d262edb821a5755a4a39b8e09")
parser.add_argument("--output-dir", type=Path, default=Path(__file__).resolve().parent / "patches")
args = parser.parse_args()
ROOT = args.repo.resolve()
OUT = args.output_dir.resolve()
OUT.mkdir(parents=True, exist_ok=True)
REF = args.ref


def source(path):
    return subprocess.check_output(["git", "show", f"{REF}:{path}"], cwd=ROOT, text=True)


def replaced(text, before, after, count=1):
    assert text.count(before) == count, (before, text.count(before), count)
    return text.replace(before, after)


def patch(name, changes):
    parts = []
    hashes = {}
    for path, after in changes.items():
        before = source(path)
        parts.append("diff --git a/" + path + " b/" + path + "\n")
        parts.extend(difflib.unified_diff(before.splitlines(True), after.splitlines(True),
                                        fromfile="a/" + path, tofile="b/" + path))
        hashes[path] = {"before": hashlib.sha256(before.encode()).hexdigest(),
                        "after": hashlib.sha256(after.encode()).hexdigest()}
    (OUT / name).write_text("".join(parts))
    return hashes


health_path = "ios/Strap/Analysis/HealthMonitor.swift"
daily_path = "ios/Strap/Analysis/CaptureAnalysis.swift"
health = source(health_path)
health = replaced(health,
    """        let key = session.map { JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: calendar) }
""",
    """        let recordedCalendar = session.map {
            SleepReliabilityV5.wakeDayCalendar(for: $0, fallback: calendar)
        } ?? calendar
        let key = session.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: recordedCalendar)
        }
        let fallbackKey = session.map {
            JournalStore.dayKey(for: Date(timeIntervalSince1970: Double($0.endUnix - 1)), calendar: calendar)
        }
""")
health = replaced(health,
    """        let current = days.first { day in
            guard day.dateKey == key, day.state == "sleep", let session,
                  let start = day.sleepStartUnix, let end = day.sleepEndUnix else { return false }
            return start == session.startUnix && end == session.endUnix - 1
        }
        let prior = days.filter { $0.state == "sleep" && $0.dateKey < (key ?? "") }
""",
    """        func belongsToSession(_ day: DayMetrics) -> Bool {
            guard day.state == "sleep", let session,
                  let start = day.sleepStartUnix, let end = day.sleepEndUnix else { return false }
            return start == session.startUnix && end == session.endUnix - 1
        }
        let matching = days.filter(belongsToSession)
        // Prefer the recorded wake date; a legacy/full-analysis row may have
        // been keyed in the supplied calendar. Exact physical bounds are still
        // mandatory, so this fallback cannot select another night's values.
        let current = matching.first { $0.dateKey == key }
            ?? matching.first { $0.dateKey == fallbackKey }
        let prior = days.filter {
            $0.state == "sleep" && $0.dateKey < (key ?? "") && !belongsToSession($0)
        }
""")
daily = source(daily_path)
daily = replaced(daily,
    """        let key = JournalStore.dayKey(for: wake, calendar: calendar)
        return days.last {
            $0.dateKey == key && $0.state == "sleep"
                && $0.sleepStartUnix == session.startUnix && $0.sleepEndUnix == session.endUnix - 1
        }
""",
    """        let recordedCalendar = SleepReliabilityV5.wakeDayCalendar(for: session, fallback: calendar)
        let key = JournalStore.dayKey(for: wake, calendar: recordedCalendar)
        let fallbackKey = JournalStore.dayKey(for: wake, calendar: calendar)
        let matching = days.filter {
            $0.state == "sleep" && $0.sleepStartUnix == session.startUnix
                && $0.sleepEndUnix == session.endUnix - 1
        }
        return matching.last { $0.dateKey == key }
            ?? matching.last { $0.dateKey == fallbackKey }
""")
manifest = {"reference_commit": REF, "patches": {}}
manifest["patches"]["01_recorded_night_timezone.patch"] = patch(
    "01_recorded_night_timezone.patch", {health_path: health, daily_path: daily})

types_path = "ios/Strap/Analysis/AnalysisTypes.swift"
types = replaced(source(types_path), "    var respiratoryWindows: Int? = nil\n",
    """    var respiratoryWindows: Int? = nil
    /// Exact-night estimator explanation when respiratory rate is unavailable.
    /// Optional for legacy snapshots; never changes metric qualification.
    var respiratoryReason: String? = nil
""")
band_path = "ios/Strap/Band/BandLink.swift"
band = source(band_path)
band = replaced(band,
    "                freshDays[index].respiratoryWindows = respiration.windows\n",
    "                freshDays[index].respiratoryWindows = respiration.windows\n                freshDays[index].respiratoryReason = respiration.reason\n")
band = replaced(band,
    "                    nightlyDay?.respiratoryWindows = respiration.windows\n",
    "                    nightlyDay?.respiratoryWindows = respiration.windows\n                    nightlyDay?.respiratoryReason = respiration.reason\n")
band = replaced(band, "                    respiratoryWindows: old.respiratoryWindows,\n",
    "                    respiratoryWindows: old.respiratoryWindows,\n                    respiratoryReason: old.respiratoryReason,\n")
daily = source(daily_path)
daily = replaced(daily,
    "            && previous.respiratoryRate == nil && previous.respiratoryWindows == nil)\n",
    "            && previous.respiratoryRate == nil && previous.respiratoryWindows == nil\n            && previous.respiratoryReason == nil)\n")
daily = replaced(daily,
    "                respiratoryWindows: useFreshRespiratory ? fresh.respiratoryWindows : previous.respiratoryWindows,\n",
    "                respiratoryWindows: useFreshRespiratory ? fresh.respiratoryWindows : previous.respiratoryWindows,\n                respiratoryReason: useFreshRespiratory ? fresh.respiratoryReason : previous.respiratoryReason,\n")
health = source(health_path)
health = replaced(health, "    var nightlyOxygenCandidate: Double? = nil\n",
    "    var nightlyOxygenCandidate: Double? = nil\n    var unavailableReason: String? = nil\n")
health = replaced(health,
    "        if vital == .oxygen { return \"Research estimate only — not a validated oxygen reading\" }\n",
    "        if vital == .oxygen { return \"Research estimate only — not a validated oxygen reading\" }\n        if value == nil, let unavailableReason { return unavailableReason }\n")
health = replaced(health,
    "            return HealthReading(vital: vital, value: value, status: status, baselineDays: values.count, reference: range)\n",
    """            let reason = vital == .respiration && value == nil ? current?.respiratoryReason : nil
            return HealthReading(vital: vital, value: value, status: status,
                                 baselineDays: values.count, reference: range, unavailableReason: reason)
""")
view_path = "ios/Strap/HealthView.swift"
view = replaced(source(view_path),
    "            if demo || reading.reference == nil || reading.status == .candidate {\n",
    "            if demo || reading.reference == nil || reading.status == .candidate || reading.unavailableReason != nil {\n")
import_path = "ios/Strap/Analysis/WhoopImportedHistory.swift"
imported = replaced(source(import_path),
    "            restingHRWindowSeconds: local.restingHRWindowSeconds, respiratoryWindows: local.respiratoryWindows,\n",
    """            restingHRWindowSeconds: local.restingHRWindowSeconds, respiratoryWindows: local.respiratoryWindows,
            // A chart-only imported rate must not inherit the local estimator's failure reason.
            respiratoryReason: local.respiratoryRate == nil && respiratoryRate != nil ? nil : local.respiratoryReason,
""")
manifest["patches"]["02_respiratory_unavailability_reason.patch"] = patch(
    "02_respiratory_unavailability_reason.patch", {
        types_path: types, band_path: band, daily_path: daily, health_path: health,
        view_path: view, import_path: imported})

# Display-message-only correction: not bundled with either publication patch.
resp_path = "ios/Strap/Analysis/Respiration.swift"
resp = replaced(source(resp_path),
    '                        : "no usable RSA peak train — longest unbroken stretch \\(longestUnbrokenS) s, short of \\(minRequiredS) s (needs a continuous still or sleep R-R window)"),\n',
    '                        : (attemptedWindows > 0\n'
    '                            ? "no usable RSA peak train — no qualifying respiratory modulation in the eligible R-R windows"\n'
    '                            : (longestUnbrokenS < minRequiredS\n'
    '                                ? "no usable RSA peak train — longest unbroken stretch \\(longestUnbrokenS) s, short of \\(minRequiredS) s (needs a continuous still or sleep R-R window)"\n'
    '                                : "no usable RSA peak train — no continuous R-R segment met the \\(minRequiredS) s analysis window requirements"))),\n')
manifest["patches"]["03_respiratory_message_only.patch"] = patch("03_respiratory_message_only.patch", {resp_path: resp})
(OUT / "patch_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
print("Prepared review-only patches; no production files changed.")
