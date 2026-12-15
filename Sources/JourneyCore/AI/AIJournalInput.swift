import Foundation

public struct AIJournalInput: Sendable {
    public let context: AIJournalContext
    public let fingerprint: String
    init(context: AIJournalContext) throws {
        let data = try context.canonicalData()
        guard data.count <= 6000 else { throw AIJournalError.invalidScope(String(localized: "선택한 내용이 한 번에 읽기에 큽니다. 질문이나 선택한 근거를 줄여주세요.")) }
        self.context = context; fingerprint = AIContentDigest.sha256(data)
    }
}
