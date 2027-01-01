"""Independent, uncalibrated fusion experiment. Never emits activity labels.

The caller supplies a proper signed axis permutation and explicit gains;
these are research parameters, not recovered WHOOP configuration values.
Nominal 100 Hz samples are processed in one continuous acquisition segment.
"""
from math import hypot, isfinite, pi
import struct

from .motion_preprocess_reference_v29 import (
    FixedRateReference, finite_tuple, orientation_from_quaternion,
)
from .motion_feature_pack_reference import pack_motion_row


def unit(values):
    n = hypot(*values)
    if not isfinite(n) or n <= 1e-12:
        raise ValueError("invalid vector norm")
    return tuple(x/n for x in values)


def cross(a, b):
    return (a[1]*b[2]-a[2]*b[1], a[2]*b[0]-a[0]*b[2], a[0]*b[1]-a[1]*b[0])


def validate_axes(axes):
    axes = tuple(axes)
    if len(axes) != 3 or any(type(x) is not int for x in axes) or sorted(map(abs, axes)) != [1, 2, 3]:
        raise ValueError("expected signed permutation of three axes")
    inversions = sum(abs(a) > abs(b) for i, a in enumerate(axes) for b in axes[i+1:])
    if (inversions + sum(x < 0 for x in axes)) % 2:
        raise ValueError("reflection is not a proper rotation")
    return axes


def transform(v, axes):
    return tuple(v[abs(i)-1] * (1 if i > 0 else -1) for i in axes)


def initial_orientation(a):
    # Choose the shortest rotation from measured gravity to world +Z;
    # this is an experimental initialization, not absolute yaw calibration.
    x, y, z = unit(a)
    if z < -1 + 1e-12:
        return (0., 1., 0., 0.)
    return unit((1+z, y, -x, 0.))


class FusionReference:
    def __init__(self, mode, axes, *, beta=None, kp=None, ki=None):
        self.axes = validate_axes(axes)
        if mode == "madgwick" and beta is not None and kp is None and ki is None:
            self.beta, = finite_tuple((beta,), 1)
            if not 0 <= self.beta <= 10:
                raise ValueError("beta outside research bound")
        elif mode == "mahony" and beta is None and kp is not None and ki is not None:
            self.kp, self.ki = finite_tuple((kp, ki), 2)
            if not 0 <= self.kp <= 10 or not 0 <= self.ki <= 1:
                raise ValueError("PI gains outside research bounds")
        else:
            raise ValueError("explicit matching mode/gains required")
        self.mode = mode
        self.reset()

    def reset(self):
        self.q = None
        self.integral = (0., 0., 0.)
        self.filter = FixedRateReference(9)
        self.last_index = None
        self.corrections = 0

    @staticmethod
    def advance(q, omega):
        w,x,y,z = q
        u,v,t = omega
        derivative = (-x*u-y*v-z*t, w*u+y*t-z*v, w*v+z*u-x*t, w*t+x*v-y*u)
        return unit(tuple(v+0.005*d for v,d in zip(q,derivative)))

    def consume(self, index, accel_g, gyro_dps):
        if type(index) is not int or index < 0:
            raise ValueError("invalid acquisition position")
        a = transform(finite_tuple(accel_g, 3), self.axes)
        r = tuple(v*pi/180 for v in transform(finite_tuple(gyro_dps, 3), self.axes))
        if self.last_index is not None and index != self.last_index + 1:
            raise ValueError("discontinuous segment; reset before consuming")
        reliable = 0.8 <= hypot(*a) <= 1.2  # independent research gate
        if self.q is None:
            if not reliable:
                raise ValueError("initial acceleration not suitable for gravity estimate")
            self.q = initial_orientation(a)
        else:
            # Predict to the current acquisition time, then correct against
            # the acceleration measured at that time (split-step reference).
            omega = r if self.mode == "madgwick" else tuple(v+i for v,i in zip(r,self.integral))
            self.q = self.advance(self.q, omega)
            if reliable:
                w,x,y,z = self.q
                g, _, _ = orientation_from_quaternion(self.q, a)
                measured = unit(a)
                self.corrections += 1
                if self.mode == "mahony":
                    error = cross(measured, g)
                    self.integral = tuple(max(-1., min(1., i+self.ki*e*0.01)) for i,e in zip(self.integral,error))
                    self.q = self.advance(self.q, tuple(self.kp*e for e in error))
                else:
                    ex,ey,ez = (p-m for p,m in zip(g,measured))
                    gradient = (-2*y*ex+2*x*ey, 2*z*ex+2*w*ey-4*x*ez,
                                -2*w*ex+2*z*ey-4*y*ez, 2*x*ex+2*y*ey)
                    if hypot(*gradient) > 1e-12:
                        self.q = unit(tuple(q-0.01*self.beta*d for q,d in zip(self.q,unit(gradient))))
        gravity, user, _ = orientation_from_quaternion(self.q, a)
        out = self.filter.consume(user+r+gravity)
        self.last_index = index
        if out is None:
            return None
        return (pack_motion_row(out[:3], out[3:6], out[6:], 9),
                pack_motion_row(out[:3], out[3:6], out[6:], 11))


def qualified_segments(blocks):
    """Yield strict continuous full-count R21 blocks from one CRC-qualified stream."""
    segment, previous = [], None
    for b in blocks:
        if len(b) != 1232 or b[:2] != b'\x2b\x15':
            raise ValueError("expected live R21 block")
        index, unix, sub = struct.unpack_from('<IIH', b, 3)
        ac, gc = struct.unpack_from('<H', b, 16)[0], struct.unpack_from('<H', b, 622)[0]
        if ac > 100 or gc > 100 or not (ac or gc):
            raise ValueError("invalid sample counts")
        eligible = (ac == gc == 100 and sub < 32768 and
                    b[13:16] == b'\x04\x64\x00' and b[18:20] == b'\x03\x00' and
                    b[620:622] == b'\x64\x00' and b[624:632] == b'\x05\x02'+bytes(6))
        if eligible:
            axes = [struct.unpack_from('<100h',b,o) for o in (20,220,420,632,832,1032)]
            eligible = not any(v in (-32768,32767) for axis in axes for v in axis)
        key = (index, unix*32768+sub, b[13:20]+b[620:632])
        continuous = previous is not None and key == ((previous[0]+1)%2**32, previous[1]+32768, previous[2])
        if segment and (not eligible or not continuous):
            yield segment
            segment = []
        if eligible:
            segment.append(b)
        previous = key
    if segment:
        yield segment


def replay_blocks(blocks, mode, axes, **gains):
    """Aggregate-only output. No model execution or raw feature export."""
    segments = list(qualified_segments(blocks))
    result = dict(blocks=len(blocks), eligible_blocks=sum(map(len,segments)), segments=len(segments),
                  skipped_initialization_segments=0, input_vectors=0, output_rows=0,
                  scalar_features=0, nominal_100_row_windows=0, nominal_300_row_windows=0,
                  correction_steps=0, max_quaternion_norm_error=0.)
    for segment in segments:
        fusion = FusionReference(mode,axes,**gains)
        n = 0
        for i,b in enumerate(segment):
            raw = [struct.unpack_from('<100h',b,o) for o in (20,220,420,632,832,1032)]
            for j,s in enumerate(zip(*raw)):
                a, r = tuple(x/4096 for x in s[:3]), tuple(x*2000/32768 for x in s[3:])
                if i == j == 0 and not 0.8 <= hypot(*a) <= 1.2:
                    result['skipped_initialization_segments'] += 1
                    break
                out = fusion.consume(i*100+j,a,r)
                result['input_vectors'] += 1
                result['max_quaternion_norm_error'] = max(result['max_quaternion_norm_error'],abs(hypot(*fusion.q)-1))
                if out is not None:
                    n += 1
                    result['scalar_features'] += sum(map(len,out))
            if fusion.q is None:
                break
        result['output_rows'] += n
        result['nominal_100_row_windows'] += n//100
        result['nominal_300_row_windows'] += n//300
        result['correction_steps'] += fusion.corrections
    return result


def main():
    import argparse
    import json
    from tools.benchmark_activity_mg_capture import reassemble
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('capture')
    p.add_argument('--mode', choices=('madgwick','mahony'), required=True)
    p.add_argument('--axes', nargs=3, type=int, required=True)
    p.add_argument('--beta', type=float)
    p.add_argument('--kp', type=float)
    p.add_argument('--ki', type=float)
    a = p.parse_args()
    FusionReference(a.mode,a.axes,beta=a.beta,kp=a.kp,ki=a.ki)
    with open(a.capture,encoding='utf-8') as f:
        frames = reassemble(json.loads(line) for line in f if line.strip())
    blocks = [b for _,b in frames if b[:2] == b'\x2b\x15']
    print(json.dumps({'crc_valid_frames':len(frames), 'mode':a.mode, 'axes':a.axes,
                      'beta':a.beta,'kp':a.kp,'ki':a.ki,
                      'classification':'not_run_uncalibrated_reference',
                      **replay_blocks(blocks,a.mode,a.axes,beta=a.beta,kp=a.kp,ki=a.ki)},indent=2))


if __name__ == '__main__':
    main()
