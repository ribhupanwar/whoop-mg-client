import HealthKit
import SwiftUI

/// Read-only access to recordings in HealthKit. These are never admitted to the MG archive.
struct AppleWatchECGView: View {
    @State private var reader = AppleWatchECGReader()
    @State private var recordings: [HKElectrocardiogram] = []
    @State private var attempted = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Button("Read recent Apple Watch ECGs") {
                    busy = true
                    error = nil
                    Task {
                        defer { busy = false; attempted = true }
                        do { recordings = try await reader.recentRecordings() }
                        catch { self.error = "Apple Health could not be read." }
                    }
                }.disabled(busy)
                if busy { ProgressView() }
                if let error { Text(error).foregroundStyle(.secondary) }
                if attempted && recordings.isEmpty && error == nil {
                    Text("No readable Apple Watch ECGs. Check STRAP’s ECG access in Apple Health.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("Recordings are read from Apple Health on this iPhone. They stay separate from WHOOP MG recordings.")
            }
            if !recordings.isEmpty {
                Section("Apple Watch") {
                    ForEach(recordings, id: \.uuid) { recording in
                        NavigationLink {
                            AppleWatchECGDetail(recording: recording, reader: reader)
                        } label: {
                            Text(recording.startDate.formatted(date: .abbreviated, time: .shortened))
                        }
                    }
                }
            }
        }
        .navigationTitle("Apple Watch ECG")
    }
}

private struct AppleWatchECGDetail: View {
    let recording: HKElectrocardiogram
    let reader: AppleWatchECGReader
    @State private var samples: [AppleWatchECGReader.Voltage] = []
    @State private var failed = false
    @State private var offset = 0.0

    var body: some View {
        List {
            Section("Apple Watch recording") {
                LabeledContent("Recorded", value: recording.startDate.formatted())
                LabeledContent("Apple Health result", value: AppleWatchECGReader.classificationLabel(recording.classification))
                if let bpm = recording.averageHeartRate?.doubleValue(for: HKUnit.count().unitDivided(by: .minute())),
                   bpm.isFinite, bpm > 0 {
                    LabeledContent("Average heart rate", value: "\(Int(bpm.rounded())) bpm")
                }
                if let hz = recording.samplingFrequency?.doubleValue(for: .hertz()), hz.isFinite, hz > 0 {
                    LabeledContent("Sample rate", value: "\(Int(hz.rounded())) Hz")
                }
            }
            Section("Voltage (µV)") {
                if failed {
                    Text("The full voltage series could not be read.")
                } else if let last = samples.last {
                    let window = 5.0
                    let visible = samples.filter { (offset...(offset + window)).contains($0.seconds) }
                    Canvas { context, size in
                        guard !visible.isEmpty else { return }
                        let peak = max(1, visible.map { abs($0.microvolts) }.max() ?? 0)
                        var trace = Path()
                        for (index, point) in visible.enumerated() {
                            let x = (point.seconds - offset) * size.width / window
                            let y = size.height * (0.5 - 0.45 * point.microvolts / peak)
                            if index == 0 { trace.move(to: CGPoint(x: x, y: y)) }
                            else { trace.addLine(to: CGPoint(x: x, y: y)) }
                        }
                        context.stroke(trace, with: .color(.appAccent), lineWidth: 1)
                    }
                    .frame(height: 140)
                    .accessibilityLabel("Five-second Apple Watch ECG waveform")
                    if last.seconds > window {
                        Slider(value: $offset, in: 0...(last.seconds - window)) {
                            Text("Recording position")
                        }
                    }
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle("ECG recording")
        .task {
            do { samples = try await reader.voltages(for: recording) }
            catch { failed = true }
        }
    }
}

final class AppleWatchECGReader {
    struct Voltage {
        let seconds: Double
        let microvolts: Double
    }

    enum ReadError: Error {
        case unavailable
        case incompleteSeries
    }

    private let store = HKHealthStore()

    static func isAppleWatch(productType: String?) -> Bool {
        productType?.hasPrefix("Watch") == true
    }

    static func classificationLabel(_ classification: HKElectrocardiogram.Classification) -> String {
        switch classification {
        case .notSet: return "Not classified by Apple Health"
        case .sinusRhythm: return "Sinus rhythm (Apple Watch)"
        case .atrialFibrillation: return "Atrial fibrillation (Apple Watch)"
        case .inconclusiveLowHeartRate: return "Inconclusive · low heart rate"
        case .inconclusiveHighHeartRate: return "Inconclusive · high heart rate"
        case .inconclusivePoorReading: return "Inconclusive · poor recording"
        case .inconclusiveOther: return "Inconclusive"
        case .unrecognized: return "Unrecognized"
        @unknown default: return "Unavailable"
        }
    }

    @MainActor
    func recentRecordings() async throws -> [HKElectrocardiogram] {
        guard HKHealthStore.isHealthDataAvailable() else { throw ReadError.unavailable }
        let type = HKObjectType.electrocardiogramType()
        try await store.requestAuthorization(toShare: [], read: [type])
        return try await withCheckedThrowingContinuation { continuation in
            let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)
            let query = HKSampleQuery(sampleType: type, predicate: nil, limit: 30, sortDescriptors: [sort]) {
                _, samples, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                let ecgs = (samples ?? []).compactMap { $0 as? HKElectrocardiogram }
                    .filter { Self.isAppleWatch(productType: $0.sourceRevision.productType) }
                continuation.resume(returning: ecgs)
            }
            store.execute(query)
        }
    }

    @MainActor
    func voltages(for recording: HKElectrocardiogram) async throws -> [Voltage] {
        let expectedCount = recording.numberOfVoltageMeasurements
        guard (2...32_768).contains(expectedCount) else { throw ReadError.incompleteSeries }
        return try await withCheckedThrowingContinuation { continuation in
            var voltages: [Voltage] = []
            voltages.reserveCapacity(expectedCount)
            let microvolt = HKUnit.voltUnit(with: .micro)
            let query = HKElectrocardiogramQuery(electrocardiogram: recording) { _, measurement, done, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                if let measurement {
                    guard voltages.count < expectedCount,
                          let value = measurement.quantity(for: .appleWatchSimilarToLeadI)?.doubleValue(for: microvolt),
                          value.isFinite, measurement.timeSinceSampleStart.isFinite,
                          measurement.timeSinceSampleStart >= 0,
                          voltages.last.map({ $0.seconds < measurement.timeSinceSampleStart }) ?? true else { return }
                    voltages.append(Voltage(seconds: measurement.timeSinceSampleStart, microvolts: value))
                }
                if done {
                    if voltages.count == expectedCount { continuation.resume(returning: voltages) }
                    else { continuation.resume(throwing: ReadError.incompleteSeries) }
                }
            }
            store.execute(query)
        }
    }
}
