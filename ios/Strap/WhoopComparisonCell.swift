import SwiftUI

struct WhoopComparisonCell: View {
    let label: String
    let reference: Double?
    let local: Double?
    let unit: String

    var body: some View {
        VStack(spacing: 2) {
            if let reference, reference.isFinite {
                Text(label + " · WHOOP " + String(format: "%.1f", reference))
                    .font(StrapTypography.body(10, weight: .medium))
                if let local, local.isFinite {
                    Text(String(format: "STRAP difference %+.1f", local - reference) + " " + unit)
                        .font(StrapTypography.body(9))
                } else {
                    Text("No aligned local value").font(StrapTypography.body(9))
                }
            } else {
                Text(label + " · WHOOP —").font(StrapTypography.body(9))
            }
        }
        .foregroundStyle(Color.appMuted)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
