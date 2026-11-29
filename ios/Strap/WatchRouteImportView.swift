import SwiftUI
import UniformTypeIdentifiers

struct WatchRouteImportView: View {
    @State private var importing = false
    @State private var status = ""

    var body: some View {
        Form {
            Button("Send GPX Route to Apple Watch") { importing = true }
            Text("The latest received route is available in Route Preview on your Watch. Route geometry is stored on the Watch for offline use.")
                .font(.footnote)
            if !status.isEmpty { Text(status) }
        }
        .navigationTitle("Apple Watch Routes")
        .fileImporter(isPresented: $importing,
                      allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml]) { result in
            do {
                let url = try result.get()
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 5_000_000 else { throw CocoaError(.fileReadTooLarge) }
                try WatchRunLink.shared.sendRoute(WatchRoute(gpx: Data(contentsOf: url)))
                status = "Route queued. Check Route Preview on your Watch after it syncs."
            } catch {
                status = "Could not import the route. \(error.localizedDescription)"
            }
        }
    }
}
