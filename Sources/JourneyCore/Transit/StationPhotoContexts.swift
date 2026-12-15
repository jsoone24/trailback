import Foundation

extension PhotoRailDiscovery {
    /// Analysis splits the same short photo sequence at movement boundaries.
    /// Merge only the explicitly matched photo IDs, never photos between them.
    public var stationPhotoContexts: [RecallPhotoEpisodeContext] {
        struct Station: Hashable { let digest, id: String }
        let groups = Dictionary(grouping: stationVicinities) { Station(digest: $0.id.digest, id: $0.stationID) }
        var result = [RecallPhotoEpisodeContext]()
        for records in groups.values {
            var first: RecallPhotoEpisodeContext?, end = Date.distantPast, members = Set<UUID>()
            func flush() {
                guard let first else { return }
                result.append(.init(id: first.id, sourceID: first.sourceID, reviewID: nil, basis: .stationVicinity,
                    title: first.title, start: first.start, end: end, coordinate: first.coordinate, radiusMeters: 300,
                    mode: .unknown, sourcePath: first.sourcePath, memberPhotoIDs: members))
            }
            for record in records.map(\.context).sorted(by: { ($0.start,$0.end,$0.id.uuidString) < ($1.start,$1.end,$1.id.uuidString) }) {
                if let head = first, record.start.timeIntervalSince(end) > 300 || record.end.timeIntervalSince(head.start) > 1800 || head.sourceID != record.sourceID {
                    flush(); first = nil; members.removeAll(); end = .distantPast
                }
                if first == nil { first = record }
                end = max(end, record.end)
                if let ids = record.memberPhotoIDs { members.formUnion(ids) }
            }
            flush()
        }
        return result.sorted { ($0.start,$0.id.uuidString) < ($1.start,$1.id.uuidString) }
    }
}
