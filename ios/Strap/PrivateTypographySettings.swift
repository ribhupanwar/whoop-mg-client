import SwiftUI
import UniformTypeIdentifiers

struct PrivateTypographySettings: View {
    @State private var importing = false
    @State private var confirmRemoval = false
    @State private var staged: [String] = []
    @State private var message: String?

    var body: some View {
        Panel {
            SectionTitle("PRIVATE TYPOGRAPHY")
            Text("Proxima Nova / DIN Pro")
                .font(StrapTypography.body(15, weight: .semibold))
            Text("Import font files you are licensed to use in this app. Private copies remain on this iPhone. Changes apply after restarting STRAP.")
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            Text("Active: \(PrivateTypography.activeNames.count)/\(PrivateTypography.supportedNames.count) faces")
                .font(StrapTypography.body(12, weight: .semibold))
                .accessibilityIdentifier("typography.activeCount")
            ForEach(PrivateTypography.supportedNames.sorted(), id: \.self) { name in
                HStack {
                    Text(name).font(StrapTypography.body(11))
                    Spacer()
                    Text(PrivateTypography.activeNames.contains(name) ? "Active" :
                         staged.contains(name) ? "Stored / not active" : "Fallback")
                        .font(StrapTypography.body(11, weight: .medium))
                        .foregroundStyle(Color.appMuted)
                }
            }
            Button("Import licensed font files") { importing = true }
                .accessibilityIdentifier("typography.import")
                .padding(.vertical, 4)
            if !staged.isEmpty {
                Button("Remove private font copies", role: .destructive) { confirmRemoval = true }
            }
            if let message {
                Text(message).font(StrapTypography.body(12)).foregroundStyle(Color.appMuted)
            }
            Text("0123456789 %")
                .font(StrapTypography.metric(20))
                .accessibilityLabel("Numeric typography sample")
        }
        .onAppear { staged = PrivateTypography.pendingNames() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font, UTType(filenameExtension: "ttf") ?? .font, UTType(filenameExtension: "otf") ?? .font], allowsMultipleSelection: true) { result in
            do {
                let report = try PrivateTypography.install(result.get())
                staged = PrivateTypography.pendingNames()
                message = "\(report.installed.count) faces stored; \(report.rejected) rejected. Restart STRAP to verify active fonts."
            } catch { message = error.localizedDescription }
        }
        .confirmationDialog("Remove local font copies?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove copies", role: .destructive) {
                do {
                    try PrivateTypography.removeInstalled()
                    staged = []
                    message = "Removed. System fonts will be used after restarting STRAP."
                } catch { message = error.localizedDescription }
            }
        } message: {
            Text("Your original files and health data are not affected.")
        }
    }
}
