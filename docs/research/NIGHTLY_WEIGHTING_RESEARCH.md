# HRV/RHR 30-second weighting experiment

Compare independently specified deep-probability and late-night weights against
current production on held-out nights. Reference: https://www.nature.com/articles/s41514-026-00552-w .
The paper motivates the approach; numerical weights and the RHR estimator are
not reproduced. Use STRAP-generated probabilities, not WHOOP labels as inputs.
Epoch metrics and quality flags must be independently validated; the coarse
band sleep-state byte is not a stage probability. Do not alter accepted HRV/RHR
or recovery until real paired replay demonstrates improvement in error and
coverage. The module accepts private epoch records through its Python API.
Synthetic tests establish arithmetic, rejection and split behavior only.
