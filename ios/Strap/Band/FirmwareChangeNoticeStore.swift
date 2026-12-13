import Combine
import Foundation

/// A firmware change observed on one specific band. `BandLink.firmwareChangeNotice`
/// is connection-local: it is cleared on every link reset, and the cached firmware
/// version is overwritten as soon as the new version is read, so after one
/// reconnect or relaunch the notice could never be produced again. This record
/// keeps it for the band it was observed on until it is acknowledged or replaced.
struct FirmwareChangeRecord: Codable, Equatable {
    let bandID: String
    let notice: String
    let observedAt: Date
    var acknowledged: Bool
}

enum FirmwareChangeNoticePolicy {
    static func visibleNotice(_ notice: String?) -> String? {
        guard let text = notice?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// The version announced by `BandLink`'s notice text: "... (old → new); ...".
    static func announcedVersion(in notice: String) -> String? {
        guard let arrow = notice.range(of: " → "),
              let close = notice.range(of: ")", range: arrow.upperBound..<notice.endIndex) else { return nil }
        let version = notice[arrow.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    /// Only the band the notice was observed on may show it, only until it is
    /// acknowledged, and not once the band reports a different version again.
    static func displayedNotice(
        record: FirmwareChangeRecord?,
        preferredBandID: String?,
        currentFirmware: String?
    ) -> String? {
        guard let record, !record.acknowledged, let preferredBandID, record.bandID == preferredBandID,
              let text = visibleNotice(record.notice) else { return nil }
        if let announced = announcedVersion(in: text), let currentFirmware, currentFirmware != announced {
            return nil
        }
        return text
    }
}

/// All updates arrive on the main queue (`attach` hops there before reading the band).
final class FirmwareChangeNoticeStore: ObservableObject {
    static let shared = FirmwareChangeNoticeStore()
    static let defaultsKey = "strap.band.firmware_change_record.v1"

    @Published private(set) var record: FirmwareChangeRecord?
    @Published private(set) var preferredBandID: String?
    @Published private(set) var currentFirmware: String?

    private let defaults: UserDefaults
    private var cancellable: AnyCancellable?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        record = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(FirmwareChangeRecord.self, from: $0) }
    }

    var displayedNotice: String? {
        FirmwareChangeNoticePolicy.displayedNotice(
            record: record, preferredBandID: preferredBandID, currentFirmware: currentFirmware)
    }

    /// Observes the band's existing publishers. Values are read after one main-queue
    /// hop so a multi-property update is seen as one consistent state.
    func attach(to band: BandLink) {
        let triggers: [AnyPublisher<Void, Never>] = [
            band.$preferredBandID.map { _ in () }.eraseToAnyPublisher(),
            band.$firmwareRevision.map { _ in () }.eraseToAnyPublisher(),
            band.$firmwareChangeNotice.map { _ in () }.eraseToAnyPublisher()
        ]
        cancellable = Publishers.MergeMany(triggers)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak band] in
                guard let self, let band else { return }
                self.observe(bandID: band.preferredBandID, firmware: band.firmwareRevision,
                             liveNotice: band.firmwareChangeNotice)
            }
    }

    func observe(bandID: String?, firmware: String?, liveNotice: String?) {
        if preferredBandID != bandID { preferredBandID = bandID }
        if currentFirmware != firmware { currentFirmware = firmware }
        // A notice belongs to the band it was observed on. A different or
        // forgotten band must never inherit it.
        if let record, record.bandID != bandID { clearRecord() }
        guard let bandID, let text = FirmwareChangeNoticePolicy.visibleNotice(liveNotice) else { return }
        // BandLink clears its live notice on reconnect; an unchanged one must not
        // resurrect an acknowledged record, and a new one replaces the old.
        guard record?.bandID != bandID || record?.notice != text else { return }
        store(FirmwareChangeRecord(bandID: bandID, notice: text, observedAt: Date(), acknowledged: false))
    }

    func acknowledge() {
        guard var current = record, !current.acknowledged else { return }
        current.acknowledged = true
        store(current)
    }

    private func store(_ new: FirmwareChangeRecord) {
        record = new
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    private func clearRecord() {
        record = nil
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
