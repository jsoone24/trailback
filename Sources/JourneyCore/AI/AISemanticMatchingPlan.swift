import Foundation

/// Concrete text-only manifests prepared before any request consent or inference.
public struct AISemanticMatchingPlan: Sendable {
    public struct Batch: Identifiable, Sendable {
        public var id: String { prepared.request.fingerprint }
        public let input: AISemanticTextInput
        public let prepared: AIPreparedSemanticTextRequest
    }
    public let batches: [Batch]
    public let excludedPhotoIDs: Set<UUID>

    public init(query: String, documents: [PhotoContentDocument], report: OllamaCapabilityReport, endpoint: URL) throws {
        try Task.checkCancellation()
        guard (1...10_000).contains(documents.count), Set(documents.map(\.photoID)).count == documents.count else { throw LocalSemanticError.invalidScope }
        // Validate the query/model/endpoint first so a provider failure cannot be mislabeled as a long description.
        _ = try OllamaSemanticTextBridge.prepare(input: AISemanticTextInput(query: query), report: report, endpoint: endpoint)
        func batch(_ photos: [PhotoContentDocument]) throws -> Batch {
            let input = try AISemanticTextInput(query: query, documents: photos)
            return try Batch(input: input, prepared: OllamaSemanticTextBridge.prepare(input: input, report: report, endpoint: endpoint))
        }
        var completed: [Batch] = [], pending: Batch?, photos: [PhotoContentDocument] = [], excluded = Set<UUID>()
        for document in documents.sorted(by: { $0.photoID.uuidString < $1.photoID.uuidString }) {
            try Task.checkCancellation()
            if photos.count == 8 { if let pending { completed.append(pending) }; pending = nil; photos = [] }
            do { pending = try batch(photos + [document]); photos.append(document) }
            catch LocalSemanticError.invalidText { excluded.insert(document.photoID) }
            catch LocalSemanticError.promptTooLarge {
                if let pending { completed.append(pending) }; pending = nil; photos = []
                do { pending = try batch([document]); photos = [document] }
                catch LocalSemanticError.promptTooLarge { excluded.insert(document.photoID) }
            }
        }
        if let pending { completed.append(pending) }
        self.batches = completed; self.excludedPhotoIDs = excluded
    }
}
