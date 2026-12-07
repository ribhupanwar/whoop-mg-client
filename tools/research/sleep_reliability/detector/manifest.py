#!/usr/bin/env python3
"""Write or verify the complete portable research artifact's SHA-256 inventory."""
import argparse
import hashlib
from pathlib import Path

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--check", action="store_true")
args = parser.parse_args()
root = Path(__file__).resolve().parent
target = root / "MANIFEST_SHA256.txt"
paths = sorted(p for p in root.rglob("*") if p.is_file() and p != target
               and "__pycache__" not in p.parts and p.suffix != ".pyc")
text = "".join(hashlib.sha256(path.read_bytes()).hexdigest() + "  "
               + path.relative_to(root).as_posix() + "\n" for path in paths)
if args.check:
    if not target.exists() or target.read_text() != text:
        raise SystemExit("Manifest mismatch or missing artifact: run with no --check only for a deliberate new package.")
    print(f"Verified {len(paths)} files; manifest excludes itself and Python bytecode caches.")
else:
    target.write_text(text)
    print(f"Wrote hashes for {len(paths)} files.")
