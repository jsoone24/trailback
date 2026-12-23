import Foundation

// Fast reader for a trip revision row (`TripRevision`): its trip carries the id of every photo of the trip
// (7,000 UUIDs in a large one), and the library keeps every revision of every trip.

extension RowScanner {
    mutating func travelTrip() -> TravelTrip? {
        var id: UUID?, title: String?, start: Date?, end: Date?, zone: String?, photoIDs: [UUID]?, sources: [UUID]?
        guard object({ key, scanner in
            if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
            if key.isKey("title") { guard title == nil else { return false }; title = scanner.string(); return title != nil }
            if key.isKey("start") { guard start == nil else { return false }; start = scanner.date(); return start != nil }
            if key.isKey("end") { guard end == nil else { return false }; end = scanner.date(); return end != nil }
            if key.isKey("timeZoneID") { guard zone == nil else { return false }; zone = scanner.string(); return zone != nil }
            if key.isKey("photoIDs") { guard photoIDs == nil else { return false }; photoIDs = scanner.array { $0.uuid() }; return photoIDs != nil }
            if key.isKey("evidenceSourceIDs") { guard sources == nil else { return false }; sources = scanner.array { $0.uuid() }; return sources != nil }
            return scanner.skip()
        }), let id, let title, let start, let end, let zone, let photoIDs, let sources else { return nil }
        return TravelTrip(id: id, title: title, start: start, end: end, timeZoneID: zone, photoIDs: photoIDs, evidenceSourceIDs: sources)
    }
}
extension TripRevision: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var id: UUID?, trip: TravelTrip?, createdAt: Date?, supersedes: UUID??, removedAt: Date??
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("trip") { guard trip == nil else { return false }; trip = scanner.travelTrip(); return trip != nil }
                if key.isKey("createdAt") { guard createdAt == nil else { return false }; createdAt = scanner.date(); return createdAt != nil }
                if key.isKey("supersedesID") { guard supersedes == nil else { return false }; supersedes = scanner.optional { $0.uuid() }; return supersedes != nil }
                if key.isKey("removedAt") { guard removedAt == nil else { return false }; removedAt = scanner.optional { $0.date() }; return removedAt != nil }
                return scanner.skip()
            }), scanner.atEnd(), let id, let trip, let createdAt else { return nil }
            var value = TripRevision(id: id, trip: trip, createdAt: createdAt, supersedesID: supersedes ?? nil)
            value.removedAt = removedAt ?? nil
            return value
        }
    }
}
