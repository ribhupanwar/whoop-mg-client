"""Research-only paired magnitude/directional descriptor and offline ranking."""
import math

WEIGHTS = (0., .25, .5, .75, 1.)
R21_HYBRID_DOMAIN = 'strap-r21-decoder-100hz-hybrid-v1'


def combine(old, new):
    if old is None or new is None or len(old) != 16 or len(new) != 16:
        return None
    out = tuple(old) + tuple(new)
    return out if all(map(math.isfinite, out)) else None


def qualified_r21_features(blocks):
    from .activity_family import qualified_r21_features as magnitude
    from .activity_directional import qualified_r21_features as directional
    old = magnitude(blocks)
    return None if old is None else combine(old, directional(blocks))


def known(row):
    return not row[1].startswith('unknown_')


def mean(values):
    return sum(values)/len(values)


def validate(rows):
    if not rows or any(not r[1] or combine(r[2], r[3]) is None for r in rows):
        raise ValueError('empty or invalid feature rows')


def fit(rows, weight):
    """Train-only scaling; distance uses both views of the SAME exemplar."""
    rows = list(rows)
    validate(rows)
    if weight not in WEIGHTS:
        raise ValueError('invalid weight')
    rows = [r for r in rows if known(r)]
    labels = sorted({r[1] for r in rows})
    if len(labels) < 2:
        raise ValueError('need at least two known classes')
    vectors = [combine(r[2], r[3]) for r in rows]
    center = [mean([v[i] for v in vectors]) for i in range(32)]
    scale = [max(1e-6, math.sqrt(mean([(v[i]-m)**2 for v in vectors])))
             for i, m in enumerate(center)]
    def norm(v): return [(x-m)/s for x,m,s in zip(v,center,scale)]
    groups = {y:[norm(v) for r,v in zip(rows,vectors) if r[1]==y] for y in labels}
    def rank(row):
        v = combine(row[2], row[3])
        if v is None:
            raise ValueError('invalid feature vector')
        z = norm(v)
        def distance(w):
            a = sum((z[i]-w[i])**2 for i in range(16))
            b = sum((z[i]-w[i])**2 for i in range(16,32))
            return ((1-weight)*a+weight*b)/16
        result = sorted(((y,min(distance(w) for w in g)) for y,g in groups.items()),
                        key=lambda p:(p[1],p[0]))
        if not all(math.isfinite(d) for _,d in result):
            raise ValueError('nonfinite distance')
        return result
    return rank


def select_weight(train):
    """LOSO macro recall on training only; ties favor balanced weights."""
    train = list(train)
    validate(train)
    train = [r for r in train if known(r)]
    subjects = sorted({r[0] for r in train})
    labels = {r[1] for r in train}
    if len(subjects) < 3:
        raise ValueError('need three training subjects')
    scores = {}
    for w in WEIGHTS:
        folds = []
        for s in subjects:
            tr = [r for r in train if r[0]!=s]
            if {r[1] for r in tr} != labels:
                raise ValueError('class missing in training fold')
            rank = fit(tr,w)
            tally = {}
            for r in train:
                if r[0]!=s: continue
                n,c = tally.get(r[1],(0,0))
                tally[r[1]] = n+1,c+int(rank(r)[0][0]==r[1])
            folds.append(mean([c/n for n,c in tally.values()]))
        scores[w] = mean(folds)
    return min(WEIGHTS,key=lambda w:(-scores[w],abs(w-.5),w)),scores


def evaluate(train, calibration, test, weight):
    train,calibration,test = map(list,(train,calibration,test))
    for rows in (train,calibration,test): validate(rows)
    sets = [{r[0] for r in rows} for rows in (train,calibration,test)]
    if any(sets[i]&sets[j] for i in range(3) for j in range(i)):
        raise ValueError('subject overlap')
    labels = {r[1] for r in train if known(r)}
    if any(r[1] not in labels for r in calibration+test if known(r)):
        raise ValueError('unseen known class')
    rank = fit(train,weight)
    def margin(p): return (p[1][1]-p[0][1])/max(p[1][1],1e-12)
    def q(a,f): return sorted(a)[math.ceil(len(a)*f)-1]
    correct = {y:[] for y in labels}
    for r in calibration:
        if not known(r): continue
        p = rank(r)
        if p[0][0]==r[1] and p[0][1]<p[1][1]:
            correct[r[1]].append((p[0][1],margin(p)))
    limits = {y:(q([d for d,_ in a],.9),q([m for _,m in a],.1))
              for y,a in correct.items() if len(a)>=3}
    out = dict(known=0,accepted=0,correct=0,closed=0,unknown=0,unknown_rejected=0,per_class={})
    for r in test:
        p = rank(r); lim = limits.get(p[0][0]); pred = None
        if lim and p[0][1]<p[1][1] and p[0][1]<=lim[0] and margin(p)>=lim[1]:
            pred = p[0][0]
        t = out['per_class'].setdefault(r[1],dict(n=0,accepted=0,correct=0,forced=0))
        t['n']+=1; t['accepted']+=pred is not None; t['correct']+=pred==r[1]; t['forced']+=p[0][0]==r[1]
        if known(r):
            out['known']+=1; out['accepted']+=pred is not None
            out['correct']+=pred==r[1]; out['closed']+=p[0][0]==r[1]
        else:
            out['unknown']+=1; out['unknown_rejected']+=pred is None
    return out
