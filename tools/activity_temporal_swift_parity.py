"""Check the Swift offline confirmer against exhaustive and public replay streams."""

import argparse
from itertools import product
import json
from pathlib import Path
import subprocess
import sys

from tools.activity_dsads_cardio_confusions import LABELS, UNKNOWN
from tools.activity_temporal_elliptical import ELLIPTICAL, confirm_elliptical


def exhaustive_inputs():
    decision_pairs = [(label, label) for label in (UNKNOWN, *LABELS)] + [(UNKNOWN, ELLIPTICAL)]
    observations = [
        {"joinsPrevious": joins, "baseline": baseline, "rescue": rescue}
        for joins, (baseline, rescue) in product((False, True), decision_pairs)
    ]
    cases = {"synthetic/empty": {"input": [], "expected": []}}
    for index, stream in enumerate(product(observations, repeat=3)):
        expected = list(confirm_elliptical(
            (row["joinsPrevious"] for row in stream),
            (row["baseline"] for row in stream),
            (row["rescue"] for row in stream),
        ))
        cases[f"synthetic/{index}"] = {"input": stream, "expected": expected}
    return cases


def verify(command, paths):
    cases = exhaustive_inputs()
    for index, path in enumerate(paths):
        streams = json.loads(path.read_text(encoding="utf-8"))
        cases.update((f"public/{index}/{name}", case) for name, case in streams.items())
    request = json.dumps({name: case["input"] for name, case in cases.items()})
    run = subprocess.run(command, input=request, encoding="utf-8", stdout=subprocess.PIPE, check=True)
    observed = json.loads(run.stdout)
    if observed.keys() != cases.keys():
        raise ValueError("Swift parity output has missing or unexpected streams")
    for name, case in cases.items():
        if observed[name] != case["expected"]:
            raise ValueError(f"Swift parity mismatch for {name}")
    return {
        "streams": len(cases),
        "windows": sum(len(case["expected"]) for case in cases.values()),
        "public_streams": sum(name.startswith("public/") for name in cases),
        "public_windows": sum(len(case["expected"]) for name, case in cases.items() if name.startswith("public/")),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__, usage="%(prog)s [--cases PATH] -- SWIFT_COMMAND [ARG ...]")
    parser.add_argument("--cases", action="append", default=[], type=Path)
    args = sys.argv[1:]
    if "--" not in args or args[-1] == "--":
        parser.error("provide the Swift executable or launch command after --")
    separator = args.index("--")
    options = parser.parse_args(args[:separator])
    print(json.dumps(verify(args[separator + 1:], options.cases), indent=2))


if __name__ == "__main__":
    main()
