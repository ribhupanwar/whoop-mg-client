"""Independent motion-family baseline. Research only; no bundled model.
Distances are rankings, not calibrated probabilities or workout decisions.
"""
from dataclasses import dataclass
import math
import struct

BASIC_DOMAIN = "basic-motions-archive-10hz-v1"
R21_DOMAIN = "strap-r21-decoder-100hz-mean10-v1"
MHEALTH_DOMAIN = "mhealth-right-wrist-50hz-mean5-v1"
FEATURE_COUNT = 16


def mean(values):
    return sum(values) / len(values)


def square(x):
    return x*x


def features(axes):
    """Six axis-major channels, exactly 100 positions at 10 Hz."""
    if len(axes) != 6 or any(len(a) != 100 for a in axes):
        return None
    if any(not math.isfinite(v) for a in axes for v in a):
        return None
    out = []
    for k in (0, 3):
        m = [math.sqrt(x*x + y*y + z*z) for x, y, z in zip(*axes[k:k+3])]
        avg = mean(m)
        c = [v - avg for v in m]
        energy = sum(v*v for v in c)
        out.extend((math.log1p(avg), math.log1p(math.sqrt(energy/100)),
                    math.log1p(math.sqrt(mean([square(b-a) for a, b in zip(m, m[1:])]))),
                    max(m)/(math.sqrt(mean([v*v for v in m])) + 1e-9)))
        out.extend(sum(c[i]*c[i-lag] for i in range(lag, 100))/energy
                   if energy > 1e-12 else 0.0 for lag in (3, 5, 10, 20))
    return tuple(out) if all(math.isfinite(v) for v in out) else None


def qualified_r21_features(blocks):
    """Ten already CRC-verified R21 inners, in acquisition order.

    Require full synchronized nominal arrays, unchanged configuration and no
    rails. Decoder units only; no physical calibration claim. Ten-position
    boxcar means are an explicit research transform, not a vendor filter.
    Interleaved revisions may create gaps in record indices.
    """
    if len(blocks) != 10:
        return None
    axes = [[] for _ in range(6)]
    previous = None
    config = None
    indices = set()
    for b in blocks:
        if (len(b) != 1232 or b[0] not in (43, 47) or b[1] != 21
                or b[13] != 4 or b[18:20] != b"\x03\x00"
                or struct.unpack_from("<HH", b, 14) != (100, 100)
                or struct.unpack_from("<HH", b, 620) != (100, 100)):
            return None
        idx, unix, sub = struct.unpack_from("<IIH", b, 3)
        if sub >= 32768 or idx in indices:
            return None
        if previous is not None and (unix != previous[0]+1 or sub != previous[1]):
            return None
        cfg = (b[13:20], b[620:626])
        if config is not None and config != cfg:
            return None
        config, previous = cfg, (unix, sub)
        indices.add(idx)
        for j, offset in enumerate((20, 220, 420, 632, 832, 1032)):
            raw = struct.unpack_from("<100h", b, offset)
            if any(v in (-32768, 32767) for v in raw):
                return None
            scale = 1/4096 if j < 3 else 2000/32768
            axes[j].extend(sum(raw[i:i+10])*scale/10 for i in range(0, 100, 10))
    return features(axes)


def _vector(v):
    return len(v) == FEATURE_COUNT and all(math.isfinite(x) for x in v)


@dataclass(frozen=True)
class MotionFamilyModel:
    domain: str
    labels: tuple[str, ...]
    center: tuple[float, ...]
    scale: tuple[float, ...]
    centroids: tuple[tuple[float, ...], ...]

    def rank(self, vector, domain):
        if (domain not in (BASIC_DOMAIN, R21_DOMAIN, MHEALTH_DOMAIN) or self.domain != domain
                or not _vector(vector) or not _vector(self.center) or not _vector(self.scale)
                or min(self.scale) <= 0 or len(self.labels) < 2
                or len(set(self.labels)) != len(self.labels) or any(not x for x in self.labels)
                or len(self.centroids) != len(self.labels) or not all(map(_vector, self.centroids))):
            return None
        z = [(v-m)/s for v, m, s in zip(vector, self.center, self.scale)]
        ranks = [(label, mean([square(a-b) for a, b in zip(z, c)]))
                 for label, c in zip(self.labels, self.centroids)]
        return sorted(ranks, key=lambda x: (x[1], x[0])) if all(math.isfinite(d) for _, d in ranks) else None


def fit(rows, domain):
    """Fit pooled training normalization and per-class centroids only."""
    rows = list(rows)
    if domain not in (BASIC_DOMAIN, R21_DOMAIN, MHEALTH_DOMAIN) or not rows or any(not label or not _vector(v) for v, label in rows):
        raise ValueError("invalid training rows or domain")
    labels = tuple(sorted({label for _, label in rows}))
    if len(labels) < 2:
        raise ValueError("need at least two classes")
    center = tuple(mean([v[i] for v, _ in rows]) for i in range(FEATURE_COUNT))
    scale = tuple(max(1e-6, math.sqrt(mean([square(v[i]-m) for v, _ in rows]))) for i, m in enumerate(center))
    centroids = tuple(tuple(mean([(v[i]-m)/s for v, y in rows if y == label])
                            for i, (m, s) in enumerate(zip(center, scale))) for label in labels)
    if not all(map(_vector, (center, scale, *centroids))):
        raise ValueError("nonfinite fitted model")
    return MotionFamilyModel(domain, labels, center, scale, centroids)
