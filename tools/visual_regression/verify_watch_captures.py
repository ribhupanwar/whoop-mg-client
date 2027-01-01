#!/usr/bin/env python3
"""Validate native Watch capture completeness and provenance, not pixel parity."""
import argparse
import hashlib
import json
from pathlib import Path

from PIL import Image


def verify(captures: Path, manifest: Path, expected_sha: str) -> dict:
    specification = json.loads(manifest.read_text())
    environment = json.loads((captures / "environment.json").read_text())
    if environment["source_sha"] != expected_sha:
        raise ValueError("Watch captures do not match the requested source SHA")
    if environment.get("mode") != "debug-simulator-shared-production-presentation":
        raise ValueError("Watch capture mode is missing or incorrect")
    fixtures = specification["fixtures"]
    names = {item["name"] for item in fixtures}
    if len(names) != len(fixtures):
        raise ValueError("Duplicate Watch fixture names")
    actual = {path.stem for path in captures.glob("*.png")}
    if actual != names:
        raise ValueError(f"Watch capture coverage mismatch: missing={sorted(names - actual)}, unexpected={sorted(actual - names)}")
    screens = []
    for fixture in fixtures:
        name = fixture["name"]
        receipt = json.loads((captures / f"{name}.json").read_text())
        if receipt.get("fixture") != name or receipt.get("sample") is not True:
            raise ValueError(f"Invalid native readiness receipt for {name}")
        if receipt.get("mode") != environment["mode"]:
            raise ValueError(f"Unexpected presentation owner for {name}")
        for key, expected in fixture["expected_values"].items():
            if receipt.get("values", {}).get(key) != expected:
                raise ValueError(f"Unexpected {key} in {name}")
        path = captures / f"{name}.png"
        with Image.open(path) as image:
            image.load()
            expected_size = tuple(round(receipt["screen_points"][key] * receipt["screen_scale"])
                                  for key in ("width", "height"))
            if image.size != expected_size:
                raise ValueError(f"Wrong native viewport in {name}: {image.size} != {expected_size}")
            if not any(low != high for low, high in image.convert("RGB").getextrema()):
                raise ValueError(f"Blank native screenshot: {name}")
            screens.append({"name": name, "component": fixture["component"],
                            "pixels": list(image.size), "sample": True,
                            "sha256": hashlib.sha256(path.read_bytes()).hexdigest()})
    return {"status": "captures-only", "source_sha": expected_sha,
            "environment": environment, "screens": screens,
            "state_evidence": "App-reported presentation inputs; manual image inspection is required",
            "limitations": specification["not_covered"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--captures", type=Path, required=True)
    parser.add_argument("--manifest", type=Path, default=Path(__file__).with_name("watch_fixtures.json"))
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--report", type=Path, required=True)
    args = parser.parse_args()
    report = verify(args.captures, args.manifest, args.source_sha)
    args.report.parent.mkdir(parents=True, exist_ok=True)
    args.report.write_text(json.dumps(report, indent=2) + "\n")
    print(f"Validated {len(report['screens'])} native Watch captures at {args.source_sha}; baseline review pending.")


if __name__ == "__main__":
    main()
