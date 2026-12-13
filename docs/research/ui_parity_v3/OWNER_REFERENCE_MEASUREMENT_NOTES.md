# Owner STRAP screenshot measurements

The owner identifies `IMG_3297.webp` (TODAY / floating Coach Sleep screen) and `IMG_3301.webp` (compact Health Monitor) as **older STRAP builds**. `IMG_3299.webp` and `IMG_3300.webp` are the supplied current STRAP comparison screens. These are not classified as official WHOOP screenshots.

All four supplied files decode to **707 × 1536 image pixels**, RGB, with no embedded ICC profile or EXIF found. Exact app build/version, original logical display scale and prior encoding/resampling history are unknown. Do not divide coordinates by an assumed 2× or 3× scale or report these as SwiftUI points.

## Reproduce

From the repository root, using Pillow (already declared in `tools/visual_regression/requirements.txt`):

```sh
python tools/visual_regression/measure_owner_reference.py \
  --sleep-reference /path/to/IMG_3297.webp \
  --sleep-current /path/to/IMG_3299.webp \
  --health-reference /path/to/IMG_3301.webp \
  --health-current /path/to/IMG_3300.webp \
  --output /path/to/OWNER_SCREENSHOT_MEASUREMENTS.json
```

The script reads the original input bytes and pixels, refuses mismatched dimensions, and refuses to overwrite an input. It writes only aggregate JSON. It does not resize, edit, export or commit image bytes; change `compare.py`; approve a baseline; or calculate a visual pass score. The supplied files remain outside the repository. Input SHA-256 values, exact rectangles, source-script SHA-256, Pillow/WebP versions and every result are in [OWNER_SCREENSHOT_MEASUREMENTS.json](OWNER_SCREENSHOT_MEASUREMENTS.json).

The 26 rectangles are fixed, visually selected interior regions. Bounds are half-open image-pixel coordinates. An exact RGB histogram gives each region's modal color; ties resolve by the smallest RGB tuple. Mode fraction, nearby-color fraction, medians and extrema reveal variation instead of concealing it.

## Selected measured values

| Region | Older STRAP modal RGB hex | Fraction of region exactly at that mode | Supplied current STRAP modal RGB hex |
|---|---|---:|---|
| Sleep Awake fill | `#C9C9C9` | 25.0% | `#F0B299` |
| Sleep Light fill | `#A4A3F1` | 100.0% | `#ADC7F9` |
| Sleep Deep fill | `#FA96F9` | 56.7% | `#A29BFF` |
| Sleep REM fill | `#AB5BEC` | 64.5% | `#E8AAF3` |
| Health respiratory-card interior | `#2E3235` | 36.7% | `#1C282F` |
| Health RHR-card interior | `#2A2E31` | 71.4% | `#1C282F` |
| Health skin-card interior | `#292D2E` | 95.0% | `#1C282F` |
| Health connected-strip interior | `#000000` | 100.0% | No equivalent region asserted in the scrolled comparison |

These are **decoded screenshot pixels**, not recovered design constants. Gradients and compression explain why a card can have several frequent colors and why the mode can differ slightly from a source hex. In particular, the current Awake/REM fill modes have low exact-mode fractions; their channel medians and distributions should be read with the mode. Do not tune source colors to a single compressed pixel while ignoring its surrounding distribution.

The script does not infer medical validity from displayed numbers, derive physiology, or read the old screenshot's SpO₂ value into the current app. It supports restoration of appearance while the current app continues to report real availability and provenance.
