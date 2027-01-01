"""Research-only class-conditional nearest-neighbor ranking (no bundled model)."""
from dataclasses import dataclass
import math
from .activity_family import BASIC_DOMAIN, MHEALTH_DOMAIN, R21_DOMAIN, FEATURE_COUNT, fit, mean


@dataclass(frozen=True)
class NeighborFamilyModel:
    domain: str
    labels: tuple[str, ...]
    center: tuple[float, ...]
    scale: tuple[float, ...]
    exemplars: tuple[tuple[tuple[float, ...], ...], ...]
    k: int

    def rank(self, vector, domain):
        def valid(v):
            return len(v) == FEATURE_COUNT and all(math.isfinite(x) for x in v)
        if (domain != self.domain or domain not in (BASIC_DOMAIN, MHEALTH_DOMAIN, R21_DOMAIN)
                or type(self.k) is not int or self.k < 1 or not valid(vector)
                or not valid(self.center) or not valid(self.scale) or min(self.scale) <= 0
                or len(self.labels) < 2 or len(set(self.labels)) != len(self.labels)
                or any(not y for y in self.labels) or len(self.exemplars) != len(self.labels)
                or any(not group or not all(map(valid, group)) for group in self.exemplars)):
            return None
        z = [(x-c)/s for x,c,s in zip(vector,self.center,self.scale)]
        ranks = []
        for label, group in zip(self.labels, self.exemplars):
            distances = sorted(mean([(a-b)*(a-b) for a,b in zip(z,v)]) for v in group)
            if not all(map(math.isfinite, distances)):
                return None
            ranks.append((label, mean(distances[:self.k])))
        return sorted(ranks, key=lambda x:(x[1],x[0])) if all(math.isfinite(d) for _,d in ranks) else None


def fit_neighbors(rows, domain, k=1):
    if type(k) is not int or k < 1:
        raise ValueError('invalid neighbor count')
    rows = list(rows)
    base = fit(rows, domain)
    groups = tuple(tuple(tuple((x-c)/s for x,c,s in zip(v,base.center,base.scale))
                         for v,y in rows if y == label) for label in base.labels)
    return NeighborFamilyModel(domain, base.labels, base.center, base.scale, groups, k)


def select_k(rows, domain, candidates=(0,1,2,3,5,7,9)):
    """Training subjects only; macro recall averaged across held-out subjects.

    k=0 denotes the existing centroid comparator. Ties favor smaller k.
    """
    rows = list(rows)
    subjects = sorted({s for s,_,_ in rows})
    if len(subjects) < 3 or not candidates or any(type(k) is not int or k < 0 for k in candidates):
        raise ValueError('invalid subject selection')
    scores = {}
    for k in candidates:
        folds = []
        for subject in subjects:
            train = [(v,y) for s,v,y in rows if s != subject]
            test = [(v,y) for s,v,y in rows if s == subject]
            model = fit_neighbors(train, domain, k) if k else fit(train, domain)
            tally = {}
            for v,y in test:
                ranks = model.rank(v, domain)
                if not ranks or y not in model.labels:
                    raise ValueError('invalid fold or unseen class')
                n,correct = tally.get(y,(0,0))
                tally[y] = n+1, correct+int(ranks[0][0] == y)
            folds.append(mean([correct/n for n,correct in tally.values()]))
        scores[k] = mean(folds)
    return min(scores, key=lambda k:(-scores[k],k)), scores
