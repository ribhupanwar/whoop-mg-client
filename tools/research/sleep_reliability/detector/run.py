#!/usr/bin/env python3
"""Native detector regression using immutable source or the current integration.

No repository file is modified. Requires Python 3, Swift/XCTest and patch.
Reference mode intentionally exits 1 on the new fragment-entry assertion.
"""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from source_selection import collect, REFERENCE_COMMIT, INTEGRATION_BASE, sha256

HERE = Path(__file__).resolve().parent


def find_repo(explicit):
    if explicit:
        root = Path(explicit).resolve()
        if not (root / "ios/Strap/Analysis/SleepDetect.swift").is_file():
            raise SystemExit("--repo does not contain ios/Strap/Analysis/SleepDetect.swift")
        return root
    for root in HERE.parents:
        if (root / "ios/Strap/Analysis/SleepDetect.swift").is_file():
            return root
    raise SystemExit("integrated mode requires a containing checkout or --repo PATH")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["reference", "candidate", "integrated"], nargs="?", default="reference")
    parser.add_argument("suite", choices=["fixture", "existing"], nargs="?", default="existing")
    parser.add_argument("--repo", help="working checkout for integrated mode only")
    parser.add_argument("--swiftc", default=os.environ.get("SWIFTC", "swiftc"))
    parser.add_argument("--evidence-dir", type=Path, help="save actual compile/test logs and source manifest here")
    args = parser.parse_args()
    toolchain = shutil.which(args.swiftc)
    if not toolchain:
        raise SystemExit("Swift compiler missing: put swiftc on PATH or set SWIFTC / --swiftc.")
    evidence = args.evidence_dir.resolve() if args.evidence_dir else None
    if evidence:
        evidence.mkdir(parents=True, exist_ok=True)
        if any((evidence / n).exists() for n in ["manifest.json", "compile.log", "test.log"]):
            raise SystemExit("Evidence directory already contains a run; use a new directory.")

    snapshot_root = HERE / "reference_sources"
    snapshot = json.loads((snapshot_root / "snapshot_manifest.json").read_text())
    manifest = {
        "started_at_utc": datetime.now(timezone.utc).isoformat(),
        "mode": args.mode,
        "suite": args.suite,
        "reference_commit": REFERENCE_COMMIT,
        "integration_base": INTEGRATION_BASE,
        "swift_version": subprocess.check_output([toolchain, "--version"], text=True).strip(),
        "environment_TZ": "UTC",
        "fixture_calendar": "Asia/Kolkata",
        "input_kind": "synthetic one-Hz records; no device or PSG capture",
        "source_mutation": "temporary candidate only" if args.mode == "candidate" else "none by runner",
        "full_ios_suite": False,
        "full_publication_path": False,
    }
    if args.mode == "integrated":
        root = find_repo(args.repo)
        selected, source_metadata = collect(lambda p: (root / p).read_bytes(), lambda p: (root / p).is_file())
        head = subprocess.run(["git", "rev-parse", "HEAD"], cwd=root, capture_output=True, text=True)
        manifest["working_checkout_head"] = head.stdout.strip() if head.returncode == 0 else None
        manifest["source_origin"] = "current working production files, including uncommitted changes"
    else:
        selected, source_metadata = {}, snapshot["sources"]
        for name, metadata in source_metadata.items():
            data = (snapshot_root / name).read_bytes()
            if sha256(data) != metadata["compiled_sha256"]:
                raise SystemExit(f"Reference source hash mismatch: {name}")
            selected[name] = data
        manifest["source_origin"] = "bundled immutable exact-source snapshot at reference_commit"
    manifest["sources"] = source_metadata
    manifest["fixture_sha256"] = sha256((HERE / "SleepDetectFragmentEntryReproducer.swift").read_bytes())
    manifest["existing_tests"] = snapshot["tests"] if args.suite == "existing" else {}

    def save_manifest():
        if evidence:
            (evidence / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")

    with tempfile.TemporaryDirectory(prefix="strap-detector-") as directory:
        build = Path(directory)
        for name, data in selected.items():
            (build / name).write_bytes(data)
        if args.mode == "candidate":
            patch = HERE / "fragment_entry_candidate.patch"
            subprocess.run(["patch", "--batch", "--forward", str(build / "SleepDetect.swift"), str(patch)], check=True)
            manifest["candidate_patch_sha256"] = sha256(patch.read_bytes())
        manifest["compiled_detector_sha256"] = sha256((build / "SleepDetect.swift").read_bytes())
        shutil.copyfile(HERE / "main.swift", build / "main.swift")
        if args.suite == "existing":
            # Same historical 27 test bodies in every mode. This avoids attributing
            # concurrent test edits to the reference experiment.
            for name, metadata in snapshot["tests"].items():
                if sha256((snapshot_root / "ios/StrapTests" / name).read_bytes()) != metadata["sha256"]:
                    raise SystemExit(f"Reference test hash mismatch: {name}")
            subprocess.run([sys.executable, str(HERE / "prepare_existing_tests.py"),
                            str(snapshot_root), str(build)], check=True)
        else:
            for name in ["SleepStager.swift", "SleepStagerPersonalization.swift", "SleepStagerReplay.swift"]:
                (build / name).unlink(missing_ok=True)
        sources = sorted(build.glob("*.swift")) + [HERE / "SleepDetectFragmentEntryReproducer.swift"]
        binary = build / "lifecycle-reproducer"
        compile_args = [toolchain, "-O", "-module-cache-path", str(build / "modules")]
        compile_args += [str(p) for p in sources] + ["-o", str(binary)]
        manifest["compiled_file_names"] = [p.name for p in sources]
        manifest["compiler_flags"] = ["-O", "-module-cache-path <temporary>/modules"]
        save_manifest()
        print(f"Compiling {args.mode} {args.suite}; complete SleepDetect/Hrv source; {len(sources)} Swift files", flush=True)
        compiled = subprocess.run(compile_args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        manifest["compile_exit_code"] = compiled.returncode
        if evidence:
            (evidence / "compile.log").write_text(compiled.stdout)
        if compiled.stdout:
            print(compiled.stdout, end="", flush=True)
        if compiled.returncode != 0:
            manifest["finished_at_utc"] = datetime.now(timezone.utc).isoformat()
            save_manifest()
            return compiled.returncode
        env = dict(os.environ, TZ="UTC")
        tested = subprocess.run([str(binary)], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        print(tested.stdout, end="", flush=True)
        manifest["test_exit_code"] = tested.returncode
        manifest["finished_at_utc"] = datetime.now(timezone.utc).isoformat()
        if evidence:
            (evidence / "test.log").write_text(tested.stdout)
        save_manifest()
        return tested.returncode


if __name__ == "__main__":
    sys.exit(main())
