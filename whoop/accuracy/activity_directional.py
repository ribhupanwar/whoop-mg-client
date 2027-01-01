"""Native-rate directional motion descriptors. Research only, not sport labels."""
import math
import struct

RATES = (20, 25, 50, 100)
FEATURE_COUNT = 16
R21_DIRECTIONAL_DOMAIN = 'strap-r21-decoder-100hz-directional-v1'
MHEALTH_DIRECTIONAL_DOMAIN = 'mhealth-right-wrist-50hz-directional-v1'
DSADS_DIRECTIONAL_DOMAIN = 'dsads-right-arm-25hz-directional-v1'


def features(axes, hz):
    """Ten seconds, six axis-major channels. Constant-frame rotation invariant.

    Retains vector direction changes even when the magnitude is constant.
    Four lagged inner products describe periodicity, not verified repetitions.
    Feature schemas and sampling domains must not be mixed with older models.
    """
    if type(hz) is not int or hz not in RATES or len(axes) != 6:
        return None
    n = 10*hz
    if any(len(a) != n or not all(map(math.isfinite, a)) for a in axes):
        return None
    out = []
    for k in (0, 3):
        group = axes[k:k+3]
        means = [sum(a)/n for a in group]
        centered = [[v-m for v in a] for a,m in zip(group,means)]
        energy = sum(v*v for a in centered for v in a)
        total = sum(v*v for a in group for v in a)
        delta = sum((b-a)*(b-a) for axis in group for a,b in zip(axis,axis[1:]))
        out += [math.log1p(math.sqrt(total/n)), math.log1p(math.sqrt(energy/n)),
                math.log1p(hz*math.sqrt(delta/(n-1))),
                math.sqrt(energy/total) if total > 1e-12 else 0.0]
        for seconds in (.25, .5, 1, 2):
            lag = int(seconds*hz+.5)
            cross = sum(a[i]*a[i-lag] for a in centered for i in range(lag,n))
            out.append(cross/energy if energy > 1e-12 else 0.0)
    return tuple(out) if all(map(math.isfinite,out)) else None


def qualified_r21_features(blocks):
    """Reuse the existing strict R21 gate; callers must establish frame CRC.

    Keep decoder scale unchanged. No downsampling in this new descriptor.
    """
    from .activity_family import qualified_r21_features as qualify
    if qualify(blocks) is None:
        return None
    axes = [[] for _ in range(6)]
    for b in blocks:
        for i, offset in enumerate((20,220,420,632,832,1032)):
            scale = 1/4096 if i < 3 else 2000/32768
            axes[i].extend(v*scale for v in struct.unpack_from('<100h',b,offset))
    return features(axes, 100)
