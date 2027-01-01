"""Strict IPA font inventory and byte checks for both STRAP bundle layouts."""
from pathlib import Path
from zipfile import ZipFile

from scripts.prepare_private_typography import FACES

APP = "Payload/Strap.app/"
WATCH = APP + "Watch/StrapWatch.app/"


def font_payload_checks(ipa: ZipFile, staging: Path, includes_watch: bool) -> dict[str, bool]:
    # XcodeGen copies the approved resource folder to each application target.
    # The iPhone-only archive must never contain the Watch copy.
    roots = (APP, WATCH) if includes_watch else (APP,)
    expected = {root + f"PrivateFontResources/{face}.ttf" for root in roots for face in FACES}
    actual = [name for name in ipa.namelist() if name.lower().endswith((".ttf", ".otf"))]
    names = set(actual)
    return {
        "only approved font resources": names == expected and len(actual) == len(expected),
        "original font files": all(
            name in names and ipa.read(name) == (staging / Path(name).name).read_bytes()
            for name in expected
        ),
    }
