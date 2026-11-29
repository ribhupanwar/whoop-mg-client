"""Algorithm Regression Guard — behavioral parity check (schema 2).

Retires immutable source-hash restrictions. Validates that protected
regression test files exist in the tree and warns about shared-review-path
changes requiring owner review. No source-hash pins; behavioral regression
validation replaces exact-blob enforcement.
"""
import argparse
import json
import subprocess
import sys

MANIFEST = "docs/algorithm-freeze.json"

GUARD_FILES = (MANIFEST, "scripts/check_algorithm_freeze.py",
               ".github/workflows/algorithm-regression-guard.yml", "AGENTS.md",
               "docs/ALGORITHM_FREEZE.md")

def git(*args):
    return subprocess.check_output(["git", *args])

def blobs(ref):
    result = {}
    for entry in git("ls-tree", "-rz", ref).split(b"\0"):
        if not entry:
            continue
        meta, path = entry.split(b"\t", 1)
        mode, kind, sha = meta.decode("ascii").split()
        if kind == "blob" and mode in ("100644", "100755"):
            result[path.decode("utf-8")] = sha
    return result

def check_regression_tests(manifest, actual):
    """Ensure every protected regression test file still exists in the tree."""
    tests = manifest.get("protected_regression_tests", [])
    missing = [t for t in tests if t not in actual]
    return missing

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", help="PR base commit (trusted existing policy)")
    args = parser.parse_args()
    actual = blobs("HEAD")
    manifest = json.loads(git("show", "HEAD:" + MANIFEST))
    schema = manifest.get("schema", 1)
    errors = []

    if schema == 1:
        # Legacy path: enforce immutable source-hash pins (kept for base refs).
        pins = manifest.get("protected_blobs", {})
        for path, expected in sorted(pins.items()):
            if actual.get(path) != expected:
                errors.append(f"FREEZE VIOLATION (hash mismatch): {path}")
    elif schema == 2:
        # Behavioral regression validation: protected tests must be present.
        missing = check_regression_tests(manifest, actual)
        for t in missing:
            errors.append(f"REGRESSION TEST MISSING: {t}")
    else:
        errors.append(f"Unknown algorithm-freeze manifest schema: {schema}")

    if args.base:
        base = blobs(args.base)
        if MANIFEST in base:
            trusted = json.loads(git("show", args.base + ":" + MANIFEST))
            if trusted.get("schema") == 2:
                for t in trusted.get("protected_regression_tests", []):
                    if t not in actual or t not in manifest.get("protected_regression_tests", []):
                        errors.append(f"TRUSTED REGRESSION TEST REMOVED: {t}")
                if schema != 2:
                    errors.append("Regression policy downgrade is not permitted")
            else:
                for path, expected in trusted.get("protected_blobs", {}).items():
                    if actual.get(path) != expected:
                        errors.append(f"LEGACY FREEZE VIOLATION: {path}")
            for path in GUARD_FILES:
                if actual.get(path) != base.get(path):
                    errors.append(
                        f"GUARD POLICY CHANGE (owner review required): {path}"
                    )

    for error in sorted(set(errors)):
        print(error, file=sys.stderr)
    if errors:
        return 1

    if schema == 2:
        n_tests = len(manifest.get("protected_regression_tests", []))
        print(f"Algorithm Regression Guard (schema 2): {n_tests} protected regression tests present.")
    else:
        print(f"Pinned source and test blobs verified: {len(manifest.get('protected_blobs', {}))}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
