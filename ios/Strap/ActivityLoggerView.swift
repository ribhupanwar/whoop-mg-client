import SwiftUI
import Combine

/// Manual activity entry. Lifting is logged as sets × reps × load; everything
/// else by minutes. Nothing here feeds a score — it is the user's own log.
struct ActivityLoggerView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var kind: ActivityKind = .lift
    @State private var name = ""
    @State private var minutes = 45
    @State private var sets: [WorkSet] = [WorkSet(reps: 8, loadKG: 60.0)]
    // Retain edited text separately so an invalid/partial paste cannot
    // silently reuse the previously saved numeric value.
    @State private var editedLoads: [UUID: String] = [:]
    @State private var notes = ""
    @State private var activitySearch = ""
    @State private var showsActivityPicker = false
    @State private var activityCategory: ActivityPickerCategory = .all
    @State private var newActivityID = UUID()
    @State private var saving = false
    @State private var strengthTemplatesExpanded = false
    @State private var strengthRepeatTemplates: [ManualStrengthRepeat.Template] = []
    @State private var pendingStrengthTemplate: ManualStrengthRepeat.Template?
    @State private var showStrengthRepeatConfirmation = false
    @State private var strengthRepeatError: String?
    
    private let editing: ManualActivity?
    private let today = JournalStore.dayKey(for: Date())

    init(editing: ManualActivity? = nil) {
        self.editing = editing
        _kind = State(initialValue: editing?.kind ?? .lift)
        _name = State(initialValue: editing?.name ?? "")
        _minutes = State(initialValue: editing?.minutes ?? 45)
        _sets = State(initialValue: editing?.sets ?? [WorkSet(reps: 8, loadKG: 60.0)])
        _notes = State(initialValue: editing?.notes ?? "")
    }


    var body: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 0) {
                    kindPanel
                    if editing == nil, kind.usesSets, !strengthRepeatTemplates.isEmpty {
                        strengthRepeatPanel(strengthRepeatTemplates)
                    }
                    if let error = strengthRepeatError { Hint(error) }
                    detailsPanel
                    if kind.usesSets {
                        setsPanel
                    }
                    if let error = store.activityWriteError { Hint("Activity was not saved; original history is preserved. " + error) }
                    Hint("Manual entries stay self-reported. The band measures heart rate and movement; it never sees load, so nothing from this sheet becomes strain or recovery.")
                }
            }
            .navigationTitle(editing == nil ? "ADD ACTIVITY" : "EDIT ACTIVITY")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .foregroundStyle(Color.appMuted)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .font(StrapTypography.body(17, weight: .bold))
                        .foregroundStyle(Color.appAccent)
                        .disabled(saving || !(1...600).contains(minutes) || (kind.usesSets && validatedSets == nil))
                }
            }
            // Only changes to the existing manual archive rebuild the small
            // convenience list, not every form keystroke or live band update.
            .onReceive(store.$manualActivities.receive(on: RunLoop.main)) { entries in
                guard editing == nil else { return }
                strengthRepeatTemplates = ManualStrengthRepeat.templates(from: entries)
            }
            .fullScreenCover(isPresented: $showsActivityPicker) {
                activityPicker
            }
            // An adaptive confirmation popover can omit the explicit Cancel
            // action. Keep a native alert with both real choices.
            .alert("Repeat this strength log?", isPresented: $showStrengthRepeatConfirmation,
                   presenting: pendingStrengthTemplate) { template in
                Button("Use as starting point") {
                    applyStrengthTemplate(template)
                    pendingStrengthTemplate = nil
                }
                Button("Cancel", role: .cancel) {
                    pendingStrengthTemplate = nil
                }
            } message: { template in
                Text("Replace the current activity type, name and set inputs with “\(template.name)” from \(template.dateKey)? Your current duration and notes stay unchanged. Review the actual reps and load before saving. Nothing is saved automatically.")
            }
        }
    }

    // MARK: Panels

    private var kindPanel: some View {
        Panel {
            SectionTitle("Select Activity")
            Button {
                activitySearch = ""
                activityCategory = .all
                showsActivityPicker = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: kind.icon).foregroundStyle(Color.appAccent)
                    Text(kind.label)
                        .font(StrapTypography.body(14, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Color.appMuted)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("manual.activityPicker")
        }
    }

    private var activityPicker: some View {
        NavigationStack {
            Screen {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Search activities", text: $activitySearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(StrapTypography.body(13))
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
                        .accessibilityIdentifier("manual.activitySearch")
                    HStack {
                        ForEach(ActivityPickerCategory.allCases) { category in
                            Button { activityCategory = category } label: {
                                Text(category.rawValue)
                                    .font(StrapTypography.body(11, weight: .bold))
                                    .foregroundStyle(activityCategory == category ? Color.appAccent : Color.appMuted)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(activityCategory == category ? .isSelected : [])
                        }
                    }
                    let options = ActivityKind.allCases.filter {
                        activityCategory.includes($0) &&
                        (activitySearch.isEmpty || $0.label.localizedCaseInsensitiveContains(activitySearch))
                    }.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
                    if options.isEmpty {
                        Text("No matching activities").foregroundStyle(Color.appMuted)
                    }
                    LazyVStack(spacing: 4) {
                        ForEach(options) { option in
                            Button {
                                kind = option
                                showsActivityPicker = false
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: option.icon).frame(width: 24)
                                    Text(option.label)
                                    Spacer()
                                    if kind == option { Image(systemName: "checkmark") }
                                }
                                .font(StrapTypography.body(14))
                                .foregroundStyle(kind == option ? Color.appAccent : Color.appFG)
                                .padding(14)
                                .background(RoundedRectangle(cornerRadius: 10).fill(Color.appRaised))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("SELECT ACTIVITY")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Back") { showsActivityPicker = false }
                }
            }
        }
    }

    private func strengthRepeatPanel(_ templates: [ManualStrengthRepeat.Template]) -> some View {
        Panel {
            DisclosureGroup(isExpanded: $strengthTemplatesExpanded) {
                Hint("Use a past manual entry as editable starting values, not as a measurement of today's workout.")
                ForEach(templates) { template in
                    Button {
                        pendingStrengthTemplate = template
                        showStrengthRepeatConfirmation = true
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(template.name)
                                    .font(StrapTypography.body(14, weight: .semibold))
                                    .foregroundStyle(Color.appFG)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text("\(template.kind.label) · \(template.dateKey)")
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                                Text(template.summary)
                                    .font(StrapTypography.body(11))
                                    .foregroundStyle(Color.appMuted)
                            }
                            Spacer()
                            Image(systemName: "plus.circle")
                                .foregroundStyle(Color.appAccent)
                        }
                        .padding(10)
                        .frame(minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("manual.strengthRepeat.template." + template.id.uuidString)
                    .accessibilityHint("Review before copying editable set values into a new draft")
                }
                Hint("Only unmerged previous manual strength entries with 1–30 valid sets are offered. Long or invalid legacy entries remain in history.")
            } label: {
                Text("Repeat a previous strength log")
                    .font(StrapTypography.body(14, weight: .semibold))
                    .foregroundStyle(Color.appFG)
            }
            // A group-level accessibility identifier is inherited by its
            // template buttons. Keep the disclosure's own label and each
            // button's original saved-activity identifier independent.
            .tint(Color.appAccent)
        }
    }

    private func applyStrengthTemplate(_ template: ManualStrengthRepeat.Template) {
        guard editing == nil, kind.usesSets,
              let draft = ManualStrengthRepeat.confirmedDraft(
                from: template, confirmed: true, activities: store.manualActivities,
                excluding: Set([newActivityID] + sets.map(\.id))
              ) else {
            strengthRepeatError = "That previous log is no longer available to repeat. Your current entries are unchanged."
            return
        }
        newActivityID = draft.id
        kind = draft.kind
        name = draft.name
        sets = draft.sets
        editedLoads.removeAll()
        strengthRepeatError = nil
        strengthTemplatesExpanded = false
        // Intentionally keep current date, duration and notes; Save remains
        // the only persistence action and keeps its existing validation.
    }

    private var detailsPanel: some View {
        Panel {
            SectionTitle("Details")
            row(label: "Name") {
                TextField(kind.label, text: $name)
                    .multilineTextAlignment(.trailing)
                    .font(StrapTypography.body(15))
                    .foregroundStyle(Color.appFG)
                    .frame(maxWidth: 180)
            }
            Stepper(value: $minutes, in: 1...600, step: 5) {
                HStack {
                    Text("Duration")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    Spacer()
                    Text("\(minutes) min")
                        .font(StrapTypography.body(13, weight: .medium))
                        .foregroundStyle(Color.appFG)
                }
            }
            .tint(.appAccent)
            .padding(.vertical, 4)
            TextField("Notes (optional)", text: $notes, axis: .vertical)
                .lineLimit(2...5)
                .font(StrapTypography.body(13))
                .foregroundStyle(Color.appFG)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
                .padding(.top, 6)
        }
    }

    private var setsPanel: some View {
        Panel {
            HStack {
                SectionTitle("Sets")
                Spacer()
                Button {
                    guard let valid = validatedSets else { return }
                    sets.append(WorkSet(reps: valid.last?.reps ?? 8, loadKG: valid.last?.loadKG ?? 60.0))
                } label: {
                    Text("+ ADD SET")
                        .font(StrapTypography.body(10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Color.appAccent)
                }
                .buttonStyle(.plain)
                .disabled(validatedSets == nil)
            }
            ForEach($sets) { $set in
                HStack(spacing: 10) {
                    Text("SET")
                        .font(StrapTypography.body(10, weight: .medium))
                        .tracking(0.6)
                        .foregroundStyle(Color.appMuted)
                    if (1...100).contains(set.reps) {
                        Stepper(value: $set.reps, in: 1...100, step: 1) {
                            Text("\(set.reps) reps")
                                .font(StrapTypography.body(13))
                                .foregroundStyle(Color.appFG)
                        }
                        .tint(.appAccent)
                    } else {
                        // Retained legacy counts outside the form's normal
                        // range must not be clamped or incremented implicitly.
                        Text("\(set.reps) reps")
                        Button("Reset reps to 1") { set.reps = 1 }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.appAccent)
                    }
                    Spacer()
                    loadField(for: set)
                    Text("kg")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                    if sets.count > 1 {
                        Button {
                            let id = set.id
                            editedLoads.removeValue(forKey: id)
                            sets.removeAll { $0.id == id }
                        } label: {
                            Image(systemName: "minus.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(Color.appMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 5)
            }
            if !sets.isEmpty {
                Hint(volumeText)
            }
        }
    }

    private func loadField(for set: WorkSet) -> some View {
        TextField("kg", text: Binding<String>(
            get: { editedLoads[set.id] ?? ManualSetTotals.formatLoad(set.loadKG) },
            set: { editedLoads[set.id] = $0 }
        ))
        .keyboardType(.decimalPad)
        .textFieldStyle(.plain)
        .multilineTextAlignment(.trailing)
        .font(StrapTypography.body(14))
        .foregroundStyle(Color.appFG)
        .frame(width: 54)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.appRaised))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
    }

    private var validatedSets: [WorkSet]? {
        ManualSetTotals.resolvingEdits(sets, editedLoads: editedLoads)
    }

    private var volumeText: String {
        guard let valid = validatedSets, let totals = ManualSetTotals.calculate(valid) else {
            return "Set totals unavailable. " + ManualSetTotals.invalidMessage
        }
        return "\(valid.count) sets · \(totals.summary) total volume"
    }

    private func row<Control: View>(label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(StrapTypography.body(12))
                .foregroundStyle(Color.appMuted)
            Spacer()
            control()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.appRaised))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.appLine.opacity(0.35), lineWidth: 1))
        .padding(.bottom, 10)
    }

    private func save() {
        guard !saving, (1...600).contains(minutes) else { return }
        let selectedSets: [WorkSet]
        if kind.usesSets {
            guard let valid = validatedSets else { return }
            selectedSets = valid
        } else {
            selectedSets = []
        }
        saving = true
        defer { saving = false }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let activity = ManualActivity(
            id: editing?.id ?? newActivityID,
            dateKey: editing?.dateKey ?? today,
            kind: kind,
            name: trimmed.isEmpty ? kind.label : trimmed,
            minutes: minutes,
            sets: selectedSets,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            mergedFrom: editing?.mergedFrom
        )
        if store.addActivity(activity) { dismiss() }
    }
}
