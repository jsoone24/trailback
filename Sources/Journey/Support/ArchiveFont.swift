import SwiftUI
import JourneyCore
import CoreText
import OSLog

/// App-owned typography. System panels and menus retain macOS accessibility behavior.
enum ArchiveFont {
    static let body = Font.custom("Pretendard-Regular", size: 13, relativeTo: .body)
    static let callout = Font.custom("Pretendard-Regular", size: 12, relativeTo: .callout)
    static let caption = Font.custom("Pretendard-Regular", size: 11, relativeTo: .caption)
    static let footnote = Font.custom("Pretendard-Regular", size: 10, relativeTo: .footnote)
    static let headline = Font.custom("Pretendard-SemiBold", size: 13, relativeTo: .headline)
    static let title = Font.custom("Pretendard-Bold", size: 28, relativeTo: .largeTitle)
    static let title2 = Font.custom("Pretendard-SemiBold", size: 22, relativeTo: .title2)
    static let title3 = Font.custom("Pretendard-Medium", size: 15, relativeTo: .title3)

    static let names = ["Pretendard-Regular", "Pretendard-Medium", "Pretendard-SemiBold", "Pretendard-Bold"]

    static func registerBundledFonts() {
        let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "typography")
        for name in names {
            guard let url = Bundle.module.url(forResource: name, withExtension: "otf", subdirectory: "Fonts") else {
                logger.error("Missing bundled font: \(name, privacy: .public)")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                let issue = error?.takeRetainedValue()
                // An installed copy of the same face is already usable in this process.
                if issue.map({ CFErrorGetCode($0) }) != CTFontManagerError.alreadyRegistered.rawValue {
                    logger.error("Could not register font: \(name, privacy: .public)")
                }
            }
        }
        let resolved = names.allSatisfy { NSFont(name: $0, size: 13)?.fontName == $0 }
        logger.info("Pretendard faces resolved: \(resolved)")
    }
}
