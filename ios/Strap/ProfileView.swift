import SwiftUI
import UIKit

enum ProfileAvatar: String, CaseIterable, Identifiable {
    case person = "person.fill"
    case mountain = "mountain.2.fill"
    case moon = "moon.stars.fill"
    case bolt = "bolt.fill"

    static let storageKey = "strap.profile.avatar.v1"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .person: "Person"
        case .mountain: "Mountain"
        case .moon: "Moon"
        case .bolt: "Bolt"
        }
    }
}

struct ProfileAvatarView: View {
    @AppStorage(ProfileAvatar.storageKey) private var avatar: ProfileAvatar = .person
    @AppStorage(ProfileView.nameKey) private var displayName = ""
    let size: CGFloat
    var avatarOverride: ProfileAvatar? = nil
    var nameOverride: String? = nil

    var body: some View {
        let selectedAvatar = avatarOverride ?? avatar
        let initials = (nameOverride ?? displayName).split(whereSeparator: \.isWhitespace).prefix(2)
            .compactMap(\.first).map(String.init).joined().uppercased()
        Group {
            if selectedAvatar == .person, !initials.isEmpty {
                Text(initials).font(StrapTypography.body(size * 0.40, weight: .bold))
            } else {
                Image(systemName: selectedAvatar.rawValue)
                    .font(.system(size: size * 0.45, weight: .semibold))
            }
        }
        .foregroundStyle(Color.appBG)
        .frame(width: size, height: size)
        .background(
            LinearGradient(colors: [Color(hex: 0x83D9CE), Color(hex: 0x54AEC8)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: Circle()
        )
        .accessibilityHidden(true)
    }
}

private struct ProfileEditor: View {
    @AppStorage(ProfileView.nameKey) private var displayName = ""
    @AppStorage(ProfileAvatar.storageKey) private var avatar: ProfileAvatar = .person
    @State private var hasLoadedDraft = false
    @State private var firstName = ""
    @State private var lastName = ""
    @State private var draftAvatar: ProfileAvatar = .person
    @Environment(\.dismiss) private var dismiss

    private var combinedName: String {
        [firstName.trimmingCharacters(in: .whitespacesAndNewlines),
         lastName.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: " ")
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    ProfileAvatarView(size: 104, avatarOverride: draftAvatar, nameOverride: combinedName)
                    Text(combinedName.isEmpty ? "Your profile" : combinedName)
                        .font(StrapTypography.body(27, weight: .bold))
                        .foregroundStyle(Color.appFG)
                    Menu {
                        ForEach(ProfileAvatar.allCases) { option in
                            Button {
                                draftAvatar = option
                            } label: {
                                Label(option.title, systemImage: option.rawValue)
                            }
                            .accessibilityIdentifier("profile.avatar.\(option.rawValue)")
                        }
                    } label: {
                        Label("Change avatar", systemImage: "pencil.circle")
                            .font(StrapTypography.body(13, weight: .semibold))
                            .foregroundStyle(Color.appAccent)
                    }
                    .accessibilityIdentifier("profile.draftAvatar")
                    .accessibilityValue(draftAvatar.title)
                }
                profileField("FIRST NAME", text: $firstName, contentType: .givenName)
                profileField("LAST NAME", text: $lastName, contentType: .familyName)
                Panel {
                    SectionTitle("HEALTH PROFILE")
                    Text("Birthday, sex, height and weight are managed in Health & Activity Settings so your existing measurements stay consistent.")
                        .font(StrapTypography.body(12))
                        .foregroundStyle(Color.appMuted)
                    NavigationLink {
                        SettingsView()
                    } label: {
                        HStack {
                            Text("Edit birthday, gender, height & weight")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(StrapTypography.body(13, weight: .semibold))
                        .foregroundStyle(Color.appAccent)
                    }
                    .buttonStyle(.plain)
                }
            }
            .foregroundStyle(Color.appFG)
        }
        .navigationTitle("EDIT PROFILE")
        .navigationBarTitleDisplayMode(.inline)
        // Keep Save outside the scrolling form and keyboard/tab-bar safe-area
        // competition. The navigation action stays reachable while typing.
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("SAVE") {
                    displayName = String(combinedName.prefix(60))
                    avatar = draftAvatar
                    dismiss()
                }
                .font(StrapTypography.body(15, weight: .bold))
                .disabled(combinedName.isEmpty)
                .accessibilityIdentifier("profile.save")
            }
        }
        .onAppear {
            guard !hasLoadedDraft else { return }
            let parts = displayName.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            firstName = parts.first.map(String.init) ?? ""
            lastName = parts.count > 1 ? String(parts[1]) : ""
            draftAvatar = avatar
            hasLoadedDraft = true
        }
    }

    private func profileField(_ label: String, text: Binding<String>,
                              contentType: UITextContentType) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label)
                .font(StrapTypography.body(11, weight: .bold))
                .tracking(1.2)
                .foregroundStyle(Color.appMuted)
            TextField(label, text: text)
                .textContentType(contentType)
                .font(StrapTypography.body(18, weight: .medium))
                .padding(16)
                .background(Color.appRaised, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.appLine, lineWidth: 1))
        }
    }
}

struct ProfileView: View {
    static let nameKey = "strap.profile.displayName.v1"
    @AppStorage(ProfileView.nameKey) private var displayName = ""
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var streak = AppOpenStreak.stored()
    @State private var period: Period = .all
    @State private var showAllActivities = false

    private enum Period: String, CaseIterable, Hashable {
        case month = "1M"
        case quarter = "3M"
        case all = "All time"

        var months: Int? {
            switch self {
            case .month: 1
            case .quarter: 3
            case .all: nil
            }
        }
    }

    private var rangeStart: Date? {
        period.months.flatMap { Calendar.current.date(byAdding: .month, value: -$0, to: Date()) }
    }

    private var activityGroups: [(name: String, count: Int, averageStrain: Double?)] {
        let start = rangeStart?.timeIntervalSince1970 ?? -.infinity
        let sessions = store.detectedBandActivities.filter { Double($0.startUnix) >= start }
        return Dictionary(grouping: sessions, by: \.kind).map { name, group in
            let scores = group.compactMap(\.strain).filter { $0.isFinite && (0...21).contains($0) }
            let average = scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
            return (name: name, count: group.count, averageStrain: average)
        }
            .sorted { $0.count == $1.count ? $0.name < $1.name : $0.count > $1.count }
    }

    var body: some View {
        Screen {
            VStack(alignment: .leading, spacing: 18) {
                header
                NavigationLink(value: Route.dayStreak) {
                    Panel {
                        HStack {
                            Label("Day Streak", systemImage: "flame.fill")
                            Spacer()
                            Text("\(streak.current) days")
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile.dayStreak")

                NavigationLink(value: Route.healthspan) {
                    Panel {
                        HStack {
                            Label("Healthspan", systemImage: "waveform.path.ecg")
                            Spacer()
                            Text(store.fitnessSnapshot.map { String(format: "%.0f yrs fitness age", $0.years) } ?? "Building your baseline")
                                .foregroundStyle(Color.appMuted)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }
                }
                .buttonStyle(.plain)

                Picker("History range", selection: $period) {
                    ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                highlights
                activitySummary
            }
            .foregroundStyle(Color.appFG)
        }
        .onAppear { streak = .stored() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            AppOpenDayTracker.recordOpen()
            streak = .stored()
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: Route.settings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProfileAvatarView(size: 82)
            HStack {
                Text(displayName.isEmpty ? "Your profile" : displayName)
                    .font(StrapTypography.body(27, weight: .bold))
                    .accessibilityIdentifier("profile.displayName")
                Spacer()
                NavigationLink(destination: ProfileEditor()) {
                    Label("Edit", systemImage: "pencil")
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("profile.edit")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Color(hex: 0x28494C), .appRaised], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: AppLayout.cardRadius)
        )
    }

    private var highlights: some View {
        let cutoff = rangeStart.map { JournalStore.dayKey(for: $0) }
        let days = store.band.days.filter { day in cutoff.map { day.dateKey >= $0 } ?? true }
        let sleep = days.compactMap(\.sleepPerformancePct).filter { $0.isFinite && (0...100).contains($0) }.max()
        let strain = days.compactMap(\.strain).filter { $0.isFinite && (0...21).contains($0) }.max()
        let rhr = days.compactMap(\.restingHR).filter { $0.isFinite && $0 > 0 }
        let hrv = days.compactMap(\.lnRMSSD).map { exp($0) }.filter { $0.isFinite && $0 > 0 }
        let longest = days.compactMap(\.reliableSleepHours).filter { $0.isFinite && $0 > 0 }.max()

        return Panel {
            SectionTitle("Data Highlights")
            HStack {
                highlight("Best sleep", value: sleep, scale: 100, color: .appSleep, suffix: "%")
                highlight("Max strain", value: strain, scale: 21, color: .appAccent, suffix: "")
            }
            .padding(.vertical, 10)
            stat("Lowest resting heart rate", value: formatted(rhr.min(), unit: "bpm"))
            stat("Highest resting heart rate", value: formatted(rhr.max(), unit: "bpm"))
            stat("Lowest HRV", value: formatted(hrv.min(), unit: "ms"))
            stat("Highest HRV", value: formatted(hrv.max(), unit: "ms"))
            stat("Longest sleep", value: longest.map(CoachFormat.duration) ?? "—")
        }
    }

    private func highlight(_ title: String, value: Double?, scale: Double, color: Color, suffix: String) -> some View {
        VStack {
            RingView(progress: value.map { $0 / scale }, color: color, size: 60,
                     centerText: value.map { scale == 21 ? String(format: "%.1f", $0) : String(format: "%.0f", $0) + suffix } ?? "—",
                     centerFont: 17)
            Text(title).font(StrapTypography.body(12, weight: .medium))
        }
        .frame(maxWidth: .infinity)
    }

    private func formatted(_ value: Double?, unit: String) -> String {
        value.map { String(format: "%.0f", $0) + " " + unit } ?? "—"
    }

    private func stat(_ title: String, value: String) -> some View {
        VStack(spacing: 8) {
            Divider()
            HStack {
                Text(title)
                Spacer()
                Text(value).font(StrapTypography.metric(15, weight: .bold))
            }
            .padding(.vertical, 3)
        }
    }

    private var activitySummary: some View {
        let groups = activityGroups
        return Panel {
            SectionTitle("Activity Summary")
            Text(groups.isEmpty ? "No band-detected activities in this range." : "\(groups.reduce(0) { $0 + $1.count }) band-detected activities")
                .foregroundStyle(Color.appMuted)
            ForEach(groups.indices.prefix(showAllActivities ? groups.count : 3), id: \.self) { index in
                let group = groups[index]
                stat(group.name.capitalized, value: group.count.formatted())
                if let average = group.averageStrain {
                    Text("Average recorded strain \(average.formatted(.number.precision(.fractionLength(1))))")
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                }
                ProgressView(value: Double(group.count), total: Double(groups.first?.count ?? 1))
                    .tint(Color.appAccent)
            }
            if groups.count > 3 {
                Button(showAllActivities ? "Show fewer" : "Show all") { showAllActivities.toggle() }
                    .padding(.top, 8)
            }
        }
    }
}
