import Foundation

/// Photos between the same two nearby, located photos. The shared area is an
/// estimate; none of the targets provides location evidence for its siblings.
public struct PhotoPlaceReviewGroup: Identifiable, Sendable {
    public static let maximumCount = 12
    public let members: [PhotoMetadataSuggestion]
    public var id: String { members[0].id }
    public var references: [PhotoMetadataSuggestion.Reference] { members[0].references }
    public var radiusMeters: Double { members[0].radiusMeters ?? 250 }

    private init(members: [PhotoMetadataSuggestion]) { self.members = members }

    public static func form(from suggestions: [PhotoMetadataSuggestion]) -> [Self] {
        struct Key: Hashable {
            let revision: UUID
            let references: [UUID]
        }
        let eligible = suggestions.filter {
            $0.issue == .missingLocation && $0.target.coordinate == nil && $0.target.time != nil &&
                $0.similarityResultID == nil && $0.proposedCoordinate != nil && $0.radiusMeters != nil &&
                $0.references.count == 2
        }
        return Dictionary(grouping: eligible) {
            Key(revision: $0.tripRevisionID, references: $0.references.map(\.photoID))
        }.values.flatMap { candidates -> [Self] in
            let ordered = candidates.sorted {
                if $0.target.time != $1.target.time { return ($0.target.time ?? .distantFuture) < ($1.target.time ?? .distantFuture) }
                return $0.id < $1.id
            }
            guard let first = ordered.first,
                  Set(ordered.map(\.target.photoID)).count == ordered.count,
                  ordered.allSatisfy({ $0.references == first.references && $0.proposedCoordinate == first.proposedCoordinate &&
                      $0.radiusMeters == first.radiusMeters }) else { return [] }
            return stride(from: 0, to: ordered.count, by: maximumCount).compactMap { start in
                let members = Array(ordered[start..<min(start + maximumCount, ordered.count)])
                return members.count > 1 ? Self(members: members) : nil
            }
        }.sorted {
            let left = $0.members[0].target.time ?? .distantFuture
            let right = $1.members[0].target.time ?? .distantFuture
            return left == right ? $0.id < $1.id : left < right
        }
    }
}
