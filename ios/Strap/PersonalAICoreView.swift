import SwiftUI
import Combine

/// Read-only adapter: use the detector's original boundaries and the user's
/// explicit corrected bounds, never the detector's own labels as truth.
enum PersonalAICoreInput {
    static func corrections(sessions: [SleepSession], now: Date, timezone: TimeZone) -> [PersonalAICore.Correction] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timezone
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timezone
        formatter.dateFormat = "yyyy-MM-dd"
        return sessions.compactMap { session in
            guard session.isEdited, session.isComplete, session.classification == .overnight,
                  session.version == SleepSession.algorithmVersion,
                  session.timezoneIdentifier == timezone.identifier,
                  let sourceEnd = session.sourceEndUnix,
                  Double(session.endUnix) <= now.timeIntervalSince1970 - 1800 else { return nil }
            return PersonalAICore.Correction(day: formatter.string(from: Date(timeIntervalSince1970: Double(session.endUnix))),
                sourceStart: session.sourceStartUnix, sourceEnd: sourceEnd,
                correctedStart: session.startUnix, correctedEnd: session.endUnix)
        }
    }
}

/// Opportunistic scheduling: completed sync, foreground and calendar changes.
/// No new background task identifier or claim of guaranteed daily execution.
struct PersonalAICoreLifecycle: ViewModifier {
    @ObservedObject var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PersonalAICoreStore.enabledKey) private var enabled = true

    func body(content: Content) -> some View {
        content
            .onAppear { schedule() }
            .onChange(of: scenePhase) { _, phase in if phase == .active { schedule() } }
            .onChange(of: enabled) { _, _ in schedule() }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in schedule() }
            .onReceive(store.band.$summary.combineLatest(store.band.$isAnalyzingHistory, store.band.$isSavingHistory)
                .debounce(for: .seconds(2), scheduler: RunLoop.main)) { _, _, _ in schedule() }
    }

    private func schedule() {
        guard enabled, !store.isPreview, !store.band.isAnalyzingHistory, !store.band.isSavingHistory,
              let summary = store.band.summary, let sessions = summary.sleepSessions else { return }
        let now = Date()
        let timezone = TimeZone.current
        let scope = "personal-sleep-boundary-v\(SleepSession.algorithmVersion):\(timezone.identifier)"
        let corrections = PersonalAICoreInput.corrections(sessions: sessions, now: now, timezone: timezone)
        Task(priority: .utility) {
            do { _ = try await PersonalAICoreStore.shared.run(scope: scope, corrections: corrections, now: now) }
            catch { /* Preserve unreadable artifacts; dashboard reports the error. */ }
        }
    }
}

struct PersonalAICoreView: View {
    @AppStorage(PersonalAICoreStore.enabledKey) private var enabled = true
    @State private var snapshot = PersonalAICore.Snapshot()
    @State private var error: String?
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("LOCAL LEARNING") {
                Toggle("Daily personal learning", isOn: $enabled)
                Text("Offline. Learns from completed manual sleep corrections. No sensor values, sleep sessions or health scores are changed.")
                    .font(.footnote)
                LabeledContent("Status", value: enabled ? snapshot.status : "Paused")
                LabeledContent("Corrected nights", value: "\(snapshot.evidence.count)")
                LabeledContent("Training / validation", value: "\(snapshot.trainingCount) / \(snapshot.validationCount)")
                if let date = snapshot.lastRun { LabeledContent("Last learning check", value: date.formatted()) }
            }
            Section("ACCURACY GUARDIAN") {
                LabeledContent("Accepted candidates", value: "\(snapshot.accepted)")
                LabeledContent("Rejected candidates", value: "\(snapshot.rejected)")
                LabeledContent("Rollbacks", value: "\(snapshot.rollbacks)")
                if let base = snapshot.baselineMAE, let candidate = snapshot.candidateMAE {
                    LabeledContent("Baseline boundary MAE", value: "\(Int(base.rounded())) s")
                    LabeledContent("Candidate boundary MAE", value: "\(Int(candidate.rounded())) s")
                }
                if let model = snapshot.model {
                    LabeledContent("Advisory model", value: "v\(model.version)")
                    LabeledContent("Bedtime offset", value: "\(model.startOffset) s")
                    LabeledContent("Wake offset", value: "\(model.endOffset) s")
                }
                Text("A held-out improvement validates only this advisory boundary model, not sleep staging, HRV or Recovery.")
                    .font(.footnote)
            }
            Section("ACCURACY LAB") {
                NavigationLink("Import WHOOP ZIP & compare accuracy") {
                    ReferenceAccuracyView()
                }
                Text("Compare retained official source values with qualified local band observations. No manual JSON required.")
                    .font(.footnote)
            }
            Section("HYBRID INTELLIGENCE") {
                NavigationLink("Optional AI provider & advisory review") {
                    HybridAISettingsView(snapshot: snapshot)
                }
                Text("Local learning never needs an API key. External review is optional and cannot modify models.")
                    .font(.footnote)
            }
            Section("CONTROLS") {
                Button("Refresh learning status") { Task { await load() } }
                Button("Pause and reset learned model", role: .destructive) { confirmReset = true }
                if let error { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("STRAP AI CORE")
        .task { await load() }
        .confirmationDialog("Reset local learning?", isPresented: $confirmReset) {
            Button("Pause and reset", role: .destructive) {
                enabled = false
                Task {
                    do { try await PersonalAICoreStore.shared.reset(); await load() }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { Text("Only the advisory model is removed. Original sleep records and corrections remain.") }
    }

    @MainActor private func load() async {
        do { snapshot = try await PersonalAICoreStore.shared.read(); error = nil }
        catch { self.error = error.localizedDescription }
    }
}
