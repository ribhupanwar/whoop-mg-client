#!/usr/bin/env python3
"""Check this UI mission's protected source equality against its audited base.

Read-only; not a replacement for the repository's behavioral freeze CI.
"""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOTS = ("ios/Strap/Analysis/", "ios/Strap/Band/", "whoop/", "ios/WatchRunCore/")
EXACT = {
    "ios/Strap/AppStore.swift", "ios/Strap/BandLink.swift", "ios/Strap/WorkoutRecorder.swift",
    "ios/Strap/WorkoutSession.swift", "ios/Strap/ActivityStore.swift", "ios/StrapWatch/StrapWatchApp.swift",
    "ios/project.yml", "docs/algorithm-freeze.json", "scripts/check_algorithm_freeze.py",
    ".github/workflows/algorithm-freeze.yml", "AGENTS.md", "docs/ALGORITHM_FREEZE.md",
}

def run() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="b691b6aae15f76c8529c53ef4fc2ae1ae2729d79")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[2]
    def git(*arguments: str) -> bytes:
        return subprocess.check_output(["git", "-C", str(repo), *arguments])
    tracked = git("ls-files", "-z").decode().split("\0")
    paths = sorted(p for p in tracked if p and (p.startswith(ROOTS) or p in EXACT))
    changed = []
    for relative in paths:
        path = repo / relative
        original = git("show", args.base + ":" + relative)
        if not path.is_file() or hashlib.sha256(path.read_bytes()).digest() != hashlib.sha256(original).digest():
            changed.append(relative)
    result = {
        "base": args.base, "checked_files": len(paths), "changed_files": changed,
        "scope": "Production physiology, band protocol, recording/storage models, WatchRunCore, production Watch entry, packaging and freeze guards",
        "evidence": "VERIFIED source equality; native behavior still requires CI",
    }
    text = json.dumps(result, indent=2) + "\n"
    if args.output:
        args.output.write_text(text)
    print(text, end="")
    raise SystemExit(bool(changed))

if __name__ == "__main__":
    run()
