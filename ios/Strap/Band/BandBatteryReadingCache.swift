import Combine
import Foundation

/// Where a battery percentage came from. A cached reading is its own category so
/// a saved value is never presented as a live one.
enum BandBatteryOrigin: String, Equatable {
    case vendorTelemetry, standardGATT, cached

    init(_ source: BandBatteryEvidence.Source) {
        switch source {
        case .hello, .statusPacket: self = .vendorTelemetry
        case .standardGATT: self = .standardGATT
        }
    }

    var label: String {
        switch self {
        case .vendorTelemetry: return "band telemetry"
        case .standardGATT: return "standard Bluetooth battery service"
        case .cached: return "saved reading"
        }
    }
}

/// The last battery reading the saved band actually reported. `observedAt` is the
/// time of the original observation and is never refreshed when it is reused.
struct BandBatteryCachedReading: Codable, Equatable {
    let bandID: String
    let percent: Int
    let observedAt: Date
    /// `BandBatteryEvidence.Source.rawValue` of the original reading.
    let source: String

    var origin: BandBatteryOrigin? {
        BandBatteryEvidence.Source(rawValue: source).map(BandBatteryOrigin.init)
    }
}

/// `BandLink` keeps battery evidence per connection, so a disconnect, relaunch or
/// an evidence window that expired left the UI with nothing to say about the last
/// reported level. This cache records only readings `BandLink` already published,
/// with their own timestamps, and never invents one.
/// All updates arrive on the main queue (`attach` hops there before reading the band).
final class BandBatteryReadingCache: ObservableObject {
    static let shared = BandBatteryReadingCache()
    static let defaultsKey = "strap.band.battery_last_reading.v1"
    /// Tolerance for phone/strap clock skew before a timestamp is rejected as future.
    static let futureTolerance: TimeInterval = 120

    @Published private(set) var reading: BandBatteryCachedReading?

    private let defaults: UserDefaults
    private var cancellable: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reading = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(BandBatteryCachedReading.self, from: $0) }
    }

    /// The saved reading, only for the band it was observed on.
    func lastReading(for bandID: String?) -> BandBatteryCachedReading? {
        guard let bandID, let reading, reading.bandID == bandID else { return nil }
        return reading
    }

    func attach(to band: BandLink) {
        let triggers: [AnyPublisher<Void, Never>] = [
            band.$preferredBandID.map { _ in () }.eraseToAnyPublisher(),
            band.$batteryPercent.map { _ in () }.eraseToAnyPublisher(),
            band.$batteryObservedAt.map { _ in () }.eraseToAnyPublisher(),
            band.$batterySource.map { _ in () }.eraseToAnyPublisher()
        ]
        // BandLink assigns percent, timestamp and source one after another; read
        // them after the hop so they are paired as one reading.
        cancellable = Publishers.MergeMany(triggers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak band] in
                guard let self, let band else { return }
                self.observe(bandID: band.preferredBandID, percent: band.batteryPercent,
                             observedAt: band.batteryObservedAt, source: band.batterySource)
            }
    }

    func observe(
        bandID: String?, percent: Int?, observedAt: Date?, source: BandBatteryEvidence.Source?,
        now: Date = Date()
    ) {
        if let reading, reading.bandID != bandID { clear() }
        guard let bandID, let percent, (0...100).contains(percent),
              let observedAt, let source else { return }
        guard observedAt <= now.addingTimeInterval(Self.futureTolerance) else { return }
        if let existing = reading, existing.bandID == bandID, existing.observedAt >= observedAt { return }
        let new = BandBatteryCachedReading(
            bandID: bandID, percent: percent, observedAt: observedAt, source: source.rawValue)
        reading = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private func clear() {
        reading = nil
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}

/// Chooses what the UI may claim. A live reading keeps `BandLink`'s own source and
/// timestamp; otherwise the saved reading is used with its original timestamp.
enum BandBatteryPresentationResolver {
    static func resolve(
        livePercent: Int?, liveObservedAt: Date?, liveSource: BandBatteryEvidence.Source?,
        cached: BandBatteryCachedReading?, hasBand: Bool, connected: Bool, now: Date
    ) -> BandBatteryPresentation {
        guard hasBand else {
            return BandBatteryPresentation(
                percent: nil, currentLinkObservedAt: nil, cachedObservedAt: nil, connected: connected, now: now)
        }
        if let livePercent {
            return BandBatteryPresentation(
                percent: livePercent, currentLinkObservedAt: liveObservedAt, cachedObservedAt: nil,
                connected: connected, now: now, origin: liveSource.map(BandBatteryOrigin.init))
        }
        if let cached {
            return BandBatteryPresentation(
                percent: cached.percent, currentLinkObservedAt: nil, cachedObservedAt: cached.observedAt,
                connected: connected, now: now, origin: .cached, reportedBy: cached.origin)
        }
        return BandBatteryPresentation(
            percent: nil, currentLinkObservedAt: nil, cachedObservedAt: nil, connected: connected, now: now)
    }
}
