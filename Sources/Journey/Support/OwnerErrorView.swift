import JourneyCore
import SwiftUI

/// An error shown in place, in Korean: what happened and what to do next, with the untranslated
/// technical text behind "기술 정보 보기".
struct OwnerErrorView: View {
    let text: OwnerErrorText

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(text.alertText, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            if let technical = text.technical, !technical.isEmpty {
                DisclosureGroup("기술 정보 보기") {
                    Text(technical).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
