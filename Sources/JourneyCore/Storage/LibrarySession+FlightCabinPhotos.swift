import Foundation

extension LibrarySession {
    public func flightCabinPhotoLinks(tripID: UUID) throws -> [FlightCabinPhotoLink] {
        let history = try database.entities("flightCabinPhotoLink", as: FlightCabinPhotoLink.self).filter { $0.tripID == tripID }
        let replaced = Set(history.compactMap(\.supersedesID))
        let activeTickets = Set(try flightTicketNotes(tripID: tripID).map(\.id))
        return history.reversed().filter { $0.linked && !replaced.contains($0.id) && activeTickets.contains($0.ticketNoteID) }
    }

    /// Resolve selectable ticket sources for a particular cached photo. Opening this
    /// review is read-only; even a single eligible ticket requires an explicit choice.
    public func cabinReview(for photo: PhotoRecord, tripID: UUID, revisionID: UUID,
                            excluding changed: Set<UUID>) throws -> CabinTicketReview {
        try database.execute("BEGIN DEFERRED")
        do {
            guard let revision = try database.latestTripRevision(tripID: tripID),
                  revision.id == revisionID, revision.trip.photoIDs.contains(photo.id), !changed.contains(photo.id),
                  let record = try flightCabinPhotoRecord(photo.id), record.fingerprint == photo.fingerprint,
                  record.contentDigest == photo.contentDigest else {
                throw LibraryError.temporal(String(localized: "여행 또는 선택한 사진이 바뀌었습니다. 사진을 다시 선택하세요."))
            }
            let members = Set(revision.trip.photoIDs)
            let tickets = try flightTicketNotes(tripID: tripID).compactMap { note -> CabinTicketReview.Choice? in
                guard note.photoID != photo.id, members.contains(note.photoID), !changed.contains(note.photoID),
                      let source = try flightCabinPhotoRecord(note.photoID), note.refersTo(source) else { return nil }
                return .init(note: note, source: source)
            }
            let link = try flightCabinPhotoLinks(tripID: tripID).first { $0.refersTo(record) }
            try database.execute("COMMIT")
            return .init(tickets: tickets, link: link)
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    public func linkFlightCabinPhoto(tripID: UUID, expectedTripRevisionID: UUID, ticketNoteID: UUID,
                                    photo: PhotoRecord) throws -> FlightCabinPhotoLink {
        try linkFlightCabinPhotos(tripID: tripID, expectedTripRevisionID: expectedTripRevisionID, ticketNoteID: ticketNoteID, photos: [photo])[0]
    }

    /// Record exactly the selected photos or none; one stale source must not partially link the group.
    @discardableResult
    public func linkFlightCabinPhotos(tripID: UUID, expectedTripRevisionID: UUID, ticketNoteID: UUID,
                                     photos: [PhotoRecord]) throws -> [FlightCabinPhotoLink] {
        guard (1...256).contains(photos.count), Set(photos.map(\.id)).count == photos.count else {
            throw LibraryError.temporal(String(localized: "서로 다른 기내 사진을 1~256장 선택하세요."))
        }
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            let (revision, ticket) = try flightCabinScope(tripID, expectedTripRevisionID, ticketNoteID)
            let members = Set(revision.trip.photoIDs)
            let activeLinks = Dictionary(grouping: try flightCabinPhotoLinks(tripID: tripID), by: \.photoID)
            var saved: [FlightCabinPhotoLink] = []
            for photo in photos {
                try Task.checkCancellation()
                guard photo.id != ticket.photoID, members.contains(photo.id),
                      let current = try flightCabinPhotoRecord(photo.id),
                      current.fingerprint == photo.fingerprint, current.contentDigest == photo.contentDigest else {
                    throw LibraryError.temporal(String(localized: "이 여행에 연결된 최신 사진을 고르세요. 탑승권 출처 사진은 기내 사진으로 연결할 수 없습니다."))
                }
                let active = activeLinks[photo.id]?.first
                if let active, active.refersTo(current) {
                    guard active.ticketNoteID == ticketNoteID else {
                        throw LibraryError.temporal(String(localized: "다른 탑승권에 연결된 사진이 있습니다. 기존 연결을 먼저 해제하세요."))
                    }
                    saved.append(active); continue
                }
                let link = FlightCabinPhotoLink(id: UUID(), tripID: tripID, ticketNoteID: ticketNoteID,
                    photoID: current.id, photoFingerprint: current.fingerprint, photoDigest: current.contentDigest,
                    linked: true, createdAt: Date(), supersedesID: active?.id)
                try database.insert(link, id: link.id, kind: "flightCabinPhotoLink")
                saved.append(link)
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return saved
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    public func unlinkFlightCabinPhoto(tripID: UUID, expectedTripRevisionID: UUID, ticketNoteID: UUID, linkID: UUID) throws {
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            _ = try flightCabinScope(tripID, expectedTripRevisionID, ticketNoteID, requiresTicketPhoto: false)
            guard let link = try flightCabinPhotoLinks(tripID: tripID).first(where: { $0.id == linkID && $0.ticketNoteID == ticketNoteID }) else {
                throw LibraryError.temporal(String(localized: "기내 사진 연결이 이미 바뀌었습니다. 목록을 다시 열어 확인하세요."))
            }
            let removed = FlightCabinPhotoLink(id: UUID(), tripID: tripID, ticketNoteID: ticketNoteID,
                photoID: link.photoID, photoFingerprint: link.photoFingerprint, photoDigest: link.photoDigest,
                linked: false, createdAt: Date(), supersedesID: link.id)
            try database.insert(removed, id: removed.id, kind: "flightCabinPhotoLink")
            try database.execute("COMMIT")
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }

    private func flightCabinScope(_ tripID: UUID, _ expectedRevision: UUID, _ ticketID: UUID,
                                  requiresTicketPhoto: Bool = true) throws -> (TripRevision, FlightTicketNote) {
        guard let revision = try database.latestTripRevision(tripID: tripID),
              revision.id == expectedRevision,
              let ticket = try flightTicketNotes(tripID: tripID).first(where: { $0.id == ticketID }) else {
            throw LibraryError.temporal(String(localized: "여행 또는 탑승권이 바뀌었습니다. 최신 기록에서 사진을 다시 확인하세요."))
        }
        if requiresTicketPhoto {
            guard revision.trip.photoIDs.contains(ticket.photoID), let source = try flightCabinPhotoRecord(ticket.photoID),
                  ticket.refersTo(source) else {
                throw LibraryError.temporal(String(localized: "탑승권 출처 사진이 바뀌었습니다. 사진 연결을 먼저 확인하세요."))
            }
        }
        return (revision, ticket)
    }

    private func flightCabinPhotoRecord(_ id: UUID) throws -> PhotoRecord? {
        try database.rows("SELECT payload FROM photos WHERE id=?", [.text(id.uuidString)]).first
            .map { try JSONDecoder().decode(PhotoRecord.self, from: $0) }
    }
}


public struct CabinTicketReview: Sendable {
    public struct Choice: Identifiable, Sendable {
        public let note: FlightTicketNote
        public let source: PhotoRecord
        public var id: UUID { note.id }
    }
    public let tickets: [Choice]
    public let link: FlightCabinPhotoLink?
}
