"""Include the envelope research regressions in standard protocol CI.

The workflow discovers tests under tests/, not under whoop/accuracy/.
Keep the original test cases as the single source of truth.
"""

from whoop.accuracy import test_gen5_frame_validation as envelope_tests


def load_tests(loader, tests, pattern):
    return loader.loadTestsFromModule(envelope_tests)
