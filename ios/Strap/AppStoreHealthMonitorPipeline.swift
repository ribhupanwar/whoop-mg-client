import Combine
import Foundation

/// The Health Monitor pipeline is a pure function of published inputs so its
/// refresh behavior can be tested without a BandLink or Bluetooth.
/// Both history analysis and IPA upgrade reconciliation are observable inputs.
extension AppStore {
    static func healthMonitorSnapshot(
        days: [DayMetrics], summary: CaptureSummary?, analyzing: Bool,
        immediateRecoveryDay: DayMetrics?
    ) -> HealthMonitorSnapshot {
        guard let summary, !summary.latestSleepPublicationPending,
              let session = summary.latestSleepSession else {
            return HealthMonitor.make(days: days, session: nil, analyzing: analyzing)
        }
        // Never attribute a transient biometric result to a different
        // sleep window, even during interleaved @Published updates.
        if let immediateRecoveryDay,
           DailyAnalysis.recoveryDay(for: session, in: days) == nil,
           DailyAnalysis.recoveryDay(for: session, in: [immediateRecoveryDay]) != nil {
            var effectiveDays = days.filter { $0.dateKey != immediateRecoveryDay.dateKey }
            effectiveDays.append(immediateRecoveryDay)
            effectiveDays.sort { $0.dateKey < $1.dateKey }
            return HealthMonitor.make(days: effectiveDays, session: session, analyzing: analyzing)
        }
        return HealthMonitor.make(days: days, session: session, analyzing: analyzing)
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
}
