import Foundation

/// Catalog-only runs. A timed photo with no eligible GPS breaks continuity; unordered photos do not establish it.
enum RepeatedCameraFixIndex {
    typealias Fact = LibrarySession.PhotoSimilarityFacts
    typealias Run = PhotoMetadataSuggestion.RepeatedFix
    private struct Stream: Hashable { let source: UUID; let folder, model: String }

    static func hasOriginalFix(_ fact: Fact) -> Bool {
        guard fact.time != nil, fact.timeBasis == .embedded, fact.locationBasis == .embedded,
              let location = fact.coordinate, location.latitude == fact.metadata.latitude,
              location.longitude == fact.metadata.longitude, fact.metadata.hasValidHorizontalError,
              let model = fact.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return false }
        return (fact.metadata.horizontalPositioningErrorMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters
    }

    static func build(facts: [UUID: Fact], eligible: Set<UUID>, requested: Set<UUID>) throws -> [UUID: Run] {
        guard !requested.isEmpty else { return [:] }
        func stream(_ fact: Fact) -> Stream? {
            guard fact.time != nil, let model = fact.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
            return Stream(source: fact.catalogSourceID, folder: fact.catalogFolder, model: model)
        }
        let streams = Set(requested.compactMap { facts[$0].flatMap(stream) })
        var groups = [Stream: [Fact]](), result = [UUID: Run]()
        for fact in facts.values {
            if let key = stream(fact), streams.contains(key) { groups[key, default: []].append(fact) }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        for group in groups.values {
            try Task.checkCancellation()
            let instants = Dictionary(grouping: group, by: { $0.time! })
            var run = [Fact]()
            func finish() throws {
                defer { run.removeAll(keepingCapacity: true) }
                guard run.count >= 3, let first = run.first, let last = run.last,
                      last.time!.timeIntervalSince(first.time!) >= 600 else { return }
                let ids = run.map(\.photoID).filter(requested.contains)
                guard !ids.isEmpty else { return }
                let summary = Run(count: run.count, first: first.metadataReference, last: last.metadataReference,
                    recordDigest: FileDigest.sha256(try encoder.encode(run.map(\.metadataReference))))
                for id in ids { result[id] = summary }
            }
            for stamp in instants.keys.sorted() {
                let tied = instants[stamp]!
                guard let location = tied[0].coordinate,
                      tied.allSatisfy({ eligible.contains($0.photoID) && $0.coordinate == location }) else {
                    try finish(); continue
                }
                if let last = run.last, last.coordinate != location || stamp.timeIntervalSince(last.time!) > 1800 {
                    try finish()
                }
                run += tied.sorted { $0.photoID.uuidString < $1.photoID.uuidString }
            }
            try finish()
        }
        return result
    }
}
