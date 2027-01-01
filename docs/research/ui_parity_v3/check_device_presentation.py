#!/usr/bin/env python3
"""Execute exact Foundation-only presentation source; no BLE/app state injection."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


DRIVER = r'''
let states: [(String, BandStatus, BandBluetoothAvailability, BandDeviceSetupPhase?, Bool, Bool, Bool, Bool, BandConnectionPresentation)] = [
    ("unpaired", .unpaired, .available, nil, false, false, false, false, .unpaired),
    ("disconnected", .idle, .available, nil, false, false, false, true, .disconnected),
    ("scanning", .scanning, .available, nil, false, false, false, false, .scanning),
    ("connecting", .connecting("Fixture band"), .available, nil, false, false, false, false, .connecting),
    ("discoveringServices", .authenticating, .available, .discoveringServices, true, false, false, false, .discoveringServices),
    ("preparingNotifications", .authenticating, .available, .preparingNotifications, true, false, false, false, .preparingNotifications),
    ("authenticating", .authenticating, .available, .authenticating, true, false, false, false, .authenticating),
    ("awaitingSystemPairing", .authenticating, .available, .awaitingSystemPairing, true, false, false, false, .awaitingSystemPairing),
    ("ready", .connected("Fixture band"), .available, nil, true, true, false, true, .ready),
    ("synchronizing", .draining, .available, nil, true, true, true, true, .synchronizing),
    ("reconnecting", .reconnecting(attempt: 2), .available, nil, false, false, false, true, .reconnecting),
    ("bluetoothOff", .ready, .poweredOff, nil, true, true, false, true, .bluetoothOff),
    ("permissionDenied", .ready, .permissionDenied, nil, true, true, false, true, .permissionDenied),
    ("unavailable", .ready, .unsupported, nil, true, true, false, true, .unavailable),
    ("bluetoothStarting", .ready, .initializing, nil, true, true, false, true, .bluetoothStarting),
    ("failed", .failed("Fixture discovery failure"), .available, .discoveringServices, true, false, false, true, .failed("Fixture discovery failure")),
    ("readyStatusWithoutTransport", .ready, .available, nil, false, true, false, true, .disconnected),
    ("transportWithoutAcknowledgement", .connected("Fixture band"), .available, nil, true, false, false, true, .preparingNotifications),
    ("foundIsNotConnected", .deviceFound("Fixture band"), .available, nil, false, false, false, false, .scanning)
]
var stateResults = [[String: Any]]()
for (name, status, bluetooth, setup, link, handshake, sync, saved, expected) in states {
    let result = BandConnectionPresentation(status: status, bluetooth: bluetooth, setup: setup,
        linkConnected: link, handshakeConfirmed: handshake, syncActive: sync, hasSavedBand: saved)
    precondition(result == expected, "Incorrect presentation: \(name)")
    if result.isReady { precondition(link && handshake && bluetooth == .available) }
    stateResults.append(["case": name, "title": result.title, "is_ready": result.isReady,
                         "in_progress": result.inProgress])
}
let observed = Date(timeIntervalSince1970: 2_000)
let batteries: [(String, Int?, Date?, Date?, Bool, Double, String, Bool, Bool)] = [
    ("fresh", 70, observed, nil, true, 60, "70%", true, false),
    ("freshLow", 19, observed, nil, true, 60, "19%", true, true),
    ("lowBoundary", 20, observed, nil, true, 60, "20%", true, false),
    ("observedZero", 0, observed, nil, true, 60, "0%", true, true),
    ("lastCurrentSecond", 70, observed, nil, true, 1_799, "70%", true, false),
    ("expiryBoundary", 19, observed, nil, true, 1_800, "19% last", false, false),
    ("stale", 19, observed, nil, true, 2_000, "19% last", false, false),
    ("disconnected", 70, observed, nil, false, 60, "70% last", false, false),
    ("noObservation", 70, nil, nil, true, 60, "70% last", false, false),
    ("cachedOnly", 70, nil, observed, true, 60, "70% last", false, false),
    ("missing", nil, observed, observed, true, 60, "—", false, false),
    ("futureObservation", 70, observed, nil, true, -1, "70% last", false, false)
]
var batteryResults = [[String: Any]]()
for (name, percent, currentAt, cachedAt, connected, offset, label, current, low) in batteries {
    let result = BandBatteryPresentation(percent: percent, currentLinkObservedAt: currentAt,
        cachedObservedAt: cachedAt, connected: connected, now: observed.addingTimeInterval(offset))
    precondition(result.compactText == label, "Incorrect battery label: \(name)")
    precondition(result.isCurrent == current && result.isLow == low, "Incorrect battery freshness: \(name)")
    if percent == nil { precondition(result.observedAt == nil && result.accessibilityText == "Battery level unavailable") }
    batteryResults.append(["case": name, "label": result.compactText,
                           "is_current": result.isCurrent, "is_low": result.isLow,
                           "accessibility": result.accessibilityText])
}
let result: [String: Any] = ["connection_cases": stateResults, "battery_cases": batteryResults,
                           "checks_passed": states.count + batteries.count,
                           "scope": "Synthetic presentation inputs; no BLE, SwiftUI rendering or hardware verification"]
let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
print(String(decoding: data, as: UTF8.self))
'''


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[3])
    parser.add_argument("--swift-compiler", default=shutil.which("swiftc"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not args.swift_compiler:
        parser.error("Swift compiler required; pass --swift-compiler /path/to/swiftc")
    status_path = args.repo / "ios/Strap/Band/BandLink.swift"
    presentation_path = args.repo / "ios/Strap/Band/BandDevicePresentation.swift"
    status_source = status_path.read_text()
    presentation_source = presentation_path.read_text()
    # Extract unchanged declarations rather than a translated implementation.
    status = status_source[status_source.index("enum BandStatus: Equatable {"):status_source.index("\nstruct BandHelloExchange {")]
    presentation = presentation_source[:presentation_source.index("\nextension BandLink {")]
    generated = "import Foundation\n" + status + "\n" + presentation + "\n" + DRIVER
    with tempfile.TemporaryDirectory(prefix="strap-ui-presentation-") as temporary:
        source = Path(temporary) / "main.swift"
        binary = Path(temporary) / "presentation-check"
        source.write_text(generated)
        subprocess.run([args.swift_compiler, str(source), "-o", str(binary)], check=True)
        run = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
        result = json.loads(run.stdout)
    result["source_sha256"] = {
        str(path.relative_to(args.repo)): hashlib.sha256(path.read_bytes()).hexdigest()
        for path in (status_path, presentation_path)
    }
    result["generated_source_sha256"] = hashlib.sha256(generated.encode()).hexdigest()
    result["compiler"] = subprocess.run([args.swift_compiler, "--version"], check=True,
                                        text=True, capture_output=True).stdout.strip()
    output = json.dumps(result, indent=2, ensure_ascii=False) + "\n"
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(output)
    print(output, end="")


if __name__ == "__main__":
    main()
