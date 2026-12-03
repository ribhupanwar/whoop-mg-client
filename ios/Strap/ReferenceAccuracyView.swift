import SwiftUI
import UniformTypeIdentifiers

struct ReferenceAccuracyView: View {
    @EnvironmentObject private var store: AppStore
    @State private var sources: ReferenceAccuracyArchive.Sources = [:]
    @State private var showImport = false
    @State private var busy = false
    @State private var status = "Select your official WHOOP ZIP export."
    @State private var metric = ReferenceAccuracy.Metric.hrv

    private var report: ReferenceAccuracy.Report {
        ReferenceAccuracy.report(sources: sources,
            local: store.isPreview || store.band.isAnalyzingHistory || store.band.isSavingHistory ? [] : store.band.days)
    }

    var body: some View {
        let result = report
        let rows = result.rows(metric)
        Form {
            Section("OFFICIAL WHOOP REFERENCE") {
                Button("Import WHOOP ZIP or CSV") { showImport = true }.disabled(busy)
                if busy { ProgressView("Reading reference archive…") }
                Text(status).font(.footnote)
                Text("Reference-only import. No JSON needed, no upload, no replacement of measured values. Import your own official export; source authenticity cannot be established automatically.")
                    .font(.footnote)
            }
            Section("ACCURACY LAB") {
                Picker("Metric", selection: $metric) {
                    ForEach(ReferenceAccuracy.Metric.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                }
                LabeledContent("Reference nights", value: "\(rows.count)")
                LabeledContent("Qualified local pairs", value: "\(rows.compactMap(\.local).count)")
                LabeledContent("Ambiguous references excluded", value: "\(result.ambiguousCount)")
                if let mae = result.mae(metric) {
                    LabeledContent("Mean absolute error", value: String(format: "%.2f %@", mae, metric.unit))
                } else { Text("Not enough aligned local observations.").foregroundStyle(.secondary) }
                Text("Pairs require the same local night and at least 75% window overlap. Imported HRV/RHR with no measured window are not local measurements. These are descriptive differences, not independent validation or automatic model calibration.")
                    .font(.footnote)
                Text("Recovery, day strain, oxygen and stage-level learning require additional provenance/alignment. They are not promoted to training evidence here.")
                    .font(.footnote)
            }
            Section("DATE-WISE COMPARISON") {
                ForEach(Array(rows.reversed())) { row in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(row.reference.day).font(.headline)
                        LabeledContent("WHOOP", value: format(row.reference.value))
                        LabeledContent("STRAP measured/derived", value: format(row.local))
                        LabeledContent("Difference", value: row.delta.map { String(format: "%+.2f %@", $0, metric.unit) } ?? "Not aligned")
                    }
                }
            }
            Section("SOURCE ARCHIVE") {
                ForEach(sources.keys.sorted(), id: \.self) { key in
                    LabeledContent(key, value: "\(sources[key]?.count ?? 0)")
                }
                Text("Original source fields remain local. Reference archive is not yet connected to the advisory model's training loop.")
                    .font(.footnote)
            }
        }
        .navigationTitle("WHOOP Accuracy Lab")
        .task { await reload() }
        .fileImporter(isPresented: $showImport, allowedContentTypes: [.zip, .commaSeparatedText, .plainText]) { selection in
            do {
                let url = try selection.get()
                let scoped = url.startAccessingSecurityScopedResource()
                busy = true
                Task { @MainActor in
                    defer { if scoped { url.stopAccessingSecurityScopedResource() }; busy = false }
                    do {
                        sources = try await ReferenceAccuracyArchive.shared.importFile(url)
                        status = "Reference saved locally. Duplicate source rows are merged."
                    } catch { status = "Reference import failed; previous archive retained." }
                }
            } catch { status = "No reference file selected." }
        }
    }

    private func format(_ value: Double?) -> String {
        value.map { String(format: "%.2f %@", $0, metric.unit) } ?? "Unavailable"
    }

    @MainActor private func reload() async {
        do { sources = try await ReferenceAccuracyArchive.shared.read() }
        catch { status = "Reference archive unreadable; original data retained." }
    }
}
