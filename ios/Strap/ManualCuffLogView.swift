import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Private, user-entered cuff measurements only. This view is not connected
/// to the band, the Health Monitor calculations, or any remote provider.
@MainActor
struct ManualCuffLogView: View {
    static let backupScopeNotice = "The private blood pressure log is not included in STRAP ZIP backups, including automatic backups, or in device backups. Open Health → Blood pressure to export and verify its separate JSON backup."

    private typealias FileAction = ManualCuffImportPresentation.Action
    @State private var readings: [ManualCuffReading] = []
    @State private var isLoaded = false
    @State private var busy = false
    @State private var status: String?
    @State private var failure: String?
    @State private var systolic = ""
    @State private var diastolic = ""
    @State private var source = ""
    @State private var measuredAt = Date()
    @State private var confirmedCuff = false
    @State private var exportPresentation = ManualCuffExportPresentation<CuffBackupDocument>()
    @State private var showingExporter = false
    @State private var importPresentation = ManualCuffImportPresentation()

    private var systolicValue: String? {
        ManualCuffReading.normalizedMMHg(systolic, decimalSeparator: Locale.current.decimalSeparator ?? ".")
    }
    private var diastolicValue: String? {
        ManualCuffReading.normalizedMMHg(diastolic, decimalSeparator: Locale.current.decimalSeparator ?? ".")
    }

    // SwiftUI may clear isPresented before delivering its terminal callback.
    // Both the selected import action and the in-memory export document
    // remain owned until their matching terminal callbacks retire them.
    private var operationInFlight: Bool {
        busy || exportPresentation.isInFlight || showingExporter || importPresentation.isInFlight
    }

    var body: some View {
        let exportToken = exportPresentation.token
        let importToken = importPresentation.token
        Form {
            Section("Cuff measurement") {
                Text("Copy both values from the same cuff measurement. STRAP does not measure, estimate or interpret blood pressure.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                TextField("Systolic (mmHg)", text: $systolic)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("bp.systolic")
                TextField("Diastolic (mmHg)", text: $diastolic)
                    .keyboardType(.decimalPad)
                    .accessibilityIdentifier("bp.diastolic")
                TextField("Cuff label or unknown model", text: $source)
                    .accessibilityIdentifier("bp.source")
                DatePicker("Measurement time", selection: $measuredAt,
                           in: Date(timeIntervalSince1970: 0)...Date(), displayedComponents: [.date, .hourAndMinute])
                Text("The selected time uses the phone’s current time zone. No readings are filled in automatically.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Toggle("I copied this pair from one actual cuff reading", isOn: $confirmedCuff)
                    .accessibilityIdentifier("bp.confirmCuff")
                Button("Save cuff reading", action: save)
                    .disabled(!isLoaded || operationInFlight || !confirmedCuff || systolicValue == nil || diastolicValue == nil ||
                              source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("bp.save")
            }
            .disabled(operationInFlight || !isLoaded)

            Section("Private backup") {
                Text(Self.backupScopeNotice)
                Text("The separate JSON is unencrypted. Save it to a trusted local location you control, then select it with Verify backup. A verification checks the selected file against the currently saved readings; it does not verify an external provider or future availability.")
                Button("Export blood pressure JSON", action: prepareExport)
                    .disabled(!isLoaded || operationInFlight)
                    .accessibilityIdentifier("bp.export")
                Button("Verify existing blood pressure backup") { choose(.verify) }
                    .disabled(!isLoaded || operationInFlight)
                    .accessibilityIdentifier("bp.verify")
                Button("Merge blood pressure backup") { choose(.merge) }
                    .disabled(!isLoaded || operationInFlight)
                    .accessibilityIdentifier("bp.import")
                Text("Import adds missing reading IDs only. Identical records are ignored; conflicting IDs refuse the entire import. This log has no automatic deletion, editing, or clearing.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Saved readings") {
                if busy { ProgressView() }
                if let status { Text(status).font(.footnote) }
                if let failure {
                    Text(failure).font(.footnote).foregroundStyle(.secondary)
                    Button("Retry reading saved log", action: refresh).disabled(operationInFlight)
                }
                if !isLoaded {
                    Text("The saved log has not been read successfully.")
                } else if readings.isEmpty {
                    Text("No cuff readings saved.")
                } else {
                    ForEach(readings) { reading in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(reading.systolicMMHg) / \(reading.diastolicMMHg) mmHg")
                                .font(.headline)
                            Text(reading.measuredDate.formatted(date: .abbreviated, time: .shortened))
                            Text("Shown in your current time zone · entered offset \(reading.enteredOffsetText)")
                                .font(.caption)
                            Text("User-reported cuff · \(reading.sourceLabel)")
                                .font(.caption)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
        .navigationTitle("Blood pressure")
        .onAppear {
            if !isLoaded, !operationInFlight { refresh() }
        }
        .onChange(of: systolic) { _, _ in confirmedCuff = false }
        .onChange(of: diastolic) { _, _ in confirmedCuff = false }
        .onChange(of: source) { _, _ in confirmedCuff = false }
        .onChange(of: measuredAt) { _, _ in confirmedCuff = false }
        .fileExporter(isPresented: $showingExporter, document: exportPresentation.document,
                      contentTypes: [.json], defaultFilename: "STRAP-Blood-Pressure.json",
                      onCompletion: { result in
                          guard exportPresentation.retire(exportToken) else { return }
                          switch result {
                          case .success:
                              status = "Files handoff completed. Select the saved JSON with Verify backup before relying on it."
                          case .failure:
                              status = "No verified backup reported. Existing readings are unchanged."
                          }
                      },
                      onCancellation: {
                          guard exportPresentation.retire(exportToken) else { return }
                          status = "No verified backup reported. Existing readings are unchanged."
                      })
        .fileImporter(isPresented: Binding(
            get: { importPresentation.isPresented(importToken) },
            set: { importPresentation.setPresented($0, token: importToken) }
        ), allowedContentTypes: [.json], allowsMultipleSelection: false,
            onCompletion: { result in
                guard let action = importPresentation.retire(importToken) else { return }
                switch result {
                case .success(let urls):
                    guard urls.count == 1, let url = urls.first else {
                        status = "No blood pressure file was merged or verified."
                        return
                    }
                    acceptSelection(url, action: action)
                case .failure:
                    status = "No blood pressure file was merged or verified."
                }
            },
            onCancellation: { _ = importPresentation.retire(importToken) })
    }

    private func message(for error: Error) -> String {
        (error as? ManualCuffLogError)?.errorDescription ??
            "The private log or selected file could not be processed. No merge or backup success was reported. Retry reading the saved log."
    }

    private func refresh() {
        guard !operationInFlight else { return }
        busy = true
        status = nil
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                readings = try await ManualCuffLogStore.shared.entries()
                isLoaded = true
            } catch {
                isLoaded = false
                failure = message(for: error)
            }
        }
    }

    private func save() {
        guard isLoaded, !operationInFlight, confirmedCuff, let sys = systolicValue, let dia = diastolicValue else { return }
        // Capture this single confirmed pair and its input context before awaiting.
        let label = source, when = measuredAt, entered = Date(), zone = TimeZone.current
        busy = true
        failure = nil
        status = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let reading = try ManualCuffReading.manual(systolic: sys, diastolic: dia, source: label,
                                                          measuredAt: when, enteredAt: entered, enteredZone: zone)
                readings = try await ManualCuffLogStore.shared.add(reading)
                systolic = ""
                diastolic = ""
                measuredAt = Date()
                confirmedCuff = false
                status = "Cuff reading saved privately. Create a fresh separate backup."
            } catch {
                failure = message(for: error)
            }
        }
    }

    private func prepareExport() {
        guard isLoaded, !operationInFlight else { return }
        busy = true
        status = nil
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                let prepared = CuffBackupDocument(bytes: try await ManualCuffLogStore.shared.exportData())
                guard exportPresentation.begin(prepared) != nil else {
                    failure = "A file export is already in progress."
                    return
                }
                showingExporter = true
            } catch {
                failure = message(for: error)
            }
        }
    }

    private func choose(_ action: FileAction) {
        guard isLoaded, !operationInFlight else { return }
        status = nil
        failure = nil
        _ = importPresentation.begin(action)
    }

    private func acceptSelection(_ url: URL, action: FileAction) {
        // The matching terminal callback retired the selection immediately
        // before this synchronous MainActor handoff; no await precedes busy.
        guard isLoaded, !operationInFlight else { return }
        busy = true
        status = nil
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                switch action {
                case .merge:
                    readings = try await ManualCuffLogStore.shared.mergeBackup(from: url)
                    status = "Merge checked and saved. \(readings.count) private cuff readings retained."
                case .verify:
                    let check = try await ManualCuffLogStore.shared.verifyBackup(from: url)
                    status = check.matchesExactly
                        ? "Selected backup matches all \(check.currentCount) currently saved cuff readings."
                        : "Selected JSON is valid but does not exactly match the current log (\(check.selectedCount) selected, \(check.currentCount) saved). Create a fresh export."
                }
            } catch {
                failure = message(for: error)
            }
        }
    }
}

/// The user selects Merge or Verify before opening Files. The binding can
/// become false before the terminal callback, but cannot change this action
/// or admit a new request until that exact callback retires it.
struct ManualCuffImportPresentation {
    enum Action: Equatable { case merge, verify }

    private struct Flight {
        let token: UUID
        let action: Action
        var isPresented: Bool
    }
    private var flight: Flight?

    init() { }

    var token: UUID? { flight?.token }
    var isInFlight: Bool { flight != nil }

    mutating func begin(_ action: Action) -> UUID? {
        guard flight == nil else { return nil }
        let token = UUID()
        flight = Flight(token: token, action: action, isPresented: true)
        return token
    }

    func isPresented(_ token: UUID?) -> Bool {
        guard let token, flight?.token == token else { return false }
        return flight?.isPresented == true
    }

    mutating func setPresented(_ presented: Bool, token: UUID?) {
        // Only explicit begin admits/presents an operation. A system binding
        // reset cannot retire the request or affect a later presentation.
        guard !presented, let token, flight?.token == token else { return }
        flight?.isPresented = false
    }

    mutating func retire(_ token: UUID?) -> Action? {
        guard let token, let current = flight, current.token == token else { return nil }
        flight = nil
        return current.action
    }
}

/// Owns only the selected in-memory export snapshot while a system dialog
/// is in flight. Completion and cancellation use the same retirement gate;
/// a stale callback cannot retire a subsequent document.
struct ManualCuffExportPresentation<Document> {
    private struct Flight {
        let token: UUID
        let document: Document
    }
    private var flight: Flight?

    init() { }

    var token: UUID? { flight?.token }
    var document: Document? { flight?.document }
    var isInFlight: Bool { flight != nil }

    mutating func begin(_ document: Document) -> UUID? {
        guard flight == nil else { return nil }
        let token = UUID()
        flight = Flight(token: token, document: document)
        return token
    }

    @discardableResult
    mutating func retire(_ token: UUID?) -> Bool {
        guard let token, flight?.token == token else { return false }
        flight = nil
        return true
    }
}

private struct CuffBackupDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.json] }
    let bytes: Data

    init(bytes: Data) { self.bytes = bytes }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              data.count <= ManualCuffArchive.byteLimit else { throw ManualCuffLogError.tooLarge }
        _ = try ManualCuffArchive.decode(data)
        bytes = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        // The immutable data originated in the actor's validated export (or
        // the validated ReadConfiguration initializer), so no repeat parse on
        // the file-export UI path.
        guard bytes.count <= ManualCuffArchive.byteLimit else { throw ManualCuffLogError.tooLarge }
        return FileWrapper(regularFileWithContents: bytes)
    }
}
