import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import AVFoundation
import UIKit

private struct FoodDiaryDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw FoodDiaryError.invalid }
        _ = try FoodDiaryArchive.decode(data)
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct FoodDiaryView: View {
    @Environment(\.dismiss) private var dismiss
    private let diary = FoodDiaryStore.shared

    @State private var entries: [FoodDiaryEntry] = []
    @State private var displayedDay = Date()
    @State private var name = ""
    @State private var basis: FoodBasis?
    @State private var portion = ""
    @State private var nutrientText: [FoodNutrient: String] = [:]
    @State private var eatenAt = Date()
    @State private var source: FoodSource = .manual
    @State private var sourceReference: String?
    @State private var servingDefinition: FoodServingDefinition?
    @State private var editing: FoodDiaryEntry?
    @State private var draftID = UUID()
    @State private var errorText: String?
    @State private var busy = false
    @State private var loaded = false

    @State private var selectedPhoto: PhotosPickerItem?
    @State private var camera = false
    @State private var scan: FoodScanResult?
    @State private var scanning = false
    @State private var scanTask: Task<Void, Never>?
    @State private var scanID = UUID()
    @State private var barcode = ""
    @State private var lookupProduct: FoodBarcodeProduct?
    @State private var lookupConsent = false
    @State private var lookingUp = false
    @State private var lookupTask: Task<Void, Never>?
    @State private var lookupID = UUID()
    @State private var lookupMessage: String?
    @State private var referenceFilter = ""
    @State private var expandedReferences = false
    @State private var exporting = false
    @State private var importing = false
    @State private var document: FoodDiaryDocument?
    @State private var deleteTarget: FoodDiaryEntry?
    @State private var confirmingDelete = false

    private var dayEntries: [FoodDiaryEntry] {
        entries.filter { Calendar.current.isDate($0.eatenAt, inSameDayAs: displayedDay) }
    }
    private var draft: FoodDiaryEntry? {
        guard let basis, let portion = FoodNumeric.parse(portion) else { return nil }
        var nutrients = FoodNutrients()
        for type in FoodNutrient.allCases {
            let text = nutrientText[type, default: ""].trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                guard let value = FoodNumeric.parse(text) else { return nil }
                nutrients[type] = value
            }
        }
        let entry = FoodDiaryEntry(id: draftID, eatenAt: eatenAt,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines), basis: basis, amount: portion,
            nutrients: nutrients, source: source, sourceReference: sourceReference,
            servingDefinition: servingDefinition)
        return entry.isValid ? entry : nil
    }

    var body: some View {
        Form {
            totalsSection
            scanSection
            barcodeSection
            referenceSection
            draftSection
            diarySection
            backupSection
        }
        .navigationTitle("Food diary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
        .task { await reload() }
        .onChange(of: selectedPhoto) { _, photo in
            guard let photo else { return }
            startScan {
                guard let imported = try await photo.loadTransferable(type: ImportedFoodPhoto.self) else {
                    throw FoodScanError.unsuitablePhoto
                }
                return imported.result
            }
        }
        .sheet(isPresented: $camera) {
            FoodCameraPicker { data in
                guard let data else { errorText = FoodScanError.unsuitablePhoto.localizedDescription; return }
                startScan {
                    try await Task.detached(priority: .userInitiated) { try FoodPhotoScanner.analyzeData(data) }.value
                }
            }
            .ignoresSafeArea()
        }
        .confirmationDialog("Look up this barcode online?", isPresented: $lookupConsent, titleVisibility: .visible) {
            Button("Send barcode only") { startLookup() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Sends only the product barcode and standard connection information to Open Food Facts. No photo, meal, diary or band data is sent.")
        }
        .confirmationDialog("Delete this food entry?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete entry", role: .destructive) {
                if let target = deleteTarget { delete(target) }
                deleteTarget = nil
            }
            Button("Cancel", role: .cancel) { deleteTarget = nil }
        }
        .alert("Food diary", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(errorText ?? "") }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "STRAP-Private-Food-Diary") { result in
            document = nil
            if case .failure(let error) = result { errorText = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): importDiary(url)
            case .failure(let error): errorText = error.localizedDescription
            }
        }
        .onDisappear {
            scanID = UUID(); lookupID = UUID()
            scanTask?.cancel(); lookupTask?.cancel()
            scanning = false; lookingUp = false; selectedPhoto = nil
            scan = nil; lookupProduct = nil
        }
    }

    private var totalsSection: some View {
        Section {
            DatePicker("Day", selection: $displayedDay, displayedComponents: .date)
            if !loaded { Text("Loading local diary…").foregroundStyle(.secondary) }
            else if dayEntries.isEmpty { Text("No entries logged for this day.").foregroundStyle(.secondary) }
            else {
                ForEach([FoodNutrient.energy, .protein, .carbohydrates, .fat], id: \.self) { nutrient in
                    let total = FoodDailyTotal.calculate(nutrient, entries: dayEntries)
                    HStack {
                        Text(nutrient.title)
                        Spacer()
                        Text(total.knownTotal.map { "\(readable($0)) \(nutrient.unit)" } ?? "—")
                            .monospacedDigit()
                        if total.knownEntries < total.totalEntries {
                            Text("\(total.knownEntries)/\(total.totalEntries) entries")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Known logged amounts only; unknown nutrients are not zero.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Your logged intake") } footer: {
            Text("These are food estimates, not measured calories burned by STRAP.")
        }
    }

    private var scanSection: some View {
        Section {
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { openCamera() } label: { Label("Scan with camera", systemImage: "camera") }
                    .disabled(scanning || lookingUp)
                    .accessibilityIdentifier("food.scanCamera")
            }
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                Label("Scan a photo", systemImage: "photo")
            }
            .disabled(scanning || lookingUp)
            .accessibilityIdentifier("food.scanPhoto")
            if scanning { ProgressView("Reading on device…") }
            if let scan {
                if !scan.barcodes.isEmpty {
                    ForEach(scan.barcodes, id: \.self) { code in
                        Button("Use barcode " + code) {
                            barcode = code
                            lookupProduct = nil
                            lookupMessage = nil
                        }
                    }
                }
                if scan.label.nutrients.isValid, let labelBasis = scan.label.basis {
                    Button("Apply recognized label (review below)") {
                        apply(scan.label.nutrients, basis: labelBasis, name: nil, source: .label, ref: nil,
                              serving: scan.label.servingDefinition)
                    }
                } else if scan.label.inputLimitExceeded {
                    Text("The recognized label exceeds the scan limit. Try a closer photo or enter the printed values manually.")
                        .font(.footnote)
                } else if scan.label.ambiguousPreparation {
                    Text("Prepared and as-sold nutrition can differ. Enter the correct printed column manually.")
                        .font(.footnote)
                } else if scan.label.multipleBases {
                    Text("Multiple or uncertain nutrition headings were detected. Select the correct column and enter its values manually.")
                        .font(.footnote)
                } else if !scan.lines.isEmpty {
                    Text("No unambiguous label values found. Use the printed label to enter values.")
                        .font(.footnote)
                }
                if !scan.label.ambiguous.isEmpty {
                    Text("Check these uncertain fields: " + scan.label.ambiguous.map(\.title).sorted().joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !scan.possibleImageNames.isEmpty {
                    Text("Possible image names (not verified food or calories)")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(Set(scan.possibleImageNames)).sorted(), id: \.self) { suggestion in
                        Button(suggestion) {
                            // Name suggestion only. Never attach a previously
                            // selected food's nutrient data to a different dish.
                            apply(.init(), basis: nil, name: suggestion, source: .manual, ref: nil)
                            referenceFilter = suggestion; expandedReferences = true
                        }
                    }
                }
                if !scan.lines.isEmpty {
                    DisclosureGroup("Recognized text (temporary)") {
                        Text(scan.lines.joined(separator: "\n"))
                            .font(.caption).textSelection(.enabled)
                    }
                }
                Button("Clear scan") { self.scan = nil }
            }
        } header: { Text("Scan label, barcode or meal photo") } footer: {
            Text("Recognition happens on your iPhone. A meal photo may suggest a name, but cannot establish recipe, grams or exact calories. Confirm a food reference or enter the label and portion.")
        }
    }

    private var barcodeSection: some View {
        Section {
            TextField("EAN / UPC-A / GTIN", text: $barcode)
                .keyboardType(.numberPad)
                .accessibilityIdentifier("food.barcode")
                .onChange(of: barcode) { _, _ in lookupProduct = nil; lookupMessage = nil }
            Button("Look up barcode online") { lookupConsent = true }
                .disabled(FoodBarcode.valid(barcode) == nil || lookingUp || scanning)
            if lookingUp { ProgressView("Looking up product…") }
            if let lookupMessage { Text(lookupMessage).font(.footnote).foregroundStyle(.secondary) }
            if let product = lookupProduct {
                Text(product.name.isEmpty ? "Unnamed product" : product.name).font(.headline)
                if product.options.count > 1 {
                    Text("Multiple label sets are available. Choose the one matching your package; values are never mixed.")
                        .font(.footnote)
                }
                ForEach(product.options) { option in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(option.basis.title).font(.subheadline.weight(.semibold))
                        if let serving = option.servingDefinition {
                            Text("Verify this exact label portion: " + serving.title)
                                .font(.caption)
                        }
                        ForEach([FoodNutrient.energy, .protein, .carbohydrates, .fat], id: \.self) { nutrient in
                            HStack {
                                Text(nutrient.title)
                                Spacer()
                                Text(option.nutrients[nutrient].map { "\(readable($0)) \(nutrient.unit)" } ?? "—")
                            }.font(.caption)
                        }
                        Button("Apply this label (review below)") {
                            apply(option.nutrients, basis: option.basis, name: product.name,
                                  source: .openFoodFacts, ref: product.barcode, serving: option.servingDefinition)
                        }
                    }
                }
            }
            Link(FoodBarcodeLookup.attribution, destination: URL(string: "https://world.openfoodfacts.org/terms-of-use")!)
                .font(.caption)
        } header: { Text("Optional free barcode lookup") } footer: {
            Text("Offline by default. Nothing is sent until you explicitly choose lookup. Database values may be missing or out of date; compare them with the package.")
        }
    }

    private var referenceSection: some View {
        Section {
            DisclosureGroup("Choose a plain-food reference", isExpanded: $expandedReferences) {
                TextField("Search references", text: $referenceFilter)
                let available = FoodReferenceCatalog.entries.filter {
                    referenceFilter.isEmpty || $0.name.localizedCaseInsensitiveContains(referenceFilter)
                        || $0.description.localizedCaseInsensitiveContains(referenceFilter)
                }
                if available.isEmpty { Text("No matching reference. Try an ingredient or manual entry.").font(.caption) }
                ForEach(available) { reference in
                    Button {
                        apply(reference.nutrients, basis: .per100g, name: reference.name,
                              source: .usdaReference, ref: reference.id)
                    } label: {
                        VStack(alignment: .leading) {
                            Text(reference.name)
                            Text(reference.description).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Link("USDA FoodData Central (CC0)", destination: URL(string: "https://fdc.nal.usda.gov/")!)
                .font(.caption)
        } header: { Text("Offline food references") } footer: {
            Text("Generic foods only, by edible weight. Regional recipes and preparation differ. Add oils, sauces and other ingredients separately.")
        }
    }

    private var draftSection: some View {
        Section {
            TextField("Food or ingredient name", text: $name)
                .accessibilityIdentifier("food.name")
            DatePicker("Consumed at", selection: $eatenAt)
            Picker("Nutrition basis", selection: Binding(get: { basis }, set: { selectBasis($0) })) {
                Text("Select the printed basis").tag(nil as FoodBasis?)
                ForEach(FoodBasis.allCases) { b in Text(b.title).tag(Optional(b)) }
            }
            ForEach(FoodNutrient.allCases, id: \.self) { nutrient in
                HStack {
                    Text(nutrient.title + " (" + nutrient.unit + ")")
                    Spacer()
                    TextField("Unknown", text: Binding(
                        get: { nutrientText[nutrient, default: ""] },
                        set: { nutrientText[nutrient] = $0 }))
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .accessibilityIdentifier("food.nutrient." + nutrient.rawValue)
                }
            }
            if basis == .perServing {
                Text(servingDefinition.map { "Count portions of " + $0.title }
                     ?? "Enter the count of the printed label portions, not grams or mL.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Amount eaten" + (basis.map { " (\($0.portionUnit))" } ?? ""), text: $portion)
                .keyboardType(.decimalPad)
                .accessibilityIdentifier("food.portion")
            Text(source.title).font(.caption).foregroundStyle(.secondary)
            if let entry = draft, let consumed = entry.consumed {
                ForEach([FoodNutrient.energy, .protein, .carbohydrates, .fat], id: \.self) { nutrient in
                    HStack {
                        Text("Portion " + nutrient.title.lowercased())
                        Spacer()
                        Text(consumed[nutrient].map { "\(readable($0)) \(nutrient.unit)" } ?? "—").monospacedDigit()
                    }
                }
            }
            Button(editing == nil ? "Confirm & save entry" : "Confirm & save correction") { save() }
                .disabled(draft == nil || busy || !loaded)
                .accessibilityIdentifier("food.save")
            Button("Clear draft", role: .cancel) { clearDraft() }.disabled(busy)
        } header: { Text(editing == nil ? "Review and log food" : "Edit logged food") } footer: {
            Text("Choose the correct basis, confirm ingredients, and enter the amount actually eaten. Changing an already selected basis clears the old values; re-enter values from the correct column. Empty fields remain unknown. No automatic nutrition or HealthKit writing.")
        }
        .disabled(busy)
    }

    private var diarySection: some View {
        Section {
            ForEach(dayEntries) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name).font(.headline)
                    Text("\(entry.eatenAt.formatted(date: .omitted, time: .shortened)) · \(readable(entry.amount)) \(entry.basis.portionUnit)")
                        .font(.caption).foregroundStyle(.secondary)
                    if let serving = entry.servingDefinition {
                        Text(serving.title).font(.caption).foregroundStyle(.secondary)
                    }
                    let calories = entry.consumed?[.energy].map { "\(readable($0)) kcal" } ?? "Calories unknown"
                    Text(calories + " · " + entry.source.title).font(.caption)
                    HStack {
                        Button("Edit") { beginEditing(entry) }.buttonStyle(.borderless).disabled(busy)
                        Spacer()
                        Button("Delete", role: .destructive) {
                            deleteTarget = entry; confirmingDelete = true
                        }.buttonStyle(.borderless).disabled(busy)
                    }
                }
            }
            if dayEntries.isEmpty { Text("No food entries").foregroundStyle(.secondary) }
        } header: { Text("Selected day's food entries") }
    }

    private var backupSection: some View {
        Section {
            Button("Export private food diary JSON") { exportDiary() }.disabled(busy || !loaded)
            Button("Merge a food diary JSON") { importing = true }.disabled(busy || !loaded)
        } header: { Text("Local diary backup") } footer: {
            Text("Food Diary is separate from automatic, standard and large STRAP backups, diagnostic ZIPs and iOS device backups. Export this private JSON yourself before reinstalling. It contains private meal entries and is not encrypted; choose a trusted destination and check that the file is available there. STRAP does not verify destination bytes or cloud upload. Restore merges exact duplicates and refuses conflicting IDs.")
        }
    }

    private func readable(_ value: Double) -> String {
        if value > 0 && value < 0.01 { return "<0.01" }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }

    @MainActor private func reload() async {
        do { entries = try await diary.entries(); loaded = true }
        catch { loaded = false; errorText = "Could not read the local food diary. It was not reset." }
    }
    @MainActor private func selectBasis(_ choice: FoodBasis?) {
        var input = FoodDraftNutritionInput(basis: basis, portion: portion, nutrientText: nutrientText,
            source: source, sourceReference: sourceReference, servingDefinition: servingDefinition)
        input.chooseBasis(choice)
        basis = input.basis; portion = input.portion; nutrientText = input.nutrientText
        source = input.source; sourceReference = input.sourceReference; servingDefinition = input.servingDefinition
    }
    @MainActor private func apply(_ values: FoodNutrients, basis: FoodBasis?, name: String?,
                                   source: FoodSource, ref: String?, serving: FoodServingDefinition? = nil) {
        guard !busy else { return }
        if let name { self.name = name }
        else if editing == nil { self.name = "" }
        self.basis = basis
        self.source = source
        sourceReference = ref
        servingDefinition = serving
        portion = ""
        nutrientText = Dictionary(uniqueKeysWithValues: FoodNutrient.allCases.compactMap { nutrient in
            values[nutrient].map { (nutrient, FoodNumeric.display($0)) }
        })
    }
    @MainActor private func beginEditing(_ entry: FoodDiaryEntry) {
        editing = entry
        draftID = entry.id
        eatenAt = entry.eatenAt
        name = entry.name
        basis = entry.basis
        portion = FoodNumeric.display(entry.amount)
        source = entry.source
        sourceReference = entry.sourceReference
        servingDefinition = entry.servingDefinition
        nutrientText = Dictionary(uniqueKeysWithValues: FoodNutrient.allCases.compactMap { nutrient in
            entry.nutrients[nutrient].map { (nutrient, FoodNumeric.display($0)) }
        })
    }
    @MainActor private func clearDraft() {
        editing = nil; draftID = UUID(); eatenAt = Date()
        name = ""; basis = nil; portion = ""; nutrientText = [:]; source = .manual
        sourceReference = nil; servingDefinition = nil
    }
    @MainActor private func save() {
        guard let draft, !busy, loaded else { return }
        let original = editing
        busy = true
        Task {
            defer { busy = false }
            do {
                if let original { entries = try await diary.replace(original: original, revised: draft) }
                else { entries = try await diary.add(draft) }
                displayedDay = draft.eatenAt
                clearDraft()
            } catch { errorText = error.localizedDescription }
        }
    }
    @MainActor private func delete(_ entry: FoodDiaryEntry) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                entries = try await diary.delete(original: entry)
                if editing?.id == entry.id { clearDraft() }
            } catch { errorText = error.localizedDescription }
        }
    }
    @MainActor private func openCamera() {
        guard UIImagePickerController.isSourceTypeAvailable(.camera), !scanning && !lookingUp else { return }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: camera = true
        case .notDetermined:
            Task {
                if await AVCaptureDevice.requestAccess(for: .video) { camera = true }
                else { errorText = FoodScanError.denied.localizedDescription }
            }
        default: errorText = FoodScanError.denied.localizedDescription
        }
    }
    @MainActor private func startScan(_ operation: @escaping () async throws -> FoodScanResult) {
        guard !scanning, !lookingUp else { selectedPhoto = nil; return }
        let id = UUID(); scanID = id; scan = nil; scanning = true
        scanTask = Task {
            defer {
                if scanID == id { scanning = false; selectedPhoto = nil }
            }
            do {
                let result = try await operation()
                guard !Task.isCancelled, scanID == id else { return }
                scan = result
                if result.lines.isEmpty && result.barcodes.isEmpty && result.possibleImageNames.isEmpty {
                    errorText = "Nothing recognizable. Try a closer photo or manual entry."
                }
            } catch {
                if !Task.isCancelled, scanID == id { errorText = FoodScanError.unsuitablePhoto.localizedDescription }
            }
        }
    }
    @MainActor private func startLookup() {
        guard let code = FoodBarcode.valid(barcode), !lookingUp, !scanning else { return }
        let id = UUID(); lookupID = id; lookingUp = true; lookupProduct = nil; lookupMessage = nil
        lookupTask = Task {
            defer { if lookupID == id { lookingUp = false } }
            do {
                let product = try await FoodBarcodeService.shared.lookup(barcode: code)
                guard lookupID == id, !Task.isCancelled, FoodBarcode.valid(barcode) == code else { return }
                lookupProduct = product
            } catch {
                if lookupID == id, !Task.isCancelled, FoodBarcode.valid(barcode) == code {
                    lookupMessage = error.localizedDescription
                }
            }
        }
    }
    @MainActor private func exportDiary() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                document = FoodDiaryDocument(data: try await diary.exportData())
                exporting = true
            } catch { errorText = error.localizedDescription }
        }
    }
    @MainActor private func importDiary(_ url: URL) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try await Task.detached(priority: .utility) {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    return try FoodDiaryArchive.read(url)
                }.value
                entries = try await diary.mergeImport(data)
            } catch { errorText = "Could not merge the selected diary. Existing entries were not changed. " + error.localizedDescription }
        }
    }
}
