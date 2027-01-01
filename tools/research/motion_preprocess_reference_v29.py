"""Independent motion math for the V29 research gate; no production callers.

Input is already validated, uniformly sampled motion data. Filter/grid
conventions are explicit reference choices, not vendor runtime parity.
No sensor-fusion state estimator, model weights or classifier is included.
"""
from math import asin, atan2, cos, fmod, hypot, isfinite, pi, sin, sqrt


def finite_tuple(values, size):
    result = tuple(float(v) for v in values)
    if len(result) != size or not all(isfinite(v) for v in result):
        raise ValueError("invalid finite vector")
    return result


def orientation_from_quaternion(quaternion, acceleration):
    """Explicit w,x,y,z convention; acceleration in g, attitude in radians."""
    w, x, y, z = finite_tuple(quaternion, 4)
    norm = hypot(w, x, y, z)
    if not isfinite(norm) or norm <= 1e-12:
        raise ValueError("invalid quaternion norm")
    w, x, y, z = (v / norm for v in (w, x, y, z))
    gravity = (2 * (x*z - w*y), 2 * (w*x + y*z),
               w*w - x*x - y*y + z*z)
    attitude = (atan2(2*(w*x + y*z), 1-2*(x*x+y*y)),
                asin(max(-1.0, min(1.0, 2*(w*y-z*x)))),
                atan2(2*(w*z+x*y), 1-2*(y*y+z*z)))
    a = finite_tuple(acceleration, 3)
    return gravity, tuple(v-g for v, g in zip(a, gravity)), attitude


def unwrap_degrees(previous, current):
    """Keep an unwrapped angle continuous across the +/-180 degree boundary."""
    previous, current = finite_tuple((previous, current), 2)
    def wrap(value):
        value = fmod(value, 360.0)
        if value > 180.0:
            value -= 360.0
        if value < -180.0:
            value += 360.0
        return value
    return previous + wrap(wrap(current)-wrap(previous))


def lowpass_sections(rate_hz=100):
    """Standard fourth-order Butterworth design; two second-order sections."""
    if rate_hz not in (50, 100):
        raise ValueError("reference supports nominal 50/100 Hz only")
    cutoff = min(0.45*rate_hz, 20.0)
    omega = 2*pi*cutoff/rate_hz
    c, s = cos(omega), sin(omega)
    sections = []
    for k in (1, 2):
        q = 1/(2*cos((2*k-1)*pi/8))
        alpha = s/(2*q)
        a0 = 1+alpha
        sections.append(((1-c)/(2*a0), (1-c)/a0, (1-c)/(2*a0),
                         -2*c/a0, (1-alpha)/a0))
    return tuple(sections)


class FixedRateReference:
    """Causal reference for one uninterrupted uniformly spaced segment.

    At 100 Hz filter then emit indices 0,2,4,...; at 50 Hz pass through.
    First-value steady-state initialization and phase-zero grid are explicit
    independent choices. Call reset at every missing sample or source change.
    No extrapolation, timestamp repair, or missing-sample imputation.
    """
    def __init__(self, width, rate_hz=100):
        if not isinstance(width, int) or not 1 <= width <= 32:
            raise ValueError("invalid vector width")
        self.sections = lowpass_sections(rate_hz)
        self.width = width
        self.rate_hz = rate_hz
        self.reset()

    def reset(self):
        self.index = 0
        self.history = None

    def consume(self, values):
        v = finite_tuple(values, self.width)
        if self.rate_hz == 50:
            out = v
        else:
            if self.history is None:
                self.history = [[(x,x,x,x) for x in v] for _ in self.sections]
            for section, (b0,b1,b2,a1,a2) in enumerate(self.sections):
                y = []
                for channel, x in enumerate(v):
                    x1,x2,y1,y2 = self.history[section][channel]
                    value = b0*x+b1*x1+b2*x2-a1*y1-a2*y2
                    if not isfinite(value):
                        self.reset()
                        raise ValueError("filter overflow")
                    self.history[section][channel] = (x,x1,value,y1)
                    y.append(value)
                v = tuple(y)
            out = v if self.index%2 == 0 else None
        self.index += 1
        return out
