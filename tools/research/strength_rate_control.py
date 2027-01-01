"""Synthetic-only 100→50 Hz control for independently designed strength inputs.

Do not treat sample-rate and tensor compatibility as evidence of model parity.
No proprietary weights, coefficients, or training statistics are used.
"""
import json
import math

TAPS = 31
FS = 100
OUTPUT_FS = 50
CUTOFF_HZ = 18
DELAY = (TAPS - 1) // 2


def kernel():
    w = []
    for n in range(TAPS):
        x = n - DELAY
        ideal = 2 * CUTOFF_HZ / FS if x == 0 else math.sin(2 * math.pi * CUTOFF_HZ / FS * x) / (math.pi * x)
        w.append(ideal * (0.54 - 0.46 * math.cos(2 * math.pi * n / (TAPS - 1))))
    total = sum(w)
    return tuple(x / total for x in w)


def valid_outputs(blocks):
    """Block tuples are (start_index, samples); a discontinuity clears filter state.

    Yields input-sample indices for signal center and availability, then value.
    A consumer must not act at the earlier center time.
    """
    from collections import deque
    h = kernel()
    history = deque(maxlen=TAPS)
    next_index = None
    for start, values in blocks:
        if start != next_index:
            history.clear()
        for i, value in enumerate(values, start):
            history.append(value)
            if len(history) == TAPS and i % 2 == 0:
                yield i - DELAY, i, math.fsum(x * w for x, w in zip(history, h))
        next_index = start + len(values)


def amplitude(xs, freq_hz):
    phase = [2 * math.pi * freq_hz * k / OUTPUT_FS for k in range(len(xs))]
    x = sum(v * math.cos(a) for v, a in zip(xs, phase))
    y = sum(v * math.sin(a) for v, a in zip(xs, phase))
    return 2 * math.hypot(x, y) / len(xs)


def control():
    result = {}
    for frequency, observed in ((5, 5), (35, 15)):
        v = [math.sin(2 * math.pi * frequency * n / FS) for n in range(1200)]
        prior = v[::2][-400:]
        filtered = list(valid_outputs([(0, v)]))
        assert filtered == list(valid_outputs([(0, v[:307]), (307, v[307:])]))
        result[str(frequency)] = {
            "measured_hz": observed,
            "skip_every_other_amplitude": amplitude(prior, observed),
            "fir_then_decimate_amplitude": amplitude([y for _, _, y in filtered[-400:]], observed),
        }
    assert result["5"]["fir_then_decimate_amplitude"] > .95
    assert result["35"]["fir_then_decimate_amplitude"] < .02
    gap = list(valid_outputs([(0, [1.] * 101), (112, [1.] * 40)]))
    assert all(available - center == DELAY for center, available, _ in gap)
    assert next(available for _, available, _ in gap if available >= 112) == 142
    return {
        "synthetic_only": True, "causal_fir_delay_seconds": DELAY / FS,
        "sample_split_invariance": True, "no_output_until_full_post_gap_window": True,
        "tones": result,
    }


if __name__ == "__main__":
    print(json.dumps(control(), indent=2))
