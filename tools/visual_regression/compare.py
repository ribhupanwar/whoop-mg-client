#!/usr/bin/env python3
"""Compare iOS fixture screenshots against an independently approved STRAP baseline."""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import io
import json
from pathlib import Path
import re

import numpy as np
from PIL import Image, ImageCms
from scipy.ndimage import binary_erosion
from skimage.color import deltaE_ciede2000, rgb2lab
from skimage.metrics import structural_similarity


PROFILE_FIELDS = ("device", "runtime", "xcode", "appearance", "language", "timezone")
SSIM_WINDOW = 11
SRGB_PROFILE = ImageCms.createProfile("sRGB")


@dataclass(frozen=True)
class Capture:
    image: Image.Image
    size_points: tuple[float, float]
    scale: float
    anchors: dict[str, tuple[float, float, float, float]]


def read_json(path: Path) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def load_capture(directory: Path, name: str) -> Capture:
    info = read_json(directory / f"{name}.json")
    with Image.open(directory / f"{name}.png") as image:
        if image.info.get("icc_profile"):
            profile = ImageCms.getOpenProfile(io.BytesIO(image.info["icc_profile"]))
            rgb = ImageCms.profileToProfile(image, profile, SRGB_PROFILE, outputMode="RGB")
        else:
            rgb = image.convert("RGB")
    points = tuple(map(float, info["viewportPoints"]))
    if len(points) != 2 or not all(np.isfinite(value) and value > 0 for value in points):
        raise ValueError(f"{name}: capture viewport must have a positive width and height")
    scale = rgb.width / points[0]
    if not np.isclose(rgb.height / points[1], scale, atol=0.001):
        raise ValueError(f"{name}: inconsistent screenshot scale")
    anchors = {key: tuple(map(float, bounds)) for key, bounds in info["anchors"].items()}
    if not anchors:
        raise ValueError(f"{name}: missing geometry anchors")
    for key, bounds in anchors.items():
        if len(bounds) != 4 or not all(np.isfinite(value) for value in bounds):
            raise ValueError(f"{name}: invalid geometry for {key}")
        if bounds[2] <= 0 or bounds[3] <= 0:
            raise ValueError(f"{name}: empty geometry for {key}")
    return Capture(rgb, points, scale, anchors)


def valid_pixels(before: Capture, after: Capture, dynamic_anchors: list[str]) -> np.ndarray:
    valid = np.ones((before.image.height, before.image.width), dtype=bool)
    for name in dynamic_anchors:
        for capture in (before, after):
            if name not in capture.anchors:
                raise ValueError(f"Dynamic mask {name!r} is missing its geometry anchor")
            x, y, width, height = capture.anchors[name]
            left = max(0, int(np.floor(x * capture.scale)))
            top = max(0, int(np.floor(y * capture.scale)))
            right = min(capture.image.width, int(np.ceil((x + width) * capture.scale)))
            bottom = min(capture.image.height, int(np.ceil((y + height) * capture.scale)))
            if right <= left or bottom <= top:
                raise ValueError(f"Dynamic mask {name!r} does not intersect the viewport")
            valid[top:bottom, left:right] = False
    return valid


def geometry(before: Capture, after: Capture, dynamic_anchors: list[str]) -> dict:
    result = {}
    for name, bounds in sorted(before.anchors.items()):
        if name in dynamic_anchors:
            continue
        updated = after.anchors.get(name)
        if updated is None:
            result[name] = {"reference_points": bounds, "candidate_points": None, "max_edge_shift_points": None}
            continue
        x, y, width, height = bounds
        nx, ny, nw, nh = updated
        edges = [abs(x - nx), abs(y - ny), abs(x + width - nx - nw), abs(y + height - ny - nh)]
        result[name] = {"reference_points": bounds, "candidate_points": updated, "max_edge_shift_points": max(edges)}
    return result


def combine_images(before: Capture, after: Capture, valid: np.ndarray, output: Path, name: str) -> dict:
    base = np.asarray(before.image, dtype=np.float32) / 255
    candidate = np.asarray(after.image, dtype=np.float32) / 255
    coefficients = np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
    _, similarity_map = structural_similarity(
        base @ coefficients, candidate @ coefficients, data_range=1.0,
        gaussian_weights=True, sigma=1.5, use_sample_covariance=False, full=True,
    )
    # Evaluate SSIM only on windows whose complete Gaussian neighbourhood is
    # comparable. This excludes the image border and both dynamic mask bounds.
    window_coverage = binary_erosion(valid, structure=np.ones((SSIM_WINDOW, SSIM_WINDOW)))
    if not np.any(window_coverage):
        raise ValueError(f"{name}: masks leave no complete SSIM windows")
    distances = deltaE_ciede2000(rgb2lab(base), rgb2lab(candidate))
    comparable = distances[valid]
    different = np.any(base != candidate, axis=2)

    Image.blend(before.image, after.image, 0.5).save(output / f"{name}-overlay.png")
    # Red intensity shows the magnitude of colour error on the same coordinates
    # as the overlay. Masked pixels appear blue and equal pixels appear black.
    heatmap = np.zeros(base.shape, dtype=np.uint8)
    visible = np.ceil(np.clip(distances / 12, 0, 1) * 255).astype(np.uint8)
    heatmap[:, :, 0][valid] = visible[valid]
    heatmap[:, :, 2][~valid] = 140
    Image.fromarray(heatmap).save(output / f"{name}-difference.png")
    return {
        "ssim": float(similarity_map[window_coverage].mean(dtype=np.float64)),
        "delta_e_2000_mean": float(comparable.mean(dtype=np.float64)),
        "delta_e_2000_p95": float(np.percentile(comparable, 95)),
        "delta_e_2000_max": float(comparable.max()),
        "delta_e_2000_over_2_fraction": float((comparable > 2).mean()),
        "changed_pixels": int((different & valid).sum()),
        "comparable_pixels": int(valid.sum()),
        "masked_pixels": int((~valid).sum()),
    }


def compare_fixture(before: Capture, after: Capture, output: Path, name: str, config: dict, thresholds: dict) -> dict:
    if (before.image.size, before.size_points, before.scale) != (after.image.size, after.size_points, after.scale):
        raise ValueError(f"{name}: reference and candidate viewport or display scale differ")
    masks = config.get("dynamic_anchors", [])
    stats = combine_images(before, after, valid_pixels(before, after, masks), output, name)
    measured_geometry = geometry(before, after, masks)
    shifted = [key for key, bounds in measured_geometry.items()
               if bounds["max_edge_shift_points"] is None
               or bounds["max_edge_shift_points"] > thresholds["maximum_geometry_points"]]
    return {
        **stats,
        "pixel_dimensions": before.image.size,
        "viewport_points": before.size_points,
        "display_scale": before.scale,
        "geometry": measured_geometry,
        "geometry_failures": shifted,
        "passed": (stats["ssim"] >= thresholds["minimum_ssim"]
                   and stats["delta_e_2000_p95"] <= thresholds["maximum_delta_e_2000_p95"]
                   and not shifted),
    }


def verify(args: argparse.Namespace) -> bool:
    spec = read_json(args.fixtures)
    thresholds = spec["thresholds"]
    fixtures = spec["fixtures"]
    current_environment = read_json(args.captures / "environment.json")
    if not all(current_environment.get(key) for key in PROFILE_FIELDS):
        raise ValueError("Candidate capture profile is incomplete")
    if not re.fullmatch("[0-9a-f]{40}", current_environment.get("source_sha", "")):
        raise ValueError("Candidate capture requires its full source SHA")
    report = {"candidate": current_environment, "thresholds": thresholds, "screens": {}}
    if args.allow_unapproved and not args.baseline.is_dir():
        report["status"] = "captures-only"
        for name, config in fixtures.items():
            capture = load_capture(args.captures, name)
            # Validate dynamic anchors even before a reviewed baseline exists.
            valid_pixels(capture, capture, config.get("dynamic_anchors", []))
            report["screens"][name] = {"pixel_dimensions": capture.image.size, "display_scale": capture.scale}
    else:
        comparison = args.reference or args.baseline
        reference_environment = read_json(comparison / "environment.json")
        if any(reference_environment.get(key) != current_environment.get(key) for key in PROFILE_FIELDS):
            raise ValueError("Reference and candidate capture profiles differ")
        if not re.fullmatch("[0-9a-f]{40}", reference_environment.get("source_sha", "")):
            raise ValueError("Reference capture requires its full source SHA")
        report["reference"] = reference_environment
        if args.baseline:
            approval = read_json(comparison / "approval.json")
            if not approval.get("reviewed_by") or approval.get("source_sha") != reference_environment["source_sha"]:
                raise ValueError("Baseline approval requires a named reviewer and matching source revision")
            report["approval"] = approval
        # Load one fixture pair at a time instead of retaining every decoded PNG.
        for name, config in fixtures.items():
            capture = load_capture(args.captures, name)
            report["screens"][name] = compare_fixture(load_capture(comparison, name), capture, args.report, name,
                                                       config, thresholds)
        if args.reference:
            report["status"] = "measured"
        else:
            report["status"] = "passed" if all(screen["passed"] for screen in report["screens"].values()) else "failed"
    (args.report / "report.json").write_text(json.dumps(report, indent=2, allow_nan=False) + "\n", encoding="utf-8")
    return report["status"] != "failed"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--captures", type=Path, required=True)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--baseline", type=Path)
    source.add_argument("--reference", type=Path, help="Compare before and after captures without approving a baseline")
    parser.add_argument("--report", type=Path, required=True)
    parser.add_argument("--fixtures", type=Path, default=Path(__file__).with_name("fixtures.json"))
    parser.add_argument("--allow-unapproved", action="store_true", help="Check capture coverage when no baseline exists")
    args = parser.parse_args()
    if args.allow_unapproved and not args.baseline:
        parser.error("--allow-unapproved requires --baseline")
    args.report.mkdir(parents=True, exist_ok=True)
    try:
        return 0 if verify(args) else 1
    except (OSError, ValueError, KeyError, TypeError, ImageCms.PyCMSError) as error:
        (args.report / "report.json").write_text(json.dumps({"status": "invalid", "error": str(error)}, indent=2) + "\n",
                                                  encoding="utf-8")
        parser.exit(2, f"{error}\n")


if __name__ == "__main__":
    raise SystemExit(main())
