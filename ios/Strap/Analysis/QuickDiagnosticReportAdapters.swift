import Foundation

// Map existing presentation facts to fixed codes without copying associated
// errors, device names, biometric values, or arbitrary diagnostic reason text.
extension QuickDiagnosticReport.Connection {
    init(_ state: BandConnectionPresentation) {
        switch state {
        case .unpaired: self = .unpaired
        case .disconnected: self = .disconnected
        case .scanning: self = .scanning
        case .connecting: self = .connecting
        case .discoveringServices: self = .discoveringServices
        case .preparingNotifications: self = .preparingNotifications
        case .authenticating: self = .authenticating
        case .awaitingSystemPairing: self = .awaitingSystemPairing
        case .ready: self = .ready
        case .synchronizing: self = .synchronizing
        case .reconnecting: self = .reconnecting
        case .bluetoothOff: self = .bluetoothOff
        case .permissionDenied: self = .permissionDenied
        case .unavailable: self = .unavailable
        case .bluetoothStarting: self = .bluetoothStarting
        case .failed: self = .failed
        }
    }
}

extension QuickDiagnosticReport.SyncPhase {
    init(_ state: HistorySyncPresentation) {
        switch state {
        case .idle: self = .idle
        case .preparing: self = .preparing
        case .receiving: self = .receiving
        case .validating: self = .validating
        case .saving: self = .saving
        case .analyzing: self = .analyzing
        case .awaitingSleepEvidence: self = .awaitingSleepEvidence
        case .complete: self = .complete
        case .failed: self = .failed
        }
    }
}

extension QuickDiagnosticReport.Preparation {
    init(_ phase: HistoryProgress.Preparation) {
        switch phase {
        case .sampleSummary: self = .sampleSummary
        case .restingHR: self = .restingHR
        case .restingHRV: self = .restingHRV
        case .sleepPeriods: self = .sleepPeriods
        case .sleepSessions: self = .sleepSessions
        case .awakeStrain: self = .awakeStrain
        case .steps: self = .steps
        case .activities: self = .activities
        case .stressWindows: self = .stressWindows
        case .stressEngine: self = .stressEngine
        case .respiration: self = .respiration
        case .oxygen: self = .oxygen
        case .stressShares: self = .stressShares
        case .boundaryEvidence: self = .boundaryEvidence
        case .retainedSessions: self = .retainedSessions
        case .dailyIndex: self = .dailyIndex
        case .firstDay: self = .firstDay
        case .historicalSleepRepair: self = .historicalSleepRepair
        case .canonicalStrainReconciliation: self = .canonicalStrainReconciliation
        case .dailyMetricsMerge: self = .dailyMetricsMerge
        case .stressCalibration: self = .stressCalibration
        case .awakeStressShare: self = .awakeStressShare
        case .outsideWorkoutStressShare: self = .outsideWorkoutStressShare
        case .stressSeries: self = .stressSeries
        case .retainedLiveRR: self = .retainedLiveRR
        case .stressV2: self = .stressV2
        case .stressV3Reference: self = .stressV3Reference
        case .stressV3: self = .stressV3
        case .incrementalSummary: self = .incrementalSummary
        case .latestSleepReport: self = .latestSleepReport
        case .restDiagnostics: self = .restDiagnostics
        case .dailySleepReports: self = .dailySleepReports
        }
    }
}

extension QuickDiagnosticReport.ProgressObservation {
    init(_ progress: HistoryProgress, now: Date) {
        switch progress.stage {
        case .preparing: stage = .preparing
        case .nights: stage = .nights
        case .days: stage = .days
        case .finishing: stage = .finishing
        }
        preparation = progress.preparation.map { QuickDiagnosticReport.Preparation($0) }
        completed = QuickDiagnosticReport.nonnegative(progress.completed)
        total = progress.total > 0 ? progress.total : nil
        reused = QuickDiagnosticReport.nonnegative(progress.reused)
        secondsSinceLastProgress = QuickDiagnosticReport.ageSeconds(since: progress.lastStepAt, now: now)
    }
}

extension QuickDiagnosticReport.MetricsEvidence {
    init(_ monitor: HealthMonitorSnapshot) {
        freshness = monitor.freshness == .current ? .current : .recalculating
        readings = QuickDiagnosticReport.Vital.allCases.map { vital in
            // A missing or duplicate observation is not a verified reading.
            var match: HealthReading?
            var duplicate = false
            for reading in monitor.readings where reading.vital.rawValue == vital.rawValue {
                if match != nil { duplicate = true; break }
                match = reading
            }
            guard !duplicate, let reading = match else {
                return .init(vital: vital, state: .notObserved, baselineDays: nil)
            }
            // Reuse the shipped presentation's qualification (seven prior
            // nights, finite consistent values, estimate-only oxygen and
            // temperature). Do not reproduce scoring or publish values.
            let state: QuickDiagnosticReport.VitalState
            switch HealthMonitorReadingPresentation(reading).category {
            case .withinRange: state = .withinPersonalRange
            case .favorableDeparture, .otherDeparture: state = .outsidePersonalRange
            case .estimate: state = .candidate
            case .baselinePending: state = .calibrating
            case .unavailable:
                // Distinguish a known missing reading from a contradictory
                // status or absent evidence. Neither is a verified result.
                state = reading.status == .unavailable ? .unavailable : .notObserved
            }
            return .init(vital: vital, state: state,
                         baselineDays: vital == .oxygen ? nil : QuickDiagnosticReport.nonnegative(reading.baselineDays))
        }
        oxygenEvidence = monitor.oxygenAssessment.flatMap {
            QuickDiagnosticReport.OxygenEvidence(rawValue: $0.calibrationProvenance.rawValue)
        }
        respiratoryAgreement = monitor.respiratoryAssessment.flatMap {
            QuickDiagnosticReport.RespiratoryAgreement(rawValue: $0.agreement.rawValue)
        }
    }
}
