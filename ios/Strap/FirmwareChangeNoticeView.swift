import SwiftUI

/// Shows the persisted firmware change notice for the saved band. It consumes
/// `BandLink.firmwareChangeNotice` through `FirmwareChangeNoticeStore`; the band
/// link itself is unchanged. Renders nothing when there is no notice.
struct FirmwareChangeNoticeView: View {
    @ObservedObject private var notices: FirmwareChangeNoticeStore

    init(notices: FirmwareChangeNoticeStore = .shared) {
        _notices = ObservedObject(wrappedValue: notices)
    }

    var body: some View {
        if let text = notices.displayedNotice {
            VStack(alignment: .leading, spacing: 4) {
                Text(text)
                    .font(StrapTypography.body(12, weight: .semibold))
                    .foregroundStyle(Color.appWarn)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("deviceSettings.firmwareChangeNotice")
                Button("Dismiss") { notices.acknowledge() }
                    .font(StrapTypography.body(12, weight: .semibold))
                    .foregroundStyle(Color.appMuted)
                    .frame(minHeight: 44, alignment: .leading)
                    .accessibilityIdentifier("deviceSettings.firmwareChangeNotice.dismiss")
            }
        }
    }
}
