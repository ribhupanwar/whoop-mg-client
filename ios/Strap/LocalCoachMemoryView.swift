import SwiftUI

struct LocalCoachMemoryView: View {
    @Binding var enabled: Bool
    @State private var entries: [LocalCoachMemory.Exchange] = []
    @State private var status: String?
    @State private var showReset = false
    @State private var busy = false

    var body: some View {
        Form {
            Section {
                Toggle("Remember on-device chats", isOn: $enabled)
                Text("Saved replies stay on this iPhone. Only the offline coach can use them. Turning memory off pauses saving and recall.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Saved conversations") {
                if entries.isEmpty && status == nil {
                    Text("No saved conversations").foregroundStyle(.secondary)
                }
                if let status { Text(status).foregroundStyle(.secondary) }
                ForEach(entries) { entry in
                    DisclosureGroup {
                        Text(entry.answer).font(.callout)
                        Text(entry.date, style: .date).font(.caption).foregroundStyle(.secondary)
                        Button("Delete conversation", role: .destructive) {
                            update { try await LocalCoachMemoryStore.shared.delete(entry.id) }
                        }.disabled(busy)
                    } label: {
                        Text(entry.question).lineLimit(2)
                    }
                }
                if !entries.isEmpty || status != nil {
                    Button("Delete all saved conversations", role: .destructive) {
                        showReset = true
                    }.disabled(busy)
                }
            }
        }
        .navigationTitle("Coach memory")
        .task { await reload() }
        .confirmationDialog("Delete all saved conversations?", isPresented: $showReset, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) {
                update { try await LocalCoachMemoryStore.shared.reset() }
            }
        }
    }

    @MainActor
    private func reload() async {
        do {
            let memory = try await LocalCoachMemoryStore.shared.read()
            entries = Array(memory.exchanges.reversed())
            status = nil
        } catch {
            status = "Saved conversations could not be read."
        }
    }

    @MainActor
    private func update(_ change: @escaping () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do {
                try await change()
                await reload()
            } catch {
                status = "Saved conversations could not be deleted."
            }
        }
    }
}
