import Foundation

/// The modes the owner saved for one hop, oldest first, read from its review revisions (which are never
/// overwritten). `nil` is the automatic choice: no mode saved, or a save taken back to it. A 기타 choice
/// (`RecallOtherMode`) is the mode `.unknown` with the owner's `name`.
public struct HopModeHistory: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let mode: TravelMode?
        public let savedAt: Date
        /// The owner's name of a 기타 choice; nil for every other.
        public var name: String? = nil
    }
    /// One entry per change of mode (or of a 기타 name): saving the same choice again adds nothing.
    public let entries: [Entry]

    public init(reviews: [TripReviewRevision], candidateID: UUID, analysisID: UUID) {
        let own = reviews.filter { $0.candidateID == candidateID && $0.analysisID == analysisID }
            .sorted { $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt }
        var entries: [Entry] = []
        for review in own {
            let mode = RecallOtherMode.acceptedMode(review), name = RecallOtherMode.name(of: review)
            if entries.last.map({ $0.mode == mode && $0.name == name }) ?? (mode == nil) { continue }
            entries.append(.init(id: review.id, mode: mode, savedAt: review.createdAt, name: name))
        }
        self.entries = entries
    }

    /// The mode in force now; `nil` while the hop is on the automatic choice.
    public var current: TravelMode? { entries.last?.mode }
    /// The 기타 name in force now; nil unless the choice in force is 기타.
    public var currentName: String? { entries.last?.name }
    /// Earlier choices the owner can go back to, newest first, without the one in force.
    public var earlier: [Entry] { entries.dropLast().reversed() }
    /// What taking back the newest save restores: the choice before it, or the automatic one.
    public var revertTarget: TravelMode? { entries.count >= 2 ? entries[entries.count - 2].mode : nil }
    /// The 기타 name `revertTarget` restores with it.
    public var revertTargetName: String? { entries.count >= 2 ? entries[entries.count - 2].name : nil }
    public var canRevert: Bool { !entries.isEmpty }
}
