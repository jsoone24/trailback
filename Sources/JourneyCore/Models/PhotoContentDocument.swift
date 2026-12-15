import Foundation

/// A person's saved scene interpretation, never a confirmed visit or raw model claim.
public struct PhotoContentDocument: Identifiable, Equatable, Sendable {
    public var id: UUID { photoID }
    public let photoID: UUID
    public let jobID: UUID
    public let resultID: UUID
    public let reviewID: UUID
    public let originalSHA256: String
    public let text: String
    public let model: String
    public let reviewedAt: Date

    public func matches(_ query: String) -> Bool {
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.localizedStandardContains(query)
    }

    public func excerpt(matching query: String) -> String {
        let match = text.localizedStandardRange(of: query)
        let start = match.map { text.index($0.lowerBound, offsetBy: -32, limitedBy: text.startIndex) ?? text.startIndex } ?? text.startIndex
        let end = text.index(start, offsetBy: 160, limitedBy: text.endIndex) ?? text.endIndex
        let quote = String(text[start..<end]).replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        return (start == text.startIndex ? "" : "…") + quote + (end == text.endIndex ? "" : "…")
    }
}
