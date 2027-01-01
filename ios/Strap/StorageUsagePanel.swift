import SwiftUI

/// Explicit read-only storage audit. No user data or cache deletion route.
struct StorageUsagePanel: View {
    @State private var report: LocalStorageInventory.Report?
    @State private var busy = false

    private static func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    var body: some View {
        Panel {
            SectionTitle("LOCAL STORAGE")
            Button { scan() } label: {
                Label(busy ? "Checking…" : "Check stored file sizes", systemImage: "internaldrive")
                    .font(StrapTypography.body(13.5, weight: .semibold))
                    .foregroundStyle(Color.appAccent)
            }
            .disabled(busy)
            if let report {
                if let total = report.allocatedBytes {
                    Text("Estimated file allocation: " + Self.size(total))
                        .font(StrapTypography.body(13.5, weight: .semibold))
                }
                if let logical = report.logicalBytes {
                    Text("Logical file bytes: " + Self.size(logical))
                        .font(StrapTypography.body(11)).foregroundStyle(Color.appMuted)
                }
                ForEach(LocalStorageInventory.Category.allCases, id: \.self) { category in
                    if let amount = report.usage[category] {
                        HStack {
                            Text(category.rawValue).foregroundStyle(Color.appMuted)
                            Spacer()
                            Text(Self.size(amount.allocatedBytes ?? amount.logicalBytes) + (amount.allocatedBytes == nil ? " (logical)" : ""))
                                .foregroundStyle(Color.appFG)
                        }
                        .font(StrapTypography.body(11))
                    }
                }
                if !report.complete {
                    Hint("Partial inventory: some entries could not be inspected or the scan budget was reached.")
                }
                Hint("File allocation estimates, not the iPhone Settings total: app binary, shared disk blocks, and other system-managed files may differ.")
            }
            Hint("STRAP keeps raw history, existing backups, and recovery evidence. The check never removes files. An intact byte-identical generated JSON report can be reused instead of adding another. A conflicting copy is never overwritten.")
            if busy { ProgressView().controlSize(.small) }
        }
    }

    @MainActor private func scan() {
        guard !busy else { return }
        busy = true
        Task {
            let result = await Task.detached(priority: .utility) {
                let roots = LocalStorageInventory.appRoots()
                let scanned = LocalStorageInventory.scan(roots: roots,
                    shouldContinue: { !Task<Never, Never>.isCancelled })
                return LocalStorageInventory.Report(usage: scanned.usage,
                    complete: scanned.complete && roots.count == 4, entriesVisited: scanned.entriesVisited)
            }.value
            report = result
            busy = false
        }
    }
}
