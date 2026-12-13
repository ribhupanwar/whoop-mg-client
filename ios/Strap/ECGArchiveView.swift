import SwiftUI
import UniformTypeIdentifiers

struct ECGArchiveView: View {
    let load: @MainActor () async throws -> [ArchivedECGSegment]
    @State private var segments: [ArchivedECGSegment] = []
    @State private var selection: ArchivedECGSegment.ID?
    @State private var comparison: ArchivedECGSegment.ID?
    @State private var zoom = 1
    @State private var loading = false
    @State private var loadError: String?
    @State private var exportError: String?
    @State private var exportDocument: ECGSegmentDocument?
    @State private var exporting = false

    private var selected: ArchivedECGSegment? { segments.first { $0.id == selection } }
    private var compared: ArchivedECGSegment? { segments.first { $0.id == comparison } }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 16) {
                if let loadError {
                    Text(loadError).foregroundStyle(Color.appWarn)
                } else if loading {
                    ProgressView("Reading saved ECG…")
                } else if let selected {
                    Panel {
                        Picker("Segment", selection: $selection) {
                            ForEach(segments) { segment in
                                segmentLabel(segment).tag(Optional(segment.id))
                            }
                        }
                        .onChange(of: selection) { comparison = nil }
                        Picker("Compare with", selection: $comparison) {
                            Text("None").tag(nil as ArchivedECGSegment.ID?)
                            ForEach(segments.filter { $0.id.revision == selected.id.revision && $0.id != selected.id }) { segment in
                                segmentLabel(segment).tag(Optional(segment.id))
                            }
                        }
                        Picker("Zoom", selection: $zoom) {
                            Text("1×").tag(1)
                            Text("2×").tag(2)
                            Text("4×").tag(4)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityLabel("Waveform zoom")
                    }
                    let pair = [selected] + (compared.map { [$0] } ?? [])
                    let lower = pair.compactMap { $0.samples.min() }.min() ?? 0
                    let upper = pair.compactMap { $0.samples.max() }.max() ?? 0
                    ForEach(pair) { segment in
                        waveform(segment, lower: lower, upper: upper)
                    }
                } else {
                    Text("No ECG waveform segments have been saved for this band.")
                        .foregroundStyle(Color.appMuted)
                }
                if let exportError {
                    Text(exportError).foregroundStyle(Color.appWarn)
                }
            }
        }
        .navigationTitle("Saved ECG")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .refreshable { await refresh() }
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: .json, defaultFilename: "STRAP-ECG") { result in
            if case .failure(let error) = result { exportError = error.localizedDescription }
            exportDocument = nil
        }
    }

    private func segmentLabel(_ segment: ArchivedECGSegment) -> Text {
        Text("\(segment.label) · \(segment.date.formatted(date: .abbreviated, time: .standard))")
    }

    private func waveform(_ segment: ArchivedECGSegment, lower: Int32, upper: Int32) -> some View {
        Panel {
            segmentLabel(segment).font(StrapTypography.body(14, weight: .semibold))
            GeometryReader { geometry in
                ScrollView(.horizontal) {
                    Canvas { context, size in
                        let range = max(1, Double(upper) - Double(lower))
                        var trace = Path()
                        for (index, sample) in segment.samples.enumerated() {
                            let fraction = (Double(sample) - Double(lower)) / range
                            let point = CGPoint(
                                x: size.width * CGFloat(index) / CGFloat(max(1, segment.samples.count - 1)),
                                y: size.height * (0.9 - 0.8 * fraction)
                            )
                            if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                        }
                        context.stroke(trace, with: .color(.appSleep), lineWidth: 1.5)
                    }
                    .frame(width: geometry.size.width * CGFloat(zoom), height: 100)
                    .accessibilityLabel("\(segment.label) ECG waveform")
                }
            }
            .frame(height: 108)
            Text("\(segment.captureLabel) · \(segment.samples.count) samples · native codes")
                .font(StrapTypography.body(11))
                .foregroundStyle(Color.appMuted)
            Button("Export segment") {
                do {
                    exportError = nil
                    exportDocument = ECGSegmentDocument(data: try segment.exportData())
                    exporting = true
                } catch {
                    exportError = error.localizedDescription
                }
            }
            .foregroundStyle(Color.appAccent)
        }
    }

    @MainActor
    private func refresh() async {
        guard !loading else { return }
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let saved = try await load()
            segments = saved
            if !saved.contains(where: { $0.id == selection }) { selection = saved.first?.id }
            if !saved.contains(where: { $0.id == comparison }) { comparison = nil }
        } catch is CancellationError {
            segments = []
            selection = nil
            comparison = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct ECGSegmentDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
