import SwiftUI

/// Each external request is a user action and has one confirmed destination.
/// No background calls, implicit fallback, automatic sharing or model updates.
struct HybridAISettingsView: View {
    let snapshot: PersonalAICore.Snapshot
    var physiologicalSummary: HybridAIReview.PhysiologicalSummary? = nil
    @AppStorage("strap.aiCore.provider") private var selected = HybridAIProvider.local.rawValue
    @State private var model = ""
    @State private var endpoint = ""
    @State private var key = ""
    @State private var keySaved = false
    @State private var shareSummary = false
    @State private var showConsent = false
    @State private var pendingRequest: URLRequest?
    @State private var pendingProvider: HybridAIProvider?
    @State private var destination = ""
    @State private var busy = false
    @State private var result: String?
    @State private var notice: String?
    @State private var task: Task<Void, Never>?

    private var provider: HybridAIProvider { HybridAIProvider(rawValue: selected) ?? .local }
    private var isPhysiologicalReview: Bool { physiologicalSummary != nil }
    private var mayShareSummary: Bool {
        if isPhysiologicalReview { return provider == .ollama }
        return provider != .openRouterFree
    }
    private var modelKey: String { "strap.aiCore.model." + provider.rawValue }
    private var endpointKey: String { "strap.aiCore.endpoint." + provider.rawValue }

    var body: some View {
        Form {
            Section("ENGINE") {
                Picker("External provider", selection: $selected) {
                    ForEach(HybridAIProvider.allCases) { p in Text(p.rawValue).tag(p.rawValue) }
                }
                Text("Local learning remains independent. External AI is optional and advisory only. Free-tier quotas vary; no automatic fallback or background API calls.")
                    .font(.footnote)
            }
            if provider != .local {
                Section("PROVIDER CONFIGURATION") {
                    TextField("Model identifier", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .disabled(provider == .openRouterFree)
                    if provider == .openRouterFree {
                        Text("Free model router only. Requests stop if quota or availability is exhausted.")
                            .font(.footnote)
                        Link("Create OpenRouter API key", destination: URL(string: "https://openrouter.ai/keys")!)
                    } else if provider == .gemini {
                        Text("Use an eligible free-tier model/project. A billing-enabled project may incur charges.")
                            .font(.footnote)
                        Link("Create Gemini API key", destination: URL(string: "https://aistudio.google.com/app/apikey")!)
                    } else if provider == .groq {
                        Text("Free-tier quotas and eligible models depend on your account.")
                            .font(.footnote)
                        Link("Create Groq API key", destination: URL(string: "https://console.groq.com/keys")!)
                    }
                    if provider.customEndpoint {
                        TextField("https://host/v1/chat/completions", text: $endpoint)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(.URL)
                        Text("For Ollama on your PC, use a trusted HTTPS reverse proxy on a private network. Plain HTTP and invalid certificates are not accepted.")
                            .font(.footnote)
                    }
                    SecureField(provider.needsKey ? "API key" : "Optional proxy token", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    LabeledContent("Keychain", value: keySaved ? "Key saved" : "No saved key")
                    Button("Save API key") { saveKey(remove: false) }.disabled(key.isEmpty)
                    Button("Remove saved key", role: .destructive) { saveKey(remove: true) }
                        .disabled(!keySaved)
                    Button("Test connection") { prepare(.connectionTest) }.disabled(busy)
                }
                Section("ADVISORY REVIEW") {
                    Toggle("Include aggregate learning diagnostics", isOn: $shareSummary)
                        .disabled(busy || !mayShareSummary)
                    Text(isPhysiologicalReview
                         ? "V3 cloud reviews send a generic research prompt only. Optional counts and status are allowed only for your configured Ollama endpoint; verify that it is private."
                         : "Off by default. If enabled, only counts, validation errors and model status are shared. OpenRouter Free receives no personal summary.")
                        .font(.footnote)
                    Button("Request AI review") { prepare(isPhysiologicalReview ? .physiologicalReview : .advisoryReview) }.disabled(busy)
                    if busy {
                        ProgressView("Requesting selected provider…")
                        Button("Cancel request", role: .cancel) { cancel() }
                    }
                    if let result {
                        Text("Unverified external advice").font(.caption).foregroundStyle(.secondary)
                        Text(result).textSelection(.enabled)
                    }
                }
            }
            if let notice { Section("STATUS") { Text(notice).font(.footnote) } }
        }
        .navigationTitle("Hybrid Intelligence")
        .onAppear { load() }
        .onChange(of: selected) { _, _ in cancel(); load() }
        .onChange(of: model) { _, value in
            UserDefaults.standard.set(value, forKey: modelKey)
            refreshKeyStatus()
        }
        .onChange(of: endpoint) { _, value in
            UserDefaults.standard.set(value, forKey: endpointKey)
            key = ""
            shareSummary = false
            refreshKeyStatus()
        }
        .onDisappear { cancel() }
        .confirmationDialog("Send request to selected provider?", isPresented: $showConsent, titleVisibility: .visible) {
            Button("Send request") { send() }
            Button("Cancel", role: .cancel) { pendingRequest = nil; pendingProvider = nil }
        } message: {
            Text(destination)
        }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        busy = false
        pendingRequest = nil
        pendingProvider = nil
        showConsent = false
    }

    private func load() {
        shareSummary = false
        key = ""
        result = nil
        notice = nil
        model = provider == .openRouterFree ? provider.suggestedModel : (UserDefaults.standard.string(forKey: modelKey) ?? provider.suggestedModel)
        endpoint = UserDefaults.standard.string(forKey: endpointKey) ?? ""
        refreshKeyStatus()
    }

    private func refreshKeyStatus() {
        guard let url = try? HybridAIReview.endpoint(for: provider, model: model, custom: endpoint) else {
            keySaved = false; return
        }
        keySaved = !CoachServiceKey.read(provider.keyService(endpoint: url)).isEmpty
    }

    private func saveKey(remove: Bool) {
        do {
            let url = try HybridAIReview.endpoint(for: provider, model: model, custom: endpoint)
            let value = remove ? "" : key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard remove || (!value.isEmpty && value.utf8.count <= 4096 &&
                !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }))
            else { throw HybridAIError.invalidKey }
            guard CoachServiceKey.save(value, service: provider.keyService(endpoint: url)) else {
                notice = "Keychain update failed."; return
            }
            key = ""
            refreshKeyStatus()
            notice = remove ? "Saved key removed." : "Key saved on this iPhone."
        } catch { notice = error.localizedDescription }
    }

    private func prepare(_ purpose: HybridAIReview.Purpose) {
        do {
            let selectedProvider = provider
            let url = try HybridAIReview.endpoint(for: selectedProvider, model: model, custom: endpoint)
            let savedKey = CoachServiceKey.read(selectedProvider.keyService(endpoint: url))
            let include = purpose != .connectionTest && shareSummary && mayShareSummary
            pendingRequest = try HybridAIReview.makeRequest(provider: selectedProvider, model: model,
                custom: endpoint, key: savedKey, purpose: purpose,
                summary: include && purpose == .advisoryReview ? HybridAIReview.Summary(snapshot) : nil,
                physiologicalSummary: include && purpose == .physiologicalReview ? physiologicalSummary : nil)
            pendingProvider = selectedProvider
            destination = "\(selectedProvider.rawValue) • \(url.host ?? "")\n" +
                (include ? "Aggregate learning diagnostics will be sent to the configured destination." :
                    "Only a generic prompt will be sent; no personal learning data.")
                + "\nProvider usage charges may apply."
            showConsent = true
        } catch { notice = error.localizedDescription }
    }

    private func send() {
        guard let request = pendingRequest, let selectedProvider = pendingProvider,
              selectedProvider == provider, !busy else { return }
        pendingRequest = nil
        pendingProvider = nil
        notice = nil
        result = nil
        busy = true
        task = Task { @MainActor in
            do {
                let output = try await HybridAIReview.run(request, provider: selectedProvider)
                guard !Task.isCancelled else { return }
                result = output
            } catch {
                guard !Task.isCancelled else { return }
                // Avoid echoing provider response bodies or credentials.
                notice = (error as? HybridAIError)?.localizedDescription ?? "Request failed. Check network, TLS and provider settings."
            }
            busy = false
            task = nil
        }
    }
}
