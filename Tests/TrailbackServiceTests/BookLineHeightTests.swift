import Foundation
import Testing
@testable import JourneyCore

#if !canImport(CoreText)
/// The portable book layout's frame heights against what CoreText gave on the Mac for the bundled Pretendard (a sample of the
/// 660-row table measured over sizes 8 to 30, spacings 0 to 8 and 1 to 6 lines).
struct BookLineHeightTests {
    private static var fontURL: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources/Fonts/PDF/Pretendard-Regular.ttf")
    }

    @Test func framesAreAsHighAsCoreTextMadeThem() throws {
        let font = try TrueTypeFont(url: Self.fontURL)
        // size, spacing: heights of 1, 2, 3, 4 and 6 lines
        let table: [(CGFloat, CGFloat, [CGFloat])] = [
            (8, 4, [10, 24, 38, 52, 80]), (9, 0, [12, 23, 34, 45, 67]), (9, 4, [12, 27, 42, 57, 87]), (9, 8, [12, 31, 50, 69, 107]),
            (10, 2, [13, 27, 41, 55, 83]), (11, 5, [13, 31, 49, 67, 103]), (12, 0, [14, 28, 42, 56, 84]), (12, 6, [14, 34, 54, 74, 114]),
            (13, 5, [16, 36, 56, 76, 116]), (14, 4, [17, 37, 57, 77, 117]), (18, 2, [22, 45, 68, 91, 137]), (24, 8, [29, 66, 103, 140, 214]),
            (30, 8, [37, 81, 125, 169, 257]),
        ]
        for (size, spacing, heights) in table {
            let style = BookTextStyle(size: size, strong: false, spacing: spacing)
            let made = [1, 2, 3, 4, 6].map { BookTextLayout.height(lines: $0, font: font, style: style) }
            #expect(made == heights, "size \(size) spacing \(spacing)")
        }
    }
}
#endif
