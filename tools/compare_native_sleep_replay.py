#!/usr/bin/env python3
"""Compare exact Git revisions using their existing native Swift sleep replay.
Local-only: no capture uploads, production source changes or physiological tuning.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import subprocess
import tempfile
from datetime import datetime
from zoneinfo import ZoneInfo

def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()

def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()

def epoch(value):
    dt = datetime.fromisoformat(value.replace("Z", "+00:00"))
    if dt.tzinfo is None:
        raise ValueError("Replay timestamp lacks timezone")
    return dt.timestamp()

def parse(stdout):
    capture = []
    nights = []
    for line in stdout.splitlines():
        item = json.loads(line)
        if item.get("kind") == "capture":
            capture.append(item)
        elif item.get("kind") == "sleep":
            if epoch(item["wake"]) <= epoch(item["onset"]):
                raise ValueError("Invalid sleep interval")
            for key in ("durationSeconds", "lightMinutes", "deepMinutes", "remMinutes", "awakeMinutes"):
                val = item[key]
                if not isinstance(val, (float, int)) or isinstance(val, bool) or not math.isfinite(val) or val < 0:
                    raise ValueError("Invalid sleep metric: " + key)
            nights.append(item)
    if len(capture) != 1 or not isinstance(capture[0].get("records"), int) or capture[0]["records"] <= 0:
        raise ValueError("Missing or empty capture metadata")
    nights.sort(key=lambda n: epoch(n["onset"]))
    return capture[0], nights

def compare(before, after, limits):
    # Strict chronological pairing only if session counts agree and windows overlap.
    if not before or not after or len(before) != len(after):
        return {"status": "REVIEW", "reason": "empty or changed session count", "comparisons": []}
    rows = []
    for a, b in zip(before, after):
        if max(epoch(a["onset"]), epoch(b["onset"])) >= min(epoch(a["wake"]), epoch(b["wake"])):
            return {"status": "REVIEW", "reason": "session pairing ambiguous", "comparisons": rows}
        row = {
            "baseline": a, "candidate": b,
            "onsetDeltaSeconds": epoch(b["onset"]) - epoch(a["onset"]),
            "wakeDeltaSeconds": epoch(b["wake"]) - epoch(a["wake"]),
            "durationDeltaSeconds": b["durationSeconds"] - a["durationSeconds"],
        }
        for key in ("lightMinutes", "deepMinutes", "remMinutes", "awakeMinutes"):
            row[key + "Delta"] = b[key] - a[key]
        row["withinLimits"] = all(abs(row[k]) <= v for k, v in limits.items())
        rows.append(row)
    return {"status": "PASS" if all(r["withinLimits"] for r in rows) else "REVIEW", "comparisons": rows}

def replay(repo, ref, capture, env, timeout):
    with tempfile.TemporaryDirectory(prefix="strap-replay-") as td:
        checkout = Path(td) / "checkout"
        git(repo, "worktree", "add", "--detach", str(checkout), ref)
        try:
            shell = checkout / "tools/replay_sleep_export.sh"
            adapter = checkout / "tools/replay_sleep_export.swift"
            adapter_hashes = {p.name: digest(p) for p in (shell, adapter)}
            result = subprocess.run(["bash", str(shell), str(capture)], cwd=checkout,
                                    env=env, text=True, capture_output=True, timeout=timeout)
            if result.returncode:
                raise RuntimeError("Native replay failed at " + ref + ": " + result.stderr[-2000:])
            metadata, nights = parse(result.stdout)
            return {"commit": ref, "adapters": adapter_hashes, "capture": metadata, "nights": nights}
        finally:
            git(repo, "worktree", "remove", "--force", str(checkout))

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    p.add_argument("--baseline", required=True)
    p.add_argument("--candidate", required=True)
    p.add_argument("--capture", required=True, type=Path)
    p.add_argument("--timezone", required=True)
    p.add_argument("--onset-limit", required=True, type=float, help="Allowed change in seconds")
    p.add_argument("--wake-limit", required=True, type=float)
    p.add_argument("--duration-limit", required=True, type=float)
    p.add_argument("--timeout", type=int, default=900)
    args = p.parse_args()
    limits = dict(onsetDeltaSeconds=args.onset_limit, wakeDeltaSeconds=args.wake_limit,
                  durationDeltaSeconds=args.duration_limit)
    if any(not math.isfinite(v) or v < 0 for v in limits.values()) or args.timeout <= 0:
        p.error("Limits must be finite and nonnegative; timeout positive")
    ZoneInfo(args.timezone)
    repo = args.repo.resolve()
    capture = args.capture.resolve(strict=True)
    if not capture.is_file():
        p.error("Capture must be a local CSV file")
    env = dict(os.environ, TZ=args.timezone)
    before = git(repo, "rev-parse", "--verify", "--end-of-options", args.baseline + "^{commit}")
    after = git(repo, "rev-parse", "--verify", "--end-of-options", args.candidate + "^{commit}")
    report = {"schema": 1, "scope": "native detector/stager only; not physiological accuracy or IPA approval",
              "captureSHA256": digest(capture), "timezone": args.timezone, "limitsSeconds": limits}
    try:
        # Copy once so both executions see identical private input bytes.
        with tempfile.TemporaryDirectory(prefix="strap-capture-") as td:
            import shutil
            snapshot = Path(td) / "capture.csv"
            shutil.copyfile(capture, snapshot)
            if digest(snapshot) != report["captureSHA256"]:
                raise ValueError("Capture changed during copy")
            report["baseline"] = replay(repo, before, snapshot, env, args.timeout)
            report["candidate"] = replay(repo, after, snapshot, env, args.timeout)
            a, b = report["baseline"], report["candidate"]
            report["comparison"] = compare(a["nights"], b["nights"], limits)
            if a["capture"] != b["capture"] or a["adapters"] != b["adapters"]:
                report["comparison"]["status"] = "REVIEW"
                report["comparison"]["adapterOrInputMetadataChanged"] = True
            if a["capture"].get("timezone") != args.timezone or b["capture"].get("timezone") != args.timezone:
                report["comparison"]["status"] = "REVIEW"
                report["comparison"]["timezoneRequiresReview"] = True
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as exc:
        report["comparison"] = {"status": "ERROR", "reason": str(exc)}
    print(json.dumps(report, indent=2, allow_nan=False))
    return {"PASS": 0, "REVIEW": 1, "ERROR": 2}[report["comparison"]["status"]]

if __name__ == "__main__":
    raise SystemExit(main())
