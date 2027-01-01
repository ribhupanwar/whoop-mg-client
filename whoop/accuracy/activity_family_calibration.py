"""Independent distance/margin abstention. Not a probability or deployment gate."""
from dataclasses import dataclass
import math
from .activity_family import MotionFamilyModel


@dataclass(frozen=True)
class ClassLimit:
    n: int
    max_distance: float
    min_margin: float

    def valid(self):
        return (self.n >= 3 and math.isfinite(self.max_distance)
                and self.max_distance >= 0 and math.isfinite(self.min_margin)
                and 0 <= self.min_margin <= 1)


def _margin(ranks):
    a, b = ranks[0][1], ranks[1][1]
    return (b-a)/max(b, 1e-12)


def _quantile(values, q):
    values = sorted(values)
    return values[max(0, math.ceil(len(values)*q)-1)]


@dataclass(frozen=True)
class CalibratedFamilyModel:
    model: MotionFamilyModel
    limits: dict[str, ClassLimit]

    def decide(self, vector, domain):
        """Return a label only with a valid domain, unique winner and class limit."""
        ranks = self.model.rank(vector, domain)
        if not ranks or len(ranks) < 2:
            return None
        label, distance = ranks[0]
        limit = self.limits.get(label)
        if (limit is None or not limit.valid() or distance >= ranks[1][1]
                or distance > limit.max_distance or _margin(ranks) < limit.min_margin):
            return None
        return label


def calibrate(model, rows, domain):
    """Use only held-out calibration rows. Never fit or inspect test outcomes."""
    if domain != model.domain:
        raise ValueError("calibration domain mismatch")
    correct = {label: [] for label in model.labels}
    for vector, label in rows:
        ranks = model.rank(vector, domain)
        if ranks is None or label not in correct:
            raise ValueError("invalid calibration row")
        if ranks[0][0] == label and ranks[0][1] < ranks[1][1]:
            correct[label].append((ranks[0][1], _margin(ranks)))
    limits = {label: ClassLimit(len(v), _quantile([d for d, _ in v], .9),
                               _quantile([m for _, m in v], .1))
              for label, v in correct.items() if len(v) >= 3}
    return CalibratedFamilyModel(model, limits)
