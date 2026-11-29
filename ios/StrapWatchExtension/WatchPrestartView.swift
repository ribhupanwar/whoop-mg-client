import SwiftUI
import MapKit

struct WatchPrestartView: View {
    @EnvironmentObject private var manager: WatchWorkoutManager
    @State private var showPicker = false
    @State private var search = ""
    @State private var activityCategory: ActivityPickerCategory = .all
    @State private var selectedActivity: ActivityKind = .run
    @State private var showStrain = false
    @State private var trackRoute = true
    @State private var mapPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var workoutClock = Date()
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    
    private var canRecordGPS: Bool {
        selectedActivity.supportsGPS
    }
    
    private var dayStrain: Double? {
        // In watchOS, we'll get this from shared App Group or HealthKit
        // For now, return nil - will be implemented with shared storage
        nil
    }
    
    private func liveBPM(at date: Date) -> Int? {
        manager.heartRate
    }
    
    var body: some View {
        GeometryReader { geometry in
            let compact = geometry.size.height < 200
            let circleSize = min(geometry.size.width * 0.6, compact ? 120.0 : 160.0)
            let accent = Color(red: 0.035, green: 0.60, blue: 0.93)
            
            ZStack(alignment: .top) {
                // Background map
                Map(position: $mapPosition) { UserAnnotation() }
                    .mapStyle(.standard(elevation: .flat, emphasis: .automatic))
                    .ignoresSafeArea()
                    .accessibilityIdentifier("watch.running.prestartMap")
                
                VStack(spacing: 0) {
                    // Top bar with activity picker
                    HStack(spacing: 8) {
                        Button { showPicker = false } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 18, weight: .medium))
                                .frame(width: 36, height: 36)
                        }
                        .accessibilityIdentifier("watch.running.closePicker")
                        
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showPicker.toggle() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: selectedActivity.icon)
                                    .font(.system(size: 20, weight: .medium))
                                Text(selectedActivity.label.uppercased())
                                    .font(.system(size: 12, weight: .bold))
                                    .tracking(1.2)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: showPicker ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 14, weight: .bold))
                            }
                        }
                        .accessibilityIdentifier("watch.running.activityPicker")
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 52)
                    .background(Color.black.opacity(0.86))
                    
                    if showPicker {
                        prestartActivityPicker
                    } else {
                        ZStack {
                            // GPS toggle
                            VStack {
                                HStack {
                                    Spacer()
                                    Toggle("GPS", isOn: $trackRoute)
                                        .font(.system(size: 11, weight: .semibold))
                                        .toggleStyle(WatchTransparentToggleStyle())
                                        .fixedSize()
                                        .disabled(!canRecordGPS)
                                        .accessibilityIdentifier("watch.running.trackRouteToggle")
                                }
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                Spacer()
                            }
                            
                            // Status circle
                            Circle()
                                .fill(accent.opacity(0.19))
                                .frame(width: circleSize * 1.1, height: circleSize * 1.1)
                            Circle()
                                .fill(accent.opacity(0.91))
                                .frame(width: circleSize, height: circleSize)
                                .overlay {
                                    VStack(spacing: 6) {
                                        Image(systemName: "heart.fill")
                                            .font(.system(size: 24))
                                            .foregroundStyle(.white)
                                        if let bpm = liveBPM(at: workoutClock), manager.heartRate != nil {
                                            Text("\(bpm)")
                                                .font(.system(size: compact ? 48 : 64, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .minimumScaleFactor(0.7)
                                                .lineLimit(1)
                                                .foregroundStyle(.white)
                                        } else {
                                            Text(manager.heartRate != nil ? "READY" : "HR WAITING")
                                                .font(.system(size: compact ? 16 : 20, weight: .bold))
                                                .foregroundStyle(.white)
                                        }
                                        let battery = manager.batteryLevel
                                        if battery >= 0 {
                                            HStack(spacing: 2) {
                                                Image(systemName: batteryIcon(for: battery))
                                                    .font(.system(size: 11))
                                                Text("\(Int(battery * 100))%")
                                                    .font(.system(size: 11, weight: .medium))
                                            }
                                            .foregroundStyle(.black.opacity(0.67))
                                        }
                                    }
                                }
                                .accessibilityIdentifier("watch.running.prestartStatusCircle")
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        
                        // Bottom controls
                        VStack(spacing: 0) {
                            HStack(spacing: 8) {
                                Button { showStrain = true } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "circle.dotted")
                                            .foregroundStyle(Color(red: 0.035, green: 0.60, blue: 0.93))
                                        Text(dayStrain.map { String(format: "%.1f", $0) } ?? "—")
                                            .font(.system(size: 16, weight: .bold))
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                Text("STRAIN TARGET")
                                    .font(.system(size: 10, weight: .bold))
                                    .tracking(1.0)
                                Toggle("STRAIN TARGET", isOn: .constant(false))
                                    .labelsHidden()
                                    .toggleStyle(WatchTransparentToggleStyle())
                                    .accessibilityIdentifier("watch.running.strainTargetToggle")
                            }
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            
                            Button {
                                // Pass profile data for accurate calorie/HR/strain calculations
                                // In watchOS, we'd get this from HealthKit or shared storage
                                manager.start(activity: selectedActivity, trackRoute: trackRoute && canRecordGPS)
                            } label: {
                                Text("START")
                                    .font(.system(size: 14, weight: .bold))
                                    .tracking(1.2)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 48)
                                    .foregroundStyle(.white)
                                    .background(Color(red: 0.035, green: 0.60, blue: 0.93), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .padding(.horizontal, 40)
                            .padding(.top, 24)
                            .padding(.bottom, 16)
                            .accessibilityIdentifier("watch.running.startActivity")
                        }
                        .padding(.top, 6)
                        .padding(.bottom, 20)
                        .background(Color(red: 0.965, green: 0.965, blue: 0.965), in: UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14))
                        .foregroundStyle(.black)
                    }
                }
            }
            .sheet(isPresented: $showStrain) { strainTargetSheet }
            .onReceive(ticker) { date in
                workoutClock = date
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
    
    private var prestartActivityPicker: some View {
        ZStack {
            Color.black.opacity(0.94)
            if showPicker {
                ZStack {
                    Map(position: $mapPosition) { UserAnnotation() }
                        .allowsHitTesting(false)
                    Color.black.opacity(0.88)
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16))
                            TextField("Search", text: $search)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.system(size: 15))
                                .accessibilityIdentifier("watch.running.activityPicker.search")
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(Color(white: 0.67), in: Capsule())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        
                        HStack(spacing: 0) {
                            ForEach(ActivityPickerCategory.allCases) { category in
                                Button {
                                    activityCategory = category
                                } label: {
                                    VStack(spacing: 4) {
                                        Text(category.rawValue)
                                            .font(.system(size: 9, weight: .bold))
                                            .tracking(1.0)
                                        Rectangle()
                                            .fill(activityCategory == category ? Color.white : Color.clear)
                                            .frame(height: 2)
                                    }
                                    .foregroundStyle(activityCategory == category ? Color.white : Color.gray)
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("watch.running.activityPicker.category." + category.rawValue)
                                .accessibilityAddTraits(activityCategory == category ? .isSelected : [])
                            }
                        }
                        .padding(.top, 4)
                        
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                let matching = ActivityKind.allCases.filter { activity in
                                    (search.isEmpty || activity.label.localizedCaseInsensitiveContains(search))
                                    && activityCategory.includes(activity)
                                }
                                if matching.isEmpty {
                                    Text("No matching activities")
                                        .foregroundStyle(.gray)
                                        .padding(16)
                                        .accessibilityIdentifier("watch.running.activityPicker.empty")
                                }
                                if activityCategory == .all && search.isEmpty,
                                   matching.contains(where: { $0 == selectedActivity }) {
                                    Text("MOST RECENT")
                                        .font(.system(size: 8, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(.gray)
                                        .padding(.horizontal, 16)
                                        .padding(.top, 12)
                                    activityPickerRow(selectedActivity)
                                        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 4))
                                        .padding(.horizontal, 8)
                                    Text("ALL A–Z")
                                        .font(.system(size: 8, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(.gray)
                                        .padding(.horizontal, 16)
                                        .padding(.top, 12)
                                }
                                if activityCategory == .recovery && search.isEmpty {
                                    Text("RECOVERY ACTIVITIES")
                                        .font(.system(size: 8, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(.gray)
                                        .padding(.horizontal, 16)
                                        .padding(.vertical, 12)
                                    Text("OTHER ACTIVITIES")
                                        .font(.system(size: 8, weight: .bold))
                                        .tracking(1.2)
                                        .foregroundStyle(.gray)
                                        .padding(.horizontal, 16)
                                        .padding(.top, 6)
                                }
                                ForEach(matching.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }) { activity in
                                    activityPickerRow(activity)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .frame(maxHeight: .infinity)
                .background(Color.black)
                .foregroundStyle(.white)
                .accessibilityIdentifier("watch.running.activityPicker.overlay")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    
    private func activityPickerRow(_ activity: ActivityKind) -> some View {
        Button {
            selectedActivity = activity
            if !canRecordGPS { trackRoute = false }
            withAnimation(.easeInOut(duration: 0.2)) { showPicker = false }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: activity.icon)
                    .font(.system(size: 20))
                    .frame(width: 36, height: 36)
                Text(activity.label.uppercased())
                    .font(.system(size: 12, weight: .bold))
                    .tracking(0.8)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 52)
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch.running.activityPicker.item." + activity.rawValue)
    }
    
    private var strainTargetSheet: some View {
        VStack(spacing: 16) {
            Capsule()
                .fill(Color.secondary.opacity(0.3))
                .frame(width: 36, height: 4)
                .padding(.top, 8)
            
            VStack(spacing: 12) {
                Text("STRAIN TARGET")
                    .font(.system(size: 12, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                
                ZStack {
                    Circle()
                        .stroke(Color.secondary.opacity(0.2), lineWidth: 12)
                        .frame(width: 140, height: 140)
                    VStack(spacing: 2) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)
                        Text("UNAVAILABLE")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("Requires validated formula")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                }
                
                VStack(spacing: 8) {
                    WatchMetricCard(label: "DAY STRAIN", value: dayStrain.map { String(format: "%.1f", $0) } ?? "—")
                    WatchMetricCard(label: "RECOVERY", value: "—")
                }
                
                Text("Recovery-based activity strain target is unavailable. No validated formula connects recovery to activity strain.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                
                Button("Done") { showStrain = false }
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color(red: 0.04, green: 0.60, blue: 0.94))
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
                    .padding(.horizontal, 32)
            }
            .padding(.horizontal, 16)
        }
        .presentationDetents([.medium, .large])
    }
    
    private func batteryIcon(for level: Float) -> String {
        switch level {
        case 0..<0.2: return "battery.0"
        case 0.2..<0.5: return "battery.25"
        case 0.5..<0.8: return "battery.50"
        case 0.8..<0.95: return "battery.75"
        default: return "battery.100"
        }
    }
}

struct WatchTransparentToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 6) {
                configuration.label
                Capsule()
                    .fill(configuration.isOn ? Color.black.opacity(0.08) : Color.white.opacity(0.18))
                    .overlay {
                        Capsule().strokeBorder(Color.gray.opacity(0.20), lineWidth: 0.7)
                    }
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? Color.black : Color.white)
                            .frame(width: 24, height: 24)
                            .padding(2)
                    }
                    .frame(width: 48, height: 28)
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct WatchMetricCard: View {
    let label: String
    let value: String
    
    var body: some View {
        VStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.5)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.primary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}