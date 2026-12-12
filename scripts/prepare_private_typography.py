#!/usr/bin/env python3
"""Prepare the owner's licensed STRAP fonts for an app bundle or local import."""

from __future__ import annotations

import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import struct
import subprocess
from tempfile import NamedTemporaryFile


REVISION = "cad1338d0504faa86886ee8af2e897cfaff3b158"
REPOSITORY = Path(__file__).resolve().parents[1]
FONT_PATH = "ios/Strap/Fonts"

# Verify the original face bytes even in a fresh, shallow release checkout.
SOURCE_HASHES = {
    "ProximaNova-Regular": "edfd5eb95afd1938b9ccd930d6de231bfbd8d04f91e5284e777d2a5bb4cccc9b",
    "ProximaNova-Light": "b706a04c75a4f653bf4abb8290f22e4b08309ac0ea03418e58770cfed5a87551",
    "ProximaNova-Bold": "f98d53c3c3a2b4eb912b7013284a9e2f148c5ef1c34433cdadd1372960f3ea08",
    "ProximaNova-RegularIt": "1e23af806ca07e1b1c322a674ae06d757f66e0f5ce5989fd27614ed19e4472cd",
    "ProximaNova-LightIt": "548b58072eb0d076ef56120e99ced910034cf6e99853734bcf0ed631c6ab9d8e",
    "ProximaNova-BoldIt": "d5036cbb9ab835d1094657161bff0ae2a2743e562a9d370424a6ec5f46dc1520",
    "ProximaNova-Medium": "4e8af856d8e9ed09b0bdf9eb33c5fc52bd03e4ede547e0ea4681fb056930ff2b",
    "ProximaNova-Semibold": "4a6f06adb746acee535e07ee3a8e1edaa8decb1b27057f0ed232d152153cbbee",
    "DINPro-Regular": "617311af2fbd10bf1a1c15643661740c83fb812ac56fcd83478c00e239eb5080",
    "DINPro-Light": "f26fe203a4ca1f9bcb69ca93a33c8df19a3656e1a4a634d92f4aac53036d269e",
    "DINPro-Bold": "0a6677813cbf7951ab1a03606e768554ad6d7705795af2ca1ab5c76285108e17",
}

FACES = tuple(SOURCE_HASHES)
HISTORICAL_NAMES = {
    "ProximaNova-Medium": "proxima-nova-medium.ttf",
    "ProximaNova-Semibold": "proxima-nova-semibold.ttf",
}


def checksum(data: bytes | bytearray) -> int:
    padded = bytes(data) + bytes(-len(data) % 4)
    return sum(word for (word,) in struct.iter_unpack(">I", padded)) & 0xFFFFFFFF


def repair_name_table(table: bytes, face: str) -> bytearray:
    _, count, storage = struct.unpack_from(">HHH", table)
    fixed = bytearray(table)
    name = face.encode("ascii")
    for index in range(count):
        record = 6 + index * 12
        platform, encoding, _, name_id, length, offset = struct.unpack_from(">6H", table, record)
        if (platform, encoding, name_id) != (1, 0, 6):
            continue
        if table[storage + offset : storage + offset + length] != b"OTS-derived-font":
            continue
        struct.pack_into(">HH", fixed, record + 8, len(name), len(fixed) - storage)
        fixed.extend(name)
        return fixed
    raise ValueError(f"{face} is missing its historical Macintosh name record")


def repair_historical_font(data: bytes, face: str) -> bytes:
    # The input digest is checked before this runs. Repack the SFNT tables and
    # update checksums while preserving the actual font tables byte for byte.
    table_count = struct.unpack_from(">H", data, 4)[0]
    fixed = bytearray(data[: 12 + 16 * table_count])
    head_offset = None
    for index in range(table_count):
        record = 12 + index * 16
        tag, _, offset, length = struct.unpack_from(">4sIII", data, record)
        table = data[offset : offset + length]
        position = len(fixed)
        if tag == b"name":
            table = repair_name_table(table, face)
        elif tag == b"head":
            head_offset = position
            table = table[:8] + bytes(4) + table[12:]
        fixed.extend(table)
        fixed.extend(bytes(-len(table) % 4))
        struct.pack_into(">III", fixed, record + 4, checksum(table), position, len(table))
    if head_offset is None:
        raise ValueError(f"{face} is missing its SFNT header")
    struct.pack_into(">I", fixed, head_offset + 8, (0xB1B0AFBA - checksum(fixed)) & 0xFFFFFFFF)
    return bytes(fixed)


def prepare_face(data: bytes, face: str) -> bytes:
    if hashlib.sha256(data).hexdigest() == SOURCE_HASHES[face]:
        if face in HISTORICAL_NAMES:
            return repair_historical_font(data, face)
        return data

    # Accept already-normalized copies in the owner-provided import path.
    # This dependency is unnecessary when embedding the pinned repo fonts.
    from fontTools.ttLib import TTFont

    with TTFont(BytesIO(data)) as font:
        names = {record.toUnicode() for record in font["name"].names if record.nameID == 6}
        if names != {face}:
            raise ValueError(f"{face} has unexpected PostScript names: {sorted(names)}")
    return data


def repository_fonts() -> dict[str, bytes]:
    git = ["git", "-C", str(REPOSITORY)]
    obj = f"{REVISION}:{FONT_PATH}"
    if subprocess.run([*git, "cat-file", "-e", obj], stderr=subprocess.DEVNULL).returncode:
        subprocess.run([*git, "fetch", "--no-tags", "--depth=1", "origin", REVISION], check=True)

    fonts = {}
    for face in FACES:
        filename = HISTORICAL_NAMES.get(face, face + ".ttf")
        data = subprocess.check_output([*git, "show", f"{obj}/{filename}"])
        if hashlib.sha256(data).hexdigest() != SOURCE_HASHES[face]:
            raise ValueError(f"The repository font does not match the licensed original: {filename}")
        fonts[face] = prepare_face(data, face)
    return fonts


def local_fonts(directory: Path) -> dict[str, bytes]:
    fonts = {}
    for face in FACES:
        canonical = directory / (face + ".ttf")
        historical = directory / HISTORICAL_NAMES.get(face, canonical.name)
        path = canonical if canonical.is_file() else historical
        fonts[face] = prepare_face(path.read_bytes(), face)
    return fonts


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, nargs="?", help="Directory containing licensed font files")
    parser.add_argument("--from-repository", action="store_true")
    parser.add_argument("--output", type=Path, default=REPOSITORY / "ios/PrivateFontResources")
    args = parser.parse_args()
    if args.from_repository == (args.source is not None):
        parser.error("choose --from-repository or a source directory")

    try:
        fonts = repository_fonts() if args.from_repository else local_fonts(args.source)
        args.output.mkdir(parents=True, exist_ok=True)
        for face, data in fonts.items():
            destination = args.output / (face + ".ttf")
            if destination.is_file() and destination.read_bytes() == data:
                continue
            with NamedTemporaryFile(dir=args.output, delete=False) as pending:
                pending.write(data)
            Path(pending.name).replace(destination)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Could not prepare STRAP fonts: {error}\n")
    print(f"Prepared {len(fonts)} licensed STRAP faces")


if __name__ == "__main__":
    main()
