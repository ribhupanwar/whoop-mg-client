import Combine
import Foundation

/// The Health Monitor pipeline is a pure function of published inputs so its
/// refresh behavior can be tested without a BandLink or Bluetooth.
/// Both history analysis and IPA upgrade reconciliation are observable inputs.
extension AppStore {
    static func healthMonitorSnapshot(
        days: [DayMetrics], summary: CaptureSummary?, analyzing: Bool,
        immediateRecoveryDay: DayMetrics?,
        oxygenAssessment: OxygenPipelineAssessment? = nil,
        respiratoryAssessment: RespiratoryEvidenceSummary? = nil,
        expectedDeviceID: String? = nil,
        expectedArchiveRevision: Int? = nil,
        dailyVitals: DailyMetricPresentation? = nil,
        publishedAt: Date? = nil
    ) -> HealthMonitorSnapshot {
        guard let summary, !summary.latestSleepPublicationPending,
              let session = summary.latestSleepSession else {
            var snapshot = HealthMonitor.make(
                days: days,
                session: nil,
                analyzing: analyzing,
                oxygenAssessment: nil,
                respiratoryAssessment: nil,
                dailyVitals: dailyVitals
            )
            snapshot.observation.publishedAt = publishedAt
            return snapshot
        }
        // Reject stale assessments whose device, archive revision, or canonical
        // sleep-session identity no longer matches this snapshot.
        let scopedOxygen: OxygenPipelineAssessment? = (!analyzing && oxygenAssessment?.belongsTo(
            deviceID: expectedDeviceID,
            archiveRevision: expectedArchiveRevision,
            sleepSessionID: session.lifecycleID
        ) == true) ? oxygenAssessment : nil
        let scopedRespiratory: RespiratoryEvidenceSummary? = (!analyzing && respiratoryAssessment?.belongsTo(
            deviceID: expectedDeviceID,
            archiveRevision: expectedArchiveRevision,
            sleepSessionID: session.lifecycleID
        ) == true) ? respiratoryAssessment : nil

        // Bounded morning analysis can qualify RR before canonical hydration.
        // Keep the other canonical vitals and apply only the exact-night RR tuple.
        var effectiveDays = days
        var respiratoryCoverageMayBeMixed = false
        if let immediateRecoveryDay,
           DailyAnalysis.recoveryDay(for: session, in: [immediateRecoveryDay]) != nil {
            if let canonical = DailyAnalysis.recoveryDay(for: session, in: days) {
                if canonical.qualifiedRespiratoryRate == nil,
                   let rate = immediateRecoveryDay.qualifiedRespiratoryRate,
                   let index = effectiveDays.firstIndex(of: canonical) {
                    effectiveDays[index].respiratoryRate = rate
                    effectiveDays[index].respiratoryWindows = immediateRecoveryDay.respiratoryWindows
                    effectiveDays[index].respiratoryReason = immediateRecoveryDay.respiratoryReason
                    // The existing overlay intentionally copies only the RR
                    // tuple. Its coverage can still describe the canonical
                    // analysis, including the equivalent daily override.
                    respiratoryCoverageMayBeMixed = true
                }
            } else {
                effectiveDays.removeAll { $0.dateKey == immediateRecoveryDay.dateKey }
                effectiveDays.append(immediateRecoveryDay)
                effectiveDays.sort { $0.dateKey < $1.dateKey }
            }
        }
        var snapshot = HealthMonitor.make(
            days: effectiveDays,
            session: session,
            analyzing: analyzing,
            oxygenAssessment: scopedOxygen,
            respiratoryAssessment: scopedRespiratory,
            dailyVitals: dailyVitals,
            respiratoryCoverageMayBeMixed: respiratoryCoverageMayBeMixed
        )
        snapshot.observation.publishedAt = publishedAt
        return snapshot
    }

    static func healthMonitorPublisher(
        days: AnyPublisher<[DayMetrics], Never>,
        summary: AnyPublisher<CaptureSummary?, Never>,
        analyzing: AnyPublisher<Bool, Never>,
        reconciling: AnyPublisher<Bool, Never>,
        immediateRecoveryDay: AnyPublisher<DayMetrics?, Never>
    ) -> AnyPublisher<HealthMonitorSnapshot, Never> {
        let updating = analyzing.combineLatest(reconciling) { $0 || $1 }.removeDuplicates()
        return Publishers.CombineLatest4(days, summary, updating, immediateRecoveryDay)
            .map { days, summary, analyzing, immediateDay in
                AppStore.healthMonitorSnapshot(days: days, summary: summary, analyzing: analyzing,
                                               immediateRecoveryDay: immediateDay)
            }
            .eraseToAnyPublisher()
    }

    static func healthMonitorPublisher(
        days: AnyPublisher<[DayMetrics], Never>,
        summary: AnyPublisher<CaptureSummary?, Never>,
        analyzing: AnyPublisher<Bool, Never>,
        reconciling: AnyPublisher<Bool, Never>,
        immediateRecoveryDay: AnyPublisher<DayMetrics?, Never>,
        oxygenAssessment: AnyPublisher<OxygenPipelineAssessment?, Never>,
        respiratoryAssessment: AnyPublisher<RespiratoryEvidenceSummary?, Never>,
        assessmentIdentity: AnyPublisher<BandLink.AssessmentIdentity, Never>
    ) -> AnyPublisher<HealthMonitorSnapshot, Never> {
        let updating = analyzing.combineLatest(reconciling) { $0 || $1 }.removeDuplicates()
        let baseInputs = Publishers.CombineLatest4(days, summary, updating, immediateRecoveryDay)
        let assessmentInputs = Publishers.CombineLatest3(oxygenAssessment, respiratoryAssessment, assessmentIdentity)
        return Publishers.CombineLatest(baseInputs, assessmentInputs)
            .map { base, extra in
                AppStore.healthMonitorSnapshot(
                    days: base.0,
                    summary: base.1,
                    analyzing: base.2,
                    immediateRecoveryDay: base.3,
                    oxygenAssessment: extra.0,
                    respiratoryAssessment: extra.1,
                    expectedDeviceID: extra.2.deviceID,
                    expectedArchiveRevision: extra.2.archiveRevision
                )
            }
            .eraseToAnyPublisher()
    }
}
