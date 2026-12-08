import Foundation

/// Low-priority supplemental indexing outside the ACK and morning-score paths.
/// The closed capture remains authoritative; SQLite failures are retryable.
enum AutomaticSensorArchive {
    private static let queue = DispatchQueue(label: "strap.supplemental.archive", qos: .utility)
    /// Sent only when committed historical evidence grows; a read-only
    /// screen can refresh without polling or affecting the sync pipeline.
    static let didInsertEvidence = Notification.Name("strap.recordedSensorEvidence.didInsert")

    private static func notifyIfInserted(_ report: RevisionEvidenceReplay.Report) {
        guard report.insertedCount > 0 else { return }
        NotificationCenter.default.post(name: didInsertEvidence, object: nil)
    }

    static func indexClosedCapture(_ url: URL, databaseURL: URL) {
        queue.async {
            do {
                let database = try HistoryDatabase(url: databaseURL)
                let report = try RevisionEvidenceReplay.replay(directory: url.deletingLastPathComponent(),
                    database: database, onlyFile: url, includeOlder: true)
                notifyIfInserted(report)
            } catch {
                // Do not affect ordinary sync or sleep publication. The next
                // retained-capture pass can retry the original durable bytes.
                BLEDiagnosticLog.shared.log("supplemental archive indexing deferred")
            }
        }
    }

    /// Bounded backlog work on foreground idle; newest large files first is
    /// deliberately not assumed to be most useful. Checkpoints skip prior work.
    static func indexRetained(directory: URL, databaseURL: URL) {
        queue.async {
            do {
                let database = try HistoryDatabase(url: databaseURL)
                let deadline = Date().addingTimeInterval(8)
                let report = try RevisionEvidenceReplay.replay(directory: directory, database: database,
                    includeOlder: true, maximumFiles: 16, minimumStableAge: 60,
                    shouldContinue: { Date() < deadline })
                notifyIfInserted(report)
            } catch {
                BLEDiagnosticLog.shared.log("supplemental backlog indexing deferred")
            }
        }
    }
}
