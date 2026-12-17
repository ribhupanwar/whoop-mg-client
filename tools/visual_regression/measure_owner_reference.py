#!/usr/bin/env python3
"""Measure selected regions of four owner-supplied STRAP screenshots.

Reads inputs without resizing, editing, copying or exporting image bytes. Only
JSON aggregate measurements are written. Coordinates are native image pixels,
not SwiftUI points. No screenshot approval or visual-regression baseline changes.
Requires Pillow (also declared in tools/visual_regression/requirements.txt).
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import statistics

import PIL
from PIL import Image, features

EXPECTED_SIZE = (707, 1536)
# Half-open (left, top, right, bottom) rectangles. Chosen by visual inspection
# to sample interior fills; no claim that a rectangle represents the full card.
REGIONS = {
    "sleep_reference": {
        "canvas_header": (290, 80, 420, 100),
        "hours_card_interior": (420, 300, 600, 350),
        "awake_fill": (56, 827, 72, 839),
        "light_fill": (65, 939, 240, 951),
        "deep_fill": (65, 1052, 185, 1064),
        "rem_fill": (65, 1165, 160, 1177),
        "stage_card_interior": (420, 1085, 590, 1100),
    },
    "sleep_current": {
        "canvas_header": (290, 80, 420, 100),
        "night_card_interior": (400, 390, 550, 410),
        "awake_fill": (58, 943, 82, 949),
        "light_fill": (65, 1014, 300, 1021),
        "deep_fill": (65, 1085, 170, 1091),
        "rem_fill": (65, 1157, 190, 1163),
        "stage_card_interior": (420, 1110, 590, 1120),
    },
    "health_reference": {
        "canvas_header": (290, 80, 420, 100),
        "connected_strip_interior": (280, 250, 560, 265),
        "respiratory_card_interior": (240, 650, 320, 710),
        "oxygen_card_interior": (575, 645, 655, 710),
        "rhr_card_interior": (245, 860, 320, 930),
        "skin_card_interior": (250, 1100, 320, 1180),
        "share_card_interior": (450, 1370, 570, 1380),
    },
    "health_current": {
        "canvas_header": (290, 80, 420, 100),
        "respiratory_card_interior": (240, 630, 320, 700),
        "oxygen_card_interior": (570, 640, 650, 700),
        "rhr_card_interior": (245, 975, 320, 1030),
        "skin_card_interior": (260, 1220, 320, 1280),
    },
}


def sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def rgb_hex(rgb: tuple[int, int, int] | list[int]) -> str:
    return "#" + "".join(f"{value:02X}" for value in rgb)


def summarize_region(image: Image.Image, box: tuple[int, int, int, int]) -> dict:
    left, top, right, bottom = box
    width, height = image.size
    if not (0 <= left < right <= width and 0 <= top < bottom <= height):
        raise ValueError(f"Region outside image: {box!r}")
    pixels = [image.getpixel((x, y))
              for y in range(top, bottom) for x in range(left, right)]
    counts = Counter(pixels)
    # Explicit lexicographic tie break avoids dependence on Counter insertion.
    ranked = sorted(counts.items(), key=lambda item: (-item[1], item[0]))
    mode, count = ranked[0]
    channels = list(zip(*pixels))
    return {
        "bounds_pixels_half_open": list(box),
        "bounds_fraction_of_image": [
            round(left / width, 6), round(top / height, 6),
            round(right / width, 6), round(bottom / height, 6),
        ],
        "pixel_count": len(pixels),
        "unique_rgb_count": len(counts),
        "modal_rgb": list(mode),
        "modal_hex": rgb_hex(mode),
        "modal_count": count,
        "modal_fraction": round(count / len(pixels), 6),
        "within_2_channel_values_of_mode_fraction": round(sum(
            frequency for rgb, frequency in counts.items()
            if max(abs(rgb[i] - mode[i]) for i in range(3)) <= 2
        ) / len(pixels), 6),
        "channel_medians": [statistics.median(channel) for channel in channels],
        "channel_minima": [min(channel) for channel in channels],
        "channel_maxima": [max(channel) for channel in channels],
        "five_most_common_rgb": [
            {"rgb": list(rgb), "hex": rgb_hex(rgb), "count": frequency}
            for rgb, frequency in ranked[:5]
        ],
    }


def measure(path: Path, role: str) -> dict:
    raw = path.read_bytes()
    with Image.open(path) as original:
        original.load()
        if original.size != EXPECTED_SIZE:
            raise ValueError(
                f"{role}: expected {EXPECTED_SIZE} image pixels, got {original.size}; "
                "refuse to scale or reuse regions on a different image size"
            )
        image = original.convert("RGB")
        return {
            "file_name": path.name,
            "file_sha256": sha256(raw),
            "file_bytes": len(raw),
            "image_pixels": list(original.size),
            "format": original.format,
            "original_mode": original.mode,
            "icc_profile_present": bool(original.info.get("icc_profile")),
            "exif_present": bool(original.info.get("exif")),
            "owner_identification": (
                "Owner-identified older STRAP build used as visual reference"
                if role.endswith("_reference")
                else "Owner-identified current STRAP screenshot supplied for comparison"
            ),
            "exact_app_build": None,
            "original_logical_display_scale": None,
            "regions": {
                name: summarize_region(image, box)
                for name, box in REGIONS[role].items()
            },
        }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    for role in REGIONS:
        parser.add_argument("--" + role.replace("_", "-"), type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True, help="Aggregate JSON only")
    args = parser.parse_args()
    inputs = {role: getattr(args, role) for role in REGIONS}
    output = args.output.resolve()
    if output in {path.resolve() for path in inputs.values()}:
        parser.error("output must not overwrite any input image")
    try:
        data = {role: measure(path, role) for role, path in inputs.items()}
    except (OSError, ValueError) as exc:
        parser.error(str(exc))
    report = {
        "schema_version": 1,
        "script_sha256": sha256(Path(__file__).read_bytes()),
        "runtime": {"pillow_version": PIL.__version__, "webp_version": features.version("webp")},
        "method": {
            "coordinate_system": "Original 707 x 1536 decoded image pixels; half-open rectangles",
            "sampling": "Exact RGB histogram mode; lexicographically smallest RGB resolves a tie",
            "color_space": "Decoded RGB; no profile transformation; not a recovered native design token",
            "uncertainty": [
                "Owner identifies reference images as older STRAP, not official WHOOP.",
                "Exact app builds, original logical display scale and encoding history are unknown.",
                "Gradients, WebP compression, resampling and antialiasing may alter sampled RGB.",
                "Region modes describe these pixels only, not all screen colors or source constants.",
                "No pixel-parity score, accessibility contrast certification or baseline approval.",
            ],
        },
        "screenshots": data,
    }
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps({
        "output": str(output),
        "images": len(data),
        "regions": sum(len(item["regions"]) for item in data.values()),
        "image_bytes_written": False,
    }, sort_keys=True))


if __name__ == "__main__":
    main()
