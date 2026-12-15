import Foundation

extension LibrarySession {
    public func flightTicketNotes(tripID: UUID) throws -> [FlightTicketNote] {
        let history = try database.entities("flightTicketNote", as: FlightTicketNote.self).filter { $0.tripID == tripID }
        let replaced = Set(history.compactMap(\.supersedesID))
        return history.reversed().filter { !replaced.contains($0.id) }
    }

    /// The flights the trip's tickets name, earliest first: the owner's notes of a ticket and the tickets
    /// the screen reader read in the trip's photos (`flightScreenReadings`, which keeps every line it saw), and
    /// boarding passes among the signs read in them (`signPlaceReadings`).
    /// A flight is named once however many photos of its ticket there are. Empty when the app gave no
    /// airport catalog.
    public func flightTickets(tripID: UUID) throws -> [FlightTicketLeg] {
        guard let catalog = bundledAirports?() else { return [] }
        let workspace = try tripWorkspace(tripID: tripID)
        let times = Dictionary(workspace.photos.compactMap { photo in photo.time.map { (photo.id, $0) } }, uniquingKeysWith: { first, _ in first })
        func wall(_ id: UUID) throws -> Date? { try database.photo(id: id).flatMap { FlightScreenText.wallClock($0.metadata.capturedAt) } }
        var found: [FlightTicketLeg] = []
        for note in try flightTicketNotes(tripID: tripID) {
            guard let time = times[note.photoID], let leg = FlightTicketLeg.read(note: note, photoTime: time, wall: try wall(note.photoID), catalog: catalog) else { continue }
            found.append(leg)
        }
        for (id, reading) in try flightScreenReadings(ids: Set(times.keys)) {
            guard let time = times[id], let leg = FlightTicketLeg.read(lines: reading.lines, photoID: id, photoTime: time, wall: try wall(id), catalog: catalog) else { continue }
            found.append(leg)
        }
        // A boarding pass photographed at the airport is read for its signs too: its lines name the flight.
        for (id, reading) in try signPlaceReadings(ids: Set(times.keys)) where !reading.lines.isEmpty {
            guard let time = times[id], let leg = FlightTicketLeg.read(lines: reading.lines.map(\.text), photoID: id, photoTime: time,
                                                                       wall: try wall(id), catalog: catalog) else { continue }
            found.append(leg)
        }
        var result: [FlightTicketLeg] = []
        for leg in found.sorted(by: { ($0.departure, $0.photoID.uuidString) < ($1.departure, $1.photoID.uuidString) }) {
            // The same flight in two photos, or a note and a photo, agrees to within the printing's minutes.
            if result.contains(where: { $0.originCode == leg.originCode && $0.destinationCode == leg.destinationCode
                && abs($0.departure.timeIntervalSince(leg.departure)) < 3 * 3600 }) { continue }
            result.append(leg)
        }
        return result
    }

    @discardableResult
    public func saveFlightTicketNote(tripID: UUID, expectedTripRevisionID: UUID, photo: PhotoRecord,
                                    facts: FlightTicketFacts, replacing: UUID? = nil) throws -> FlightTicketNote {
        guard let canonical = FlightTicketFacts(origin: facts.origin, destination: facts.destination,
            flightNumber: facts.flightNumber ?? "", scheduledDepartureLocal: facts.scheduledDepartureLocal ?? "",
            gate: facts.gate ?? ""), canonical == facts else { throw LibraryError.temporal(String(localized: "탑승권에 적힌 공항·예정 시각을 확인하세요.")) }
        try Task.checkCancellation()
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let revision = try database.latestTripRevision(tripID: tripID),
                  revision.id == expectedTripRevisionID,
                  revision.trip.photoIDs.contains(photo.id),
                  let raw = try database.rows("SELECT payload FROM photos WHERE id=?", [.text(photo.id.uuidString)]).first,
                  let current = try? JSONDecoder().decode(PhotoRecord.self, from: raw),
                  current.fingerprint == photo.fingerprint, current.contentDigest == photo.contentDigest else {
                throw LibraryError.temporal(String(localized: "여행이나 사진 연결이 바뀌었습니다. 최신 여행에서 탑승권 사진을 다시 선택하세요."))
            }
            let notes = try flightTicketNotes(tripID: tripID)
            if let replacing, !notes.contains(where: { $0.id == replacing }) {
                throw LibraryError.temporal(String(localized: "탑승권 단서가 이미 바뀌었습니다. 목록을 다시 열어 최신 내용을 확인하세요."))
            }
            if let same = notes.first(where: { $0.refersTo(current) && $0.facts == facts && (replacing == nil || $0.id == replacing) }) {
                try database.execute("COMMIT")
                return same
            }
            let note = FlightTicketNote(id: UUID(), tripID: tripID, photoID: current.id, photoFingerprint: current.fingerprint,
                photoDigest: current.contentDigest, facts: facts, createdAt: Date(), supersedesID: replacing)
            try database.insert(note, id: note.id, kind: "flightTicketNote")
            try database.execute("COMMIT")
            return note
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }
}
