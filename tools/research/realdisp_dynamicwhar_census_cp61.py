"""Research-only census of the author-shared DynamicWHAR REALDISP 100/50 release.

Run with a local folder containing the ten label NPY files and sub0_features.npy.
Hashes identify bytes downloaded 2026-12-17, not author-signed checksums.
No sport-name mapping, physical units, sensor order or accuracy is inferred.
"""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np

LABEL_HASHES = (
    "f9bda76c69fb324ebb99f2ff60b5c6b267cda213e250104de5c7d5cfefafb2c5",
    "16b8eca6da56319909a81d063f3cf994eb450108223dda66ee38ed157c628eac",
    "2054d8c1e2d92e5a4562db6474e2b87167b0ab402a4e699dc79e65bce4a0e712",
    "312e31d6c4e10ae6a823475a23b56f086d1a305c76e2e4c533e7f14e585f14de",
    "bcba1a7cc8a7a97747b4a221fd64c62190df77e86757edfa5985380557542cc3",
    "c6d7daf8df40e599a6d36d4c22afa9d139f3d2a0c8e97ad0f05e12d83d76dada",
    "421f53453c9d2874d387134789f6a268bf73bcbb3e451ba3d9950187f2c81dcf",
    "1dd19bd9172360fed434fe11df5fb2b97dca07e8aa2aef7fa1ca94bb32f6b0f4",
    "5fdd11ecb02069c07c60967d4b23012985bca15d60b5c72ed7172c211620d8db",
    "8b79430ef170bd3442fdc49f721d5587175650823e1630bb463d9dc87cdd4d4b",
)
FEATURE_HASH = "e8acd0e3a531a9784272d26734578e62c864a6dab1a3f81c048ba22df23d545e"
COUNTS = (916, 910, 925, 837, 938, 939, 1025, 1133, 908, 884)
N_CLASSES = 33


def verify(path, size, expected):
    if path.stat().st_size != size:
        raise ValueError(f"Unexpected byte length: {path.name}")
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    if h.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch: {path.name}")


def census(root):
    total = np.zeros(N_CLASSES, dtype=np.int64)
    support = np.zeros(N_CLASSES, dtype=np.int64)
    labels0 = None
    label_rows = []
    for i, (count, digest) in enumerate(zip(COUNTS, LABEL_HASHES)):
        path = root / f"sub{i}_labels.npy"
        verify(path, 128 + count * 8, digest)
        labels = np.load(path, allow_pickle=False)
        if labels.shape != (count,) or labels.dtype != np.dtype("int64"):
            raise ValueError(f"Unexpected labels shape or dtype: {path.name}")
        if not np.all((labels >= 0) & (labels < N_CLASSES)):
            raise ValueError(f"Out-of-range class index: {path.name}")
        hist = np.bincount(labels, minlength=N_CLASSES)
        total += hist
        support += hist > 0
        label_rows.append({"file": path.name, "sha256": digest,
                           "windows": count, "distinct_indices": int(np.count_nonzero(hist))})
        if i == 0:
            labels0 = labels
    path = root / "sub0_features.npy"
    verify(path, 128 + COUNTS[0] * 100 * 117 * 8, FEATURE_HASH)
    x = np.load(path, mmap_mode="r", allow_pickle=False)
    if x.shape != (COUNTS[0], 100, 117) or x.dtype != np.dtype("float64"):
        raise ValueError("Unexpected feature sample shape or dtype")
    overlap = same_label_overlap = 0
    for i in range(0, len(x), 32):
        if not np.isfinite(x[i:i+32]).all():
            raise ValueError("Nonfinite feature sample")
        end = min(i + 32, len(x)-1)
        # Compare adjacent windows in source order, without concatenating all samples.
        if end > i:
            same = np.all(x[i:end, 50:, :] == x[i+1:end+1, :50, :], axis=(1, 2))
            overlap += int(same.sum())
            same_label_overlap += int(np.sum(same & (labels0[i:end] == labels0[i+1:end+1])))
    return {
        "release": "DynamicWHAR / realdisp_100_50",
        "label_files_validated": len(label_rows),
        "total_labeled_windows": int(total.sum()),
        "classes_by_numeric_index": total.tolist(),
        "participant_file_support_by_index": support.tolist(),
        "label_files": label_rows,
        "feature_sample": {"file": path.name, "sha256": FEATURE_HASH,
                           "shape": list(x.shape), "dtype": str(x.dtype), "finite": True,
                           "adjacent_pairs": len(x)-1,
                           "adjacent_exact_half_overlap": overlap,
                           "adjacent_exact_half_overlap_same_label": same_label_overlap},
        "scope": ("Real downloaded arrays from a 10-file preprocessed subset; not the full raw 17-person release. "
                  "Only sub0 feature payload verified. Class numbers, sample rate, channel-to-body-position mapping, "
                  "normalization and provenance of split membership require independent source confirmation. "
                  "Adjacent windows are not independent observations. No classification or WHOOP Sport-ID claim.")
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    print(json.dumps(census(args.directory), indent=2))
