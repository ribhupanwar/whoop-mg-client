"""Offline temporal activity research; optional PyTorch, no live caller or weights."""
import math

import torch
from torch import nn
from torch.nn import functional as F

HZ = 25


def resample(rows, hz, seconds):
    """Exact integer overlap boxcar to 25 Hz; rows are synchronized six axes."""
    if hz not in (25, 50, 100) or seconds not in (5, 10):
        raise ValueError('unsupported rate or duration')
    if len(rows) != hz * seconds or any(len(r) != 6 for r in rows):
        raise ValueError('invalid window')
    if any(not math.isfinite(v) for r in rows for v in r):
        raise ValueError('nonfinite window')
    stride = hz // HZ
    return tuple(tuple(sum(rows[j][k] for j in range(i, i+stride))/stride
                       for k in range(6)) for i in range(0, len(rows), stride))


class TemporalNet(nn.Module):
    """Left-padded dilated convolutions; pool only already observed samples."""
    def __init__(self, classes, channels=6):
        super().__init__()
        self.layers = nn.ModuleList(nn.Conv1d(channels if i == 0 else 24, 24, 5,
                                             dilation=d) for i,d in enumerate((1,2,4,8)))
        self.head = nn.Linear(48, classes)

    def encode(self, x):
        for conv in self.layers:
            x = F.relu(conv(F.pad(x, (4*conv.dilation[0], 0))))
        return x

    def forward(self, x):
        h = self.encode(x)
        embedding = torch.cat((h.mean(dim=-1), h.amax(dim=-1)), dim=1)
        return self.head(embedding), embedding


def tensors(rows, length, channels=6):
    if not rows or any(len(r[2]) != length or any(len(v) != channels for v in r[2])
                       for r in rows):
        raise ValueError('empty or malformed windows')
    x = torch.tensor([r[2] for r in rows], dtype=torch.float32).transpose(1,2)
    if not torch.isfinite(x).all():
        raise ValueError('nonfinite window')
    return x


def known(row):
    return not row[1].startswith('unknown_')


def evaluate(train, calibration, test, *, seconds=None, window_samples=None,
             channels=6, epochs=40, seed=20261214):
    """Fixed architecture; fit train only; separate calibration and test subjects.

    Classwise correct-only embedding-distance and logit-margin gates are
    empirical abstention rules, not probabilities or field accuracy guarantees.
    """
    train, calibration, test = map(list, (train,calibration,test))
    if channels not in (3, 6) or epochs < 1:
        raise ValueError('invalid evaluation policy')
    if window_samples is None:
        if seconds not in (5, 10):
            raise ValueError('invalid duration')
        window_samples = seconds * HZ
    elif seconds is not None or not isinstance(window_samples, int) or window_samples < 2:
        raise ValueError('explicit sample count requires no duration claim')
    sets = [{r[0] for r in part} for part in (train,calibration,test)]
    if any(not s for s in sets) or any(sets[i]&sets[j] for i in range(3) for j in range(i)):
        raise ValueError('empty or overlapping subject splits')
    train = [r for r in train if known(r)]
    labels = sorted({r[1] for r in train})
    if len(labels) < 2 or any(r[1] not in labels for r in calibration+test if known(r)):
        raise ValueError('missing known classes')
    x, ca, te = [tensors(r, window_samples, channels) for r in (train,calibration,test)]
    center = x.mean(dim=(0,2), keepdim=True)
    scale = x.std(dim=(0,2), unbiased=False, keepdim=True).clamp_min(1e-6)
    x,ca,te = [(v-center)/scale for v in (x,ca,te)]
    if not all(torch.isfinite(v).all() for v in (x,ca,te)):
        raise ValueError('nonfinite normalized input')
    y = torch.tensor([labels.index(r[1]) for r in train])
    with torch.random.fork_rng(devices=[]):
        torch.manual_seed(seed)
        model = TemporalNet(len(labels), channels=channels)
        opt = torch.optim.Adam(model.parameters(), lr=.003)
        weights = torch.bincount(y).float().reciprocal()
        for _ in range(epochs):
            for batch in torch.randperm(len(y)).split(32):
                opt.zero_grad()
                logits,_ = model(x[batch])
                loss = F.cross_entropy(logits,y[batch],weight=weights)
                if not torch.isfinite(loss):
                    raise ValueError('nonfinite training loss')
                loss.backward()
                opt.step()
    model.eval()
    with torch.no_grad():
        z = torch.cat([model(chunk)[1] for chunk in x.split(32)])
        centroid = torch.stack([z[y==i].mean(0) for i in range(len(labels))])
        def ranks(v):
            for chunk in v.split(32):
                logits, emb = model(chunk)
                top, ids = logits.topk(2, dim=1)
                distance = (emb-centroid[ids[:,0]]).square().mean(1)
                margin = top[:,0]-top[:,1]
                if not torch.isfinite(distance).all() or not torch.isfinite(margin).all():
                    raise ValueError('nonfinite inference')
                yield from zip(ids[:,0].tolist(),distance.tolist(),margin.tolist())
        correct = {i:[] for i in range(len(labels))}
        for r,(i,d,m) in zip(calibration,ranks(ca)):
            if r[1] == labels[i] and m > 0:
                correct[i].append((d,m))
        def q(a,f): return sorted(a)[math.ceil(len(a)*f)-1]
        limits = {i:(q([d for d,_ in v],.9),q([m for _,m in v],.1))
                  for i,v in correct.items() if len(v)>=3}
        out = dict(known=0,accepted=0,correct=0,closed=0,unknown=0,unknown_rejected=0,
                   calibrated_classes=[labels[i] for i in limits],per_class={})
        for r,(i,d,m) in zip(test,ranks(te)):
            lim = limits.get(i)
            pred = labels[i] if lim and m>0 and d<=lim[0] and m>=lim[1] else None
            t = out['per_class'].setdefault(r[1],dict(n=0,accepted=0,correct=0,forced=0))
            t['n']+=1; t['accepted']+=pred is not None; t['correct']+=pred==r[1]
            t['forced']+=labels[i]==r[1]
            if known(r):
                out['known']+=1; out['accepted']+=pred is not None
                out['correct']+=pred==r[1]; out['closed']+=labels[i]==r[1]
            else:
                out['unknown']+=1; out['unknown_rejected']+=pred is None
    return out
