import SwiftUI
import UniformTypeIdentifiers

struct ECGArchiveView: View {
    let load: @MainActor () async throws -> [ArchivedECGSegment]
    @State private var segments: [ArchivedECGSegment] = []
    @State private var sessions: [ArchivedECGSession] = []
    @State private var sessionSelection: ArchivedECGSession.ID?
    @State private var selection: ArchivedECGSegment.ID?
    @State private var comparison: ArchivedECGSegment.ID?
    @State private var zoom = 1
    @State private var loading = false
    @State private var loadError: String?
    @State private var exportError: String?
    @State private var exportDocument: ECGSegmentDocument?
    @State private var exporting = false

    private var selectedSession: ArchivedECGSession? {
        sessions.first { $0.id == sessionSelection } ?? sessions.first
    }
    private var visibleSegments: [ArchivedECGSegment] {
        selectedSession?.segments ?? segments
    }
    private var selected: ArchivedECGSegment? {
        visibleSegments.first { $0.id == selection } ?? visibleSegments.first
    }
    private var compared: ArchivedECGSegment? { segments.first { $0.id == comparison } }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 16) {
                if let loadError {
                    Text(loadError).foregroundStyle(Color.appWarn)
                } else if loading {
                    ProgressView("Reading saved ECG…")
                } else if let selected {
                    if let activeSession = selectedSession {
                        sessionSummaryCard(activeSession)
                    }
                    Panel {
                        if sessions.count > 1 {
                            Picker("Session", selection: $sessionSelection) {
                                ForEach(sessions) { session in
                                    sessionLabel(session).tag(Optional(session.id))
                                }
                            }
                            .onChange(of: sessionSelection) {
                                selection = selectedSession?.segments.first?.id
                                comparison = nil
                            }
                        }
                        Picker("Segment", selection: $selection) {
                            ForEach(visibleSegments) { segment in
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
                    Hint("Passive WHOOP MG archive in uncalibrated native units. Discrete sessions split at >2s gaps; no clinical rhythm classification or active acquisition commands.")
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
                      contentTypes: [exportDocument?.contentType ?? .json],
                      defaultFilename: exportDocument?.contentType == .pdf ? "STRAP-ECG-Waveform" : "STRAP-ECG",
                      onCompletion: { result in
                          if case .failure(let error) = result { exportError = error.localizedDescription }
                          exportDocument = nil
                      },
                      onCancellation: { exportDocument = nil })
    }

    private func sessionLabel(_ session: ArchivedECGSession) -> Text {
        Text("\(session.label) · \(session.startDate.formatted(date: .abbreviated, time: .shortened)) (\(session.segments.count) seg)")
    }

    private func sessionSummaryCard(_ session: ArchivedECGSession) -> some View {
        Panel {
            CardHead(title: "\(session.label) session", trailing: session.state.rawValue)
            Text("\(session.segments.count) continuous segments · \(session.totalSamples) samples · \(session.durationSeconds)s span")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            if session.allFlatline {
                Text("Signal shape: flatline / constant wire codes")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appWarn)
            }
            if session.lostContactObserved {
                Text("Lead contact loss observed in raw status bits")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appWarn)
            }
            if !session.unreadableReasons.isEmpty {
                Text("Quality flags: \(session.unreadableReasons.joined(separator: ", "))")
                    .font(StrapTypography.body(12))
                    .foregroundStyle(Color.appWarn)
            }
            if let source = session.source {
                Text("Device provenance: \(source)")
                    .font(StrapTypography.body(11))
                    .foregroundStyle(Color.appMuted)
            }
            Button("Export session") {
                do {
                    exportError = nil
                    exportDocument = ECGSegmentDocument(data: try session.exportData())
                    exporting = true
                } catch {
                    exportError = error.localizedDescription
                }
            }
            .foregroundStyle(Color.appAccent)
            .disabled(exporting)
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
            Text("\(segment.captureLabel) · \(segment.samples.count) samples · \(segment.wireSignalShape.rawValue) · native codes")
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
            .disabled(exporting)
            Button("Export waveform PDF") {
                exportWaveformPDF(segment)
            }
            .foregroundStyle(Color.appAccent)
            .disabled(exporting)
        }
    }

    @MainActor
    private func exportWaveformPDF(_ segment: ArchivedECGSegment) {
        guard !exporting else { return }
        exportError = nil
        do {
            exportDocument = ECGSegmentDocument(data: try ArchivedECGWaveformPDF.data(for: segment),
                                                contentType: .pdf)
            exporting = true
        } catch {
            exportDocument = nil
            exportError = "Waveform PDF could not be prepared. The saved ECG and JSON export are unchanged."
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
            let grouped = ArchivedECGSession.group(saved)
            segments = saved
            sessions = grouped
            if !grouped.contains(where: { $0.id == sessionSelection }) {
                sessionSelection = grouped.first?.id
            }
            if !visibleSegments.contains(where: { $0.id == selection }) {
                selection = visibleSegments.first?.id
            }
            if !saved.contains(where: { $0.id == comparison }) { comparison = nil }
        } catch is CancellationError {
            segments = []
            sessions = []
            sessionSelection = nil
            selection = nil
            comparison = nil
        } catch {
            loadError = error.localizedDescription
        }
    }
}

private struct ECGSegmentDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .pdf] }
    let data: Data
    let contentType: UTType

    init(data: Data, contentType: UTType = .json) {
        self.data = data
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        guard Self.readableContentTypes.contains(configuration.contentType),
              let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.data = data
        self.contentType = configuration.contentType
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard configuration.contentType == contentType else {
            throw CocoaError(.fileWriteUnknown)
        }
        return FileWrapper(regularFileWithContents: data)
    }
}
