"""WHOOP Accuracy Lab, Sensor Validation & BLE Packet Replay Engine."""

from .classifier import (
    GHIDRA_EVIDENCE_REGISTRY,
    ConfidenceLevel,
    Diagnosis,
    DiscrepancyCategory,
    GhidraEvidence,
    RootCauseClassifier,
)
from .comparator import (
    DayComparisonReport,
    MetricComparison,
    WhoopStrapComparator,
    parse_timestamp,
)
from .quality import (
    DiagnosticStatus,
    QualityReport,
    SensorQualityMonitor,
)
from .replay import (
    BlePacketReplayEngine,
    DecodedRecordEvent,
    MAX_SEEN_TIMESTAMPS,
    ReplayStats,
    WireImpairmentConfig,
)
from .report import (
    AccuracyReportGenerator,
    generate_svg_hypnogram,
    generate_svg_metric_bars,
)
from .longitudinal import (
    ErrorStats,
    MetricABComparison,
    PairedObservation,
    compute_error_stats,
    evaluate_metric_ab,
)
from .benchmark import (
    AlignedPair,
    BenchmarkReport,
    HeldOutSplit,
    MissingDataDiagnostics,
    align_by_timestamp,
    benchmark_candidate,
    benchmark_series,
    chronological_holdout,
)
from .comparison import (
    DivergenceRow,
    compare_day_strain,
    compare_recovery,
    compare_sleep_performance,
)

__all__ = [
    "AccuracyReportGenerator",
    "AlignedPair",
    "BenchmarkReport",
    "BlePacketReplayEngine",
    "ConfidenceLevel",
    "DayComparisonReport",
    "DecodedRecordEvent",
    "Diagnosis",
    "DiagnosticStatus",
    "DiscrepancyCategory",
    "DivergenceRow",
    "ErrorStats",
    "GHIDRA_EVIDENCE_REGISTRY",
    "GhidraEvidence",
    "HeldOutSplit",
    "MetricABComparison",
    "MetricComparison",
    "MAX_SEEN_TIMESTAMPS",
    "MissingDataDiagnostics",
    "PairedObservation",
    "QualityReport",
    "ReplayStats",
    "RootCauseClassifier",
    "SensorQualityMonitor",
    "WhoopStrapComparator",
    "WireImpairmentConfig",
    "align_by_timestamp",
    "benchmark_candidate",
    "benchmark_series",
    "chronological_holdout",
    "compare_day_strain",
    "compare_recovery",
    "compare_sleep_performance",
    "compute_error_stats",
    "evaluate_metric_ab",
    "generate_svg_hypnogram",
    "generate_svg_metric_bars",
    "parse_timestamp",
]
