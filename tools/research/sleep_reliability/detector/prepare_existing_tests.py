#!/usr/bin/env python3
"""Copy exact existing detector tests for a direct-source Linux XCTest runner.

Only the @testable module import is removed; Foundation is imported explicitly.
The early-evening file's final CaptureSummary/DailyAnalysis integration test is
excluded at a named boundary because those app-wide dependencies are outside
this detector runner. Its first eight test bodies and shared fixtures stay exact.
"""
from pathlib import Path
import re
import sys

repo_root, build_dir = map(Path, sys.argv[1:])
test_files = [
    "SleepBathroomBreakMergingTests.swift",
    "SleepDetectInvalidMotionTests.swift",
    "SleepEarlyEveningAndWakeGapRegressionTests.swift",
]
main = ["import XCTest", ""]
cases = ["testCase(SleepDetectFragmentEntryReproducer.allTests)"]
for filename in test_files:
    source = (repo_root / "ios/StrapTests" / filename).read_text()
    if filename == "SleepEarlyEveningAndWakeGapRegressionTests.swift":
        marker = "    func testDaytimeActigraphyPrefixSleepRollsGapAtWakeAndExtendedAwakeTailFinalizeDec05Pipeline()"
        assert source.count(marker) == 1
        source = source[:source.index(marker)] + "}\n"
    assert source.count("@testable import Strap\n") == 1
    standalone = "import Foundation\n" + source.replace("@testable import Strap\n", "", 1)
    (build_dir / ("Existing_" + filename)).write_text(standalone)
    class_name = re.search(r"^final class (\w+): XCTestCase", source, re.MULTILINE).group(1)
    names = re.findall(r"^    func (test\w+)\(\)", source, re.MULTILINE)
    assert names, filename
    table = class_name + "_tests"
    main.append(f"let {table}: [(String, ({class_name}) -> () throws -> Void)] = [")
    main.extend(f'    ("{name}", {class_name}.{name}),' for name in names)
    main.extend(["]", ""])
    cases.append(f"testCase({table})")
    print(f"Included {class_name}: {len(names)} unchanged test bodies")
main.append("XCTMain([" + ", ".join(cases) + "])\n")
(build_dir / "main.swift").write_text("\n".join(main))
