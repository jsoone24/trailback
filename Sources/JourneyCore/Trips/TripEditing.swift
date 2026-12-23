import Foundation

/// The trip editor's rules, the same on every screen (the Mac app's `ArchiveStore.editTrip`, `saveTrip` and
/// `TripEditorView`): what a new trip proposes, what stops a save, the line under the dates, and the save itself.
public enum TripEditing {
    /// What a new trip starts from: the period and photos of the journey around `anchor` (or the latest),
    /// among the photos no trip holds yet, with the location records that have readings in that period.
    public struct NewTrip: Sendable {
        public let proposal: RecallPeriodProposal?
        /// The first and last moments proposed; now, for both, when nothing could be proposed.
        public let start: Date
        public let end: Date
        public let photoIDs: [UUID]
        public let sourceIDs: [UUID]
        /// False with no evidence-based period: the editor starts with no dates instead of quietly proposing today.
        public let periodKnown: Bool
    }

    public static func newTrip(photos: [PhotoRecord], temporal: TemporalSnapshot, trips: [TripRevision], around anchor: UUID?,
                               now: Date = Date()) -> NewTrip {
        // A library holds several trips. A new one starts from the photos that are not in a
        // trip yet, so its suggested period is that journey and not the whole library.
        let taken = Set(trips.flatMap(\.trip.photoIDs))
        let unassigned = photos.filter { !taken.contains($0.id) }
        // With every photo already in a trip, start empty rather than proposing the whole library again.
        let candidates = trips.isEmpty ? photos : unassigned
        // Those photos can be several journeys: the one the selected photo belongs to, or else the
        // latest, is proposed with only its photos selected and its days in the zone it was taken in.
        let proposal = !candidates.isEmpty
            ? RecallPeriodProposal.propose(photos: candidates, temporal: temporal, around: anchor, fallbackTimeZone: .current) : nil
        // Without an evidence-based period the editor starts with no dates rather than today.
        let seed = proposal?.interval ?? DateInterval(start: now, duration: 0)
        // A new trip starts with the location records that have readings in its suggested period.
        let sources = proposal?.interval.map { TripPhotoPeriodCatalog.overlappingSources(temporal, start: $0.start, end: $0.end) } ?? []
        return NewTrip(proposal: proposal, start: seed.start, end: seed.end,
                       photoIDs: proposal.map { Array($0.photoIDs) } ?? candidates.map(\.id), sourceIDs: Array(sources),
                       periodKnown: proposal?.interval != nil)
    }

    /// The trip's own zone: the saved one, else the proposed one, as long as this system knows it (a zone it
    /// does not know would refuse every save), else this computer's.
    public static func zone(saved: String?, proposed: String?) -> String {
        [saved, proposed].compactMap { $0 }.first { TimeZone(identifier: $0) != nil } ?? TimeZone.current.identifier
    }

    /// Beside the disabled save button: what is still missing; nil when the trip can be saved.
    public static func saveBlocker(title: String, periodEntered: Bool, start: Date, end: Date) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return String(localized: "이름 없음") }
        if !periodEntered { return String(localized: "기간 없음") }
        if end < start { return String(localized: "종료가 시작보다 빠름") }
        return nil
    }

    /// Where the suggested period came from, while it is still as suggested (`asProposed`); otherwise how the
    /// days are counted, when the dates are read that way (`localDays`: the open trip, its days worked out).
    public static func periodNote(proposal: RecallPeriodProposal?, asProposed: Bool, localDays: Bool) -> String? {
        let counting = localDays ? String(localized: "날짜는 그날 있던 곳의 시각으로 세고, 사진마다 시간대는 자동으로 읽습니다.") : nil
        guard let proposal, asProposed else { return counting }
        switch proposal.basis {
        case .photoClocks: return String(localized: "제안: 사진 \(String(describing: proposal.knownPhotoCount))장의 촬영 기간")
        case .locationEvidence: return String(localized: "제안: 위치 기록 기간")
        case .noKnownTimes, .rangeTooWide: return counting
        }
    }

    /// Saves the trip as the Mac app does: when only the modes not used changed the trip itself is not saved
    /// again (so its analysis stands); photos without a recorded zone take the trip's, so they appear on its days.
    /// `current`: the trip as saved, when editing one.
    public static func save(session: LibrarySession, current: TripRevision?, title: String, start: Date, end: Date, zone: String,
                            photoIDs: Set<UUID>, sourceIDs: Set<UUID>, unusedModes: Set<TravelMode>?) async throws -> TripRevision {
        let unchanged = current.map { $0.trip.title == title.trimmingCharacters(in: .whitespacesAndNewlines) && $0.trip.start == start && $0.trip.end == end
            && $0.trip.timeZoneID == zone && Set($0.trip.photoIDs) == photoIDs && Set($0.trip.evidenceSourceIDs) == sourceIDs } ?? false
        let revision: TripRevision
        if unchanged, let current { revision = current }
        else {
            revision = try await session.saveTrip(id: current?.trip.id, title: title, start: start, end: end, timeZoneID: zone,
                                                  photoIDs: Array(photoIDs), evidenceSourceIDs: Array(sourceIDs))
        }
        if let unusedModes { try await session.saveTripUnusedModes(tripID: revision.trip.id, modes: unusedModes) }
        _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: revision.trip.id)
        return revision
    }

    /// A location record's name as lists show it: "여행 사진의 EXIF 위치 · 사진 12장" read in the app's language.
    public static func evidenceTitle(_ value: String) -> String {
        let prefix = "여행 사진의 EXIF 위치 · "
        guard value.hasPrefix(prefix), value.hasSuffix("장") else { return value }
        let count = value.dropFirst(prefix.count).dropLast()
        guard !count.isEmpty, count.allSatisfy({ $0.isASCII && $0.isNumber }) else { return value }
        return String(localized: "여행 사진의 EXIF 위치") + " · " + AppLanguage.photos(String(count))
    }

    /// The status line after a trip is deleted.
    public static func deletedLine(_ title: String) -> String {
        String(localized: "‘\(String(describing: title))’ 여행을 삭제했습니다 · 사진은 보관함에 남아 있고, 삭제 전 보관함 사본은 14일 동안 보관합니다")
    }
}
