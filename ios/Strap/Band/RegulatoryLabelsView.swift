import SwiftUI

/// A regulatory reference is not a verified physical label. Reuse the existing
/// explicit appearance resolver, but decline to select a family if current
/// evidence is missing or recognised identity evidence contradicts it.
enum RegulatoryLabelsPresentation {
    static let manufacturerURL = URL(string: "https://www.whoop.com/us/en/product-compliance/")

    static func family(isConnected: Bool, authenticated: Bool, currentModel: String?,
                       hello: Gen5HelloInfo?, serial: String?, hardware: String?,
                       model: String?) -> DeviceBandAppearance {
        // BandLink clears currentBandModel on link reset; cached DIS names and
        // a retained HELLO must not alone select regulatory information.
        guard isConnected, authenticated, let serial, !serial.isEmpty else { return .unknown }
        let current = DeviceBandAppearance.resolve(hello: nil, serial: nil,
                                                  hardware: nil, model: currentModel)
        guard current != .unknown else { return .unknown }

        if let hello {
            guard hello.serial == serial else { return .unknown }
            let reported = DeviceBandAppearance.resolve(hello: hello, serial: serial,
                                                       hardware: nil, model: nil)
            guard reported == .unknown || reported == current else { return .unknown }
        }

        // Consult only the exact identities already supported by the resolver.
        // Unknown auxiliary values do not identify an alternative family.
        let reportedHardware = DeviceBandAppearance.resolve(hello: nil, serial: nil,
                                                           hardware: hardware, model: nil)
        let reportedModel = DeviceBandAppearance.resolve(hello: nil, serial: nil,
                                                        hardware: nil, model: model)
        guard [reportedHardware, reportedModel].allSatisfy({ $0 == .unknown || $0 == current })
        else { return .unknown }
        return current
    }

    static func title(for family: DeviceBandAppearance) -> String {
        switch family {
        case .mg: return "MG REGULATORY LABELS"
        case .five: return "5.0 REGULATORY LABELS"
        case .unknown: return "REGULATORY LABELS"
        }
    }

    static func familyText(for family: DeviceBandAppearance) -> String {
        family.title ?? "Unavailable"
    }

    /// Neither a BLE model-family string nor a charger attachment event
    /// establishes the identity on a physical regulatory marking.
    static let markingText = "Exact regulatory identifiers and regional certifications are not verified by STRAP. Check the markings on the band and its own charger, and the manufacturer's regulatory information."
}

struct RegulatoryLabelsView: View {
    @EnvironmentObject private var store: AppStore

    private var family: DeviceBandAppearance {
        let band = store.band
        return RegulatoryLabelsPresentation.family(
            isConnected: band.isConnected,
            authenticated: band.hrBondConfirmed,
            currentModel: band.currentBandModel,
            hello: band.hrBondConfirmed ? band.gen5HelloInfo : nil,
            serial: band.serialNumber,
            hardware: band.hardwareRevision,
            model: band.modelNumber
        )
    }

    var body: some View {
        Screen {
            VStack(spacing: 16) {
                Panel {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(RegulatoryLabelsPresentation.title(for: family))
                            .font(StrapTypography.body(14, weight: .bold))
                            .foregroundStyle(Color.appFG)
                            .accessibilityIdentifier("regulatory.familyTitle")

                        Text("Manufacturer regulatory reference")
                            .font(StrapTypography.body(11))
                            .foregroundStyle(Color.appMuted)
                    }
                }

                Panel {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("REPORTED DEVICE FAMILY")
                            .font(StrapTypography.metric(10, weight: .bold))
                            .foregroundStyle(Color.appMuted)

                        Text(RegulatoryLabelsPresentation.familyText(for: family))
                            .font(StrapTypography.body(12, weight: .medium))
                            .foregroundStyle(Color.appFG)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("regulatory.reportedFamily")
                    }
                }

                Panel {
                    SectionTitle("REGULATORY INFORMATION")
                    Text(RegulatoryLabelsPresentation.markingText)
                        .font(StrapTypography.body(11))
                        .foregroundStyle(Color.appMuted)
                        .fixedSize(horizontal: false, vertical: true)
                    if let url = RegulatoryLabelsPresentation.manufacturerURL {
                        Link("Manufacturer regulatory information", destination: url)
                            .font(StrapTypography.body(12, weight: .medium))
                            .accessibilityIdentifier("regulatory.manufacturerReference")
                    }
                }
            }
            .padding(.top, 4)
        }
        .navigationTitle("Regulatory Labels")
        .navigationBarTitleDisplayMode(.inline)
    }
}
