"""Verify the bundled Food Diary reference values against a local official USDA ZIP.

No network access, user data, or generated edits. Obtain the CC0 archive from
the source identified in docs/FOOD_DIARY.md; exact archive SHA is enforced.
"""
import argparse
import csv
from decimal import Decimal
import hashlib
import io
import json
from pathlib import Path
import re
import zipfile

EXPECTED_SHA = "b80817294b8850530aaedf2e515c02593b1824f763a0ff356e5c2081643e6fd0"
NUTRIENTS = {"1008": "energy", "1003": "protein", "1005": "carbohydrates",
             "1004": "fat", "1079": "fiber", "2000": "sugars", "1093": "sodium"}
ROW = re.compile(
    r'\.init\(id: ("[^"]+"), name: ("(?:[^"\\]|\\.)*"), description: ("(?:[^"\\]|\\.)*"), '
    r'nutrients: \.init\(values: (\[.*\])\)\),'
)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("archive", type=Path)
    ap.add_argument("--catalog", type=Path,
                    default=Path(__file__).resolve().parents[1] / "ios/Strap/Analysis/FoodReferenceCatalog.swift")
    args = ap.parse_args()
    digest = hashlib.sha256()
    with args.archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != EXPECTED_SHA:
        raise SystemExit("Unexpected archive SHA-256; no catalog claims verified.")
    selected = {}
    for line in args.catalog.read_text(encoding="utf-8").splitlines():
        m = ROW.search(line)
        if m:
            ident, _, description = [json.loads(m.group(i)) for i in (1, 2, 3)]
            values = json.loads("{" + m.group(4)[1:-1] + "}", parse_int=Decimal, parse_float=Decimal)
            if ident in selected:
                raise SystemExit("Duplicate catalog identity " + ident)
            selected[ident] = (description, values)
    if len(selected) != 20:
        raise SystemExit("Unexpected reference count")
    with zipfile.ZipFile(args.archive) as archive:
        def records(name):
            paths = [p for p in archive.namelist() if p.endswith("/" + name)]
            if len(paths) != 1:
                raise SystemExit("Missing or duplicate official source table")
            with archive.open(paths[0]) as stream:
                yield from csv.DictReader(io.TextIOWrapper(stream, encoding="utf-8"))

        descriptions = {r["fdc_id"]: r["description"] for r in records("food.csv") if r["fdc_id"] in selected}
        verified = {ident: {} for ident in selected}
        for row in records("food_nutrient.csv"):
            ident = row["fdc_id"]
            nutrient = NUTRIENTS.get(row["nutrient_id"])
            if ident in verified and nutrient and row["amount"]:
                if nutrient in verified[ident]:
                    raise SystemExit("Ambiguous official value")
                verified[ident][nutrient] = Decimal(row["amount"])
    for ident, (description, values) in selected.items():
        if descriptions.get(ident) != description or verified[ident] != values:
            raise SystemExit("Catalog differs from official source: " + ident)
    print(f"Verified {len(selected)} source food IDs, descriptions and {sum(map(len, verified.values()))} exact nutrient values.")


if __name__ == "__main__":
    main()
