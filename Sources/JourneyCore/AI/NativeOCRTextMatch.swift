import Foundation

/// Agreement between recognizers is support for review, not truth or calibrated confidence.
public struct NativeOCRTextMatch: Identifiable, Equatable, Sendable {
    public var id: String { text }
    public let text: String
    public let matchingObservationOrders: [Int]

    public static func compare(_ modelTexts: [String], with observations: [NativeOCRObservation]) -> [Self] {
        let ordered = observations.sorted { $0.order < $1.order }
        return modelTexts.map { value in
            let target = normalized(value)
            guard !target.isEmpty else { return Self(text: value, matchingObservationOrders: []) }
            if let direct = ordered.first(where: { containsWords(normalized($0.text), target) }) {
                return Self(text: value, matchingObservationOrders: [direct.order])
            }
            for length in 2...3 where ordered.count >= length {
                for start in 0...(ordered.count - length) {
                    let group = Array(ordered[start..<(start + length)])
                    guard zip(group, group.dropFirst()).allSatisfy({ $0.isAdjacent(to: $1) }) else { continue }
                    if containsWords(normalized(group.map(\.text).joined(separator: " ")), target) {
                        return Self(text: value, matchingObservationOrders: group.map(\.order))
                    }
                }
            }
            return Self(text: value, matchingObservationOrders: [])
        }
    }

    private static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    private static func containsWords(_ text: String, _ value: String) -> Bool {
        var remaining = text.startIndex..<text.endIndex
        while let range = text.range(of: value, range: remaining) {
            let before = range.lowerBound == text.startIndex ? nil : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? nil : text[range.upperBound]
            if !(before?.isLetter == true || before?.isNumber == true) && !(after?.isLetter == true || after?.isNumber == true) { return true }
            remaining = range.upperBound..<text.endIndex
        }
        return false
    }
}
