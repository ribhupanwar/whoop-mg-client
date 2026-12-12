#!/usr/bin/env python3
"""Run unchanged near-complete XCTest bodies against exact Swift source slices.

Adapted from the independent score_ui_probe.py research runner. No production
source is modified. Evidence is native synthetic helper execution, not an iOS
build, hardware validation, or end-to-end score/publication verification.
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile



def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", type=Path, required=True, help="Repository root; invocation cwd is immaterial")
    parser.add_argument("--ref", default="WORKTREE", help="WORKTREE snapshots current bytes; otherwise read an exact git ref")
    parser.add_argument("--swiftc", default=shutil.which("swiftc"))
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--xctest-file", type=Path, default=Path("ios/StrapTests/SleepNearCompleteBoundaryTests.swift"), help="Absolute path or path relative to --repo; bodies are unmodified")
    args = parser.parse_args()
    if not args.swiftc:
        parser.error("Supply --swiftc")
    repo, output = args.repo.resolve(), args.output.resolve()
    output.parent.mkdir(parents=True, exist_ok=True)
    build_context = tempfile.TemporaryDirectory(prefix="strap-roundoff-")
    build = Path(build_context.name)
    test_path = args.xctest_file if args.xctest_file.is_absolute() else repo / args.xctest_file
    test_path = test_path.resolve()
    commit = subprocess.check_output(["git", "-C", str(repo), "rev-parse", "HEAD" if args.ref == "WORKTREE" else args.ref + "^{commit}"]).decode().strip()
    inputs = {}

    def source(path: str) -> str:
        raw = (repo / path).read_bytes() if args.ref == "WORKTREE" else subprocess.check_output(["git", "-C", str(repo), "show", f"{commit}:{path}"])
        inputs[path] = hashlib.sha256(raw).hexdigest()
        return raw.decode()

    def save(name: str, text: str) -> None:
        (build / name).write_text(text)

    types = source("ios/Strap/Analysis/AnalysisTypes.swift")
    save("AnalysisTypes.swift", types[:types.index("struct StressSplit:")])
    session = source("ios/Strap/Analysis/SleepSession.swift")
    save("SleepSession.swift", session[:session.index("    /// Match only overlapping refinements")] + "}\n")
    coach = source("ios/Strap/SleepCoach.swift")
    start = coach.index("enum CoachFormat {")
    save("CoachFormat.swift", "import Foundation\n" + coach[start:coach.index("\n}", start) + 2] + "\n")
    test_source = None
    test_methods = []
    if args.xctest_file:
        test_source = test_path.read_bytes()
        test_text = test_source.decode()
        if test_text.count("@testable import Strap") != 1:
            raise ValueError("Expected one @testable import Strap in the supplied test")
        test_methods = re.findall(r"^    func (test\w+)\(", test_text, flags=re.MULTILINE)
        if not test_methods:
            raise ValueError("No XCTest methods found")
        save("BoundaryTests.swift", test_text.replace("@testable import Strap\n", ""))
        entries = ",\n".join(f'    ("{name}", SleepNearCompleteBoundaryTests.{name})' for name in test_methods)
        save("main.swift", "import XCTest\nXCTMain([testCase([\n" + entries + "\n])])\n")
    command = [args.swiftc, "-O", "-module-cache-path", str(build / "modules"), *map(str, sorted(build.glob("*.swift"))), "-o", str(build / "probe")]
    compiled = subprocess.run(command, capture_output=True, text=True)
    output.with_suffix(".build.log").write_text(compiled.stdout + compiled.stderr)
    manifest = {
        "ref": args.ref, "git_commit": commit, "source_sha256": inputs,
        "runner_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
        "sleep_algorithm_version": int(re.search(r"static let algorithmVersion = (\d+)", session).group(1)),
        "scope": "Native Linux XCTest on synthetic aggregate fixtures; no iOS, detector, stager, SQLite, Combine, SwiftUI, or device execution",
        "extraction": "AnalysisTypes prefix before struct StressSplit; SleepSession prefix through lifecycleID with closing brace appended; exact CoachFormat enum with Foundation import prepended",
        "compiled_sources": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(build.glob("*.swift"))},
        "build_dir": str(build), "compile_command": command, "compile_exit_code": compiled.returncode,
        "compiler_version": subprocess.check_output([args.swiftc, "--version"]).decode(),
    }
    if test_source is not None:
        manifest["xctest"] = {"original_test_file": str(test_path),
            "source_sha256": hashlib.sha256(test_source).hexdigest(), "test_methods": test_methods,
            "transformation": "Remove @testable import Strap only; compile unchanged test bodies in the same executable as exact source slices"}
    if compiled.returncode:
        output.with_suffix(".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        print(compiled.stderr)
        return compiled.returncode
    run_command = [str(build / "probe")]
    ran = subprocess.run(run_command, capture_output=True, text=True)
    manifest.update({"run_exit_code": ran.returncode, "run_stdout": ran.stdout, "run_stderr": ran.stderr})
    if args.xctest_file:
        log = ran.stdout + ran.stderr
        output.with_suffix(".test.log").write_text(log)
        counts = re.findall(r"Executed (\d+) tests?, with (\d+) failures?", log)
        output.write_text(json.dumps({"evidence": "Native Linux XCTest over exact source slices; not an iOS application build",
            "test_methods": test_methods, "executed": int(counts[-1][0]) if counts else None,
            "failures": int(counts[-1][1]) if counts else None, "exit_code": ran.returncode,
            "failed_methods": re.findall(r"Test Case 'SleepNearCompleteBoundaryTests\.(test\w+)' failed", log),
            "sleep_algorithm_version": manifest["sleep_algorithm_version"]}, indent=2) + "\n")
    if output.exists():
        manifest["output_sha256"] = hashlib.sha256(output.read_bytes()).hexdigest()
    output.with_suffix(".manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(ran.stdout + ran.stderr, end="")
    print(f"Results: {output}")
    build_context.cleanup()
    return ran.returncode


if __name__ == "__main__":
    raise SystemExit(main())
