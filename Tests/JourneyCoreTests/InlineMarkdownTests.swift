import Foundation
import Testing
@testable import JourneyCore

/// InlineMarkdown stands in for `AttributedString(markdown:)` off the Mac.
/// On the Mac every sample is held against Apple's reading.
struct InlineMarkdownTests {
    struct Piece: Equatable, CustomStringConvertible {
        let text: String
        let style: Int
        let link: String?
        var description: String { "\(text.debugDescription)[\(style)]\(link.map { "->" + $0 } ?? "")" }
    }

    static let samples: [String] = [
        "plain text", "**굵게**\n[표](journey-attachment:A1B2.pdf) [웹](https://example.com)",
        "사진 ![a](journey-attachment:X.png) 끝", "[깨진 링크(", "*기울임* _밑줄 기울임_ __굵게__",
        "***둘 다*** 그리고 **굵게 *안쪽* 기울임**", "snake_case_name 과 2*3*4", "`코드 **아님**` 뒤",
        "``a ` b``", "` `", "~~취소~~ 와 ~하나~", "~~~셋~~~", "\\*별표\\* \\_ \\\\ \\[x]", "a\\\nb",
        "&amp; &lt;b&gt; &#44032; &#xAC00; &copy; &nosuch;", "<https://example.com/a?b=c> <me@example.com>",
        "<not a link> < b >", "[제목](<url with space> \"title\") [t](u 'x') [t](u (y))",
        "[a](b(c)d) [a](b)c) [a]()", "[링크 *강조*](https://e.com/한글 경로)", "[outer [inner](a)](b)",
        "*[foo*](url)", "**a *b** c*", "*a **b* c**", "foo**bar**baz", "foo*bar*", "_foo_bar_",
        "*  not*", "** not**", "line one\nline two\n\n  indented", "#해시 아님", "1. 목록 아님 줄 안",
        "<b>html</b> 그대로", "https://bare.example 링크", "![이미지 [안] 글](a.png)", "[![img](i.png)](l)",
        "**", "*", "_", "~", "a ** b", "\t탭\t", "😀 *이모지* 👍", "**한글**조사", "*(괄호)*다",
        "www.example.com/path?x=1. 다음", "(https://example.com/a_(b)) 끝", "메일 me.you+tag@example.co.kr, 끝",
        "https://example.com/&amp; x", "xhttps://no.example", "*https://em.example*", "https://a_b.example.com",
        "*a **b** c*", "***a* b**", "*a *b* c*", "**a **b** c**", "_a __b__ c_",
    ]

    static func ours(_ text: String) -> [Piece] {
        InlineMarkdown.runs(text).map { Piece(text: $0.text, style: $0.style.rawValue, link: $0.link.flatMap { URL(string: $0)?.absoluteString }) }
    }

    @Test func readsTheCommonCases() {
        #expect(Self.ours("**굵게** 와 *기울임*") == [
            Piece(text: "굵게", style: InlineMarkdown.Style.stronglyEmphasized.rawValue, link: nil),
            Piece(text: " 와 ", style: 0, link: nil),
            Piece(text: "기울임", style: InlineMarkdown.Style.emphasized.rawValue, link: nil)])
        #expect(Self.ours("[웹](https://example.com) `x`") == [
            Piece(text: "웹", style: 0, link: "https://example.com"), Piece(text: " ", style: 0, link: nil),
            Piece(text: "x", style: InlineMarkdown.Style.code.rawValue, link: nil)])
        #expect(Self.ours("[깨진 링크(") == [Piece(text: "[깨진 링크(", style: 0, link: nil)])
        #expect(Self.ours("snake_case_name") == [Piece(text: "snake_case_name", style: 0, link: nil)])
        #expect(Self.ours("a\nb") == [Piece(text: "a\nb", style: 0, link: nil)])
    }

    #if canImport(Darwin)
    static func apple(_ text: String) -> [Piece] {
        let attributed = JournalMarkdown.inline(text)
        let mask: InlinePresentationIntent = [.emphasized, .stronglyEmphasized, .code, .strikethrough]
        var pieces: [Piece] = []
        for run in attributed.runs {
            let intent = (run.inlinePresentationIntent ?? []).intersection(mask)
            var style = InlineMarkdown.Style()
            if intent.contains(.emphasized) { style.insert(.emphasized) }
            if intent.contains(.stronglyEmphasized) { style.insert(.stronglyEmphasized) }
            if intent.contains(.code) { style.insert(.code) }
            if intent.contains(.strikethrough) { style.insert(.strikethrough) }
            let piece = Piece(text: String(attributed[run.range].characters), style: style.rawValue, link: run.link?.absoluteString)
            if let last = pieces.last, last.style == piece.style, last.link == piece.link {
                pieces[pieces.count - 1] = Piece(text: last.text + piece.text, style: last.style, link: last.link)
            } else {
                pieces.append(piece)
            }
        }
        return pieces
    }

    @Test(arguments: samples)
    func readsLikeApple(sample: String) {
        #expect(Self.ours(sample) == Self.apple(sample), "\(sample.debugDescription)")
    }
    #endif
}
