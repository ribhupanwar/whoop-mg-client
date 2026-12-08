#!/usr/bin/env python3
"""Stage the owner's licensed STRAP fonts for the opt-in private build."""

import argparse
import hashlib
from io import BytesIO
from pathlib import Path

from fontTools.ttLib import TTFont


FACES = (
    "ProximaNova-Regular", "ProximaNova-Light", "ProximaNova-Bold",
    "ProximaNova-RegularIt", "ProximaNova-LightIt", "ProximaNova-BoldIt",
    "ProximaNova-Medium", "ProximaNova-Semibold",
    "DINPro-Regular", "DINPro-Light", "DINPro-Bold",
)

# Only the two known historical blobs may have their SFNT name metadata repaired.
HISTORICAL_REPAIRS = {
    "ProximaNova-Medium": (
        "proxima-nova-medium.ttf",
        "4e8af856d8e9ed09b0bdf9eb33c5fc52bd03e4ede547e0ea4681fb056930ff2b",
    ),
    "ProximaNova-Semibold": (
        "proxima-nova-semibold.ttf",
        "4a6f06adb746acee535e07ee3a8e1edaa8decb1b27057f0ed232d152153cbbee",
    ),
}


def prepare_face(source: Path, face: str) -> bytes:
    canonical = source / f"{face}.ttf"
    historical, digest = HISTORICAL_REPAIRS.get(face, (canonical.name, None))
    path = canonical if canonical.is_file() else source / historical
    data = path.read_bytes()

    with TTFont(BytesIO(data), recalcBBoxes=False, recalcTimestamp=False) as font:
        records = [record for record in font["name"].names if record.nameID == 6]
        names = {record.toUnicode() for record in records}
        if names == {face}:
            return data
        if hashlib.sha256(data).hexdigest() != digest or names != {face, "OTS-derived-font"}:
            raise ValueError(f"{path.name} has unexpected PostScript names: {sorted(names)}")
        for record in records:
            if record.toUnicode() == "OTS-derived-font":
                record.string = face
        output = BytesIO()
        font.save(output)
        return output.getvalue()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Directory containing licensed font files")
    parser.add_argument("--output", type=Path, default=Path("ios/PrivateFontResources"))
    args = parser.parse_args()
    try:
        prepared = {face: prepare_face(args.source, face) for face in FACES}
        # An owner-provided medium face is optional; do not require new font files.
        if (args.source / "DINPro-Medium.ttf").is_file():
            prepared["DINPro-Medium"] = prepare_face(args.source, "DINPro-Medium")
        args.output.mkdir(parents=True, exist_ok=True)
        for face, data in prepared.items():
            (args.output / f"{face}.ttf").write_bytes(data)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{error}\n")
    print(f"Prepared {len(prepared)} private faces in {args.output}")


if __name__ == "__main__":
    main()
