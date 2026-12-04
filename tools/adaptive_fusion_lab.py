#!/usr/bin/env python3
"""Run the offline adaptive fusion/calibration research on a local JSON file."""
import argparse
from dataclasses import asdict
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from whoop.accuracy.adaptive_fusion import Scope, Evidence, PairedNight, fuse, evaluate_calibration


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    payload = json.loads(args.input.read_text(encoding="utf-8"))
    scope = Scope(**payload["scope"])
    result = {"research_only": True, "scope": asdict(scope)}
    if "windows" in payload:
        result["windows"] = [
            asdict(fuse(scope, w["start"], w["end"],
                        [Evidence(scope=Scope(**r["scope"]),
                                  **{k: v for k, v in r.items() if k != "scope"})
                         for r in w["observations"]]))
            for w in payload["windows"]
        ]
    if "nights" in payload:
        result["calibration"] = asdict(evaluate_calibration(
            scope, [PairedNight(scope=Scope(**r["scope"]),
                                **{k: v for k, v in r.items() if k != "scope"})
                    for r in payload["nights"]], payload["cutoff"]))
    encoded = json.dumps(result, indent=2, allow_nan=False) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    else:
        print(encoded, end="")


if __name__ == "__main__":
    main()
