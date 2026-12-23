import Foundation
import Testing
@testable import JourneyCore

/// Reading a trip's records by the trip id in each (`Database.rowsOfTrip`) gives what reading every record of the kind and
/// keeping the trip's gives, with several trips' records interleaved.
struct RowsOfTripTests {
    private static func line(trip: UUID, at minute: Double, basis: RecallRailLine.Basis) throws -> RecallRailLine {
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000 + minute * 60)
        return RecallRailLine(id: UUID(), tripID: trip, analysisID: UUID(), movementID: UUID(), start: start, end: start.addingTimeInterval(600),
            geometry: [try GeoCoordinate(latitude: 35, longitude: 139), try GeoCoordinate(latitude: 35.1, longitude: 139.2)], datasetID: UUID(), basis: basis)
    }
    private static func facts(trip: UUID, modes: [TravelMode], previous: UUID?) -> TripTravelFacts {
        TripTravelFacts(id: UUID(), tripID: trip, unusedModes: modes, createdAt: Date(), supersedesID: previous)
    }

    private func insert<T: Encodable & Identifiable>(_ db: Database, _ value: T, kind: String, lowercased: Bool = false) throws where T.ID == UUID {
        var data = try JSONEncoder().encode(value)
        if lowercased, var text = String(data: data, encoding: .utf8), let trip = (value as? RecallRailLine)?.tripID ?? (value as? TripTravelFacts)?.tripID {
            text = text.replacingOccurrences(of: trip.uuidString, with: trip.uuidString.lowercased()); data = Data(text.utf8)
        }
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(value.id.uuidString), .text(kind), .data(data)])
    }

    @Test func aTripsRailLinesAndTravelFactsEqualTheFullRead() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let session = try LibrarySession.create(at: f.library, title: "Rows")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let trips = [UUID(), UUID(), UUID()], empty = UUID()
        var previous: [UUID: UUID] = [:]
        for round in 0..<4 {
            for (n, trip) in trips.enumerated() {
                try insert(db, try Self.line(trip: trip, at: Double(round * 10 + n), basis: round % 2 == 0 ? .nearRailway : .owner), kind: "recallRailLine",
                           lowercased: round == 1 && n == 0)
                let modes: [TravelMode] = round == 3 && n == 1 ? [.rail] : (round % 2 == 0 ? [] : [.ferry])
                let record = Self.facts(trip: trip, modes: modes, previous: previous[trip])
                previous[trip] = record.id
                try insert(db, record, kind: "tripTravelFacts", lowercased: round == 3 && n == 2)
            }
        }
        let allLines = try db.entities("recallRailLine", as: RecallRailLine.self)
        let allFacts = try db.entities("tripTravelFacts", as: TripTravelFacts.self)
        for trip in trips + [empty] {
            let facts = try await session.tripTravelFacts(tripID: trip)
            #expect(facts == allFacts.last { $0.tripID == trip })
            let inferred = !(facts?.unusedModes ?? []).contains(.rail)
            let expected = allLines.filter { $0.tripID == trip && (inferred || $0.basis == .owner) }
            #expect(try await session.recallRailLines(tripID: trip) == expected)
            #expect(db.rowsOfTrip(kind: "recallRailLine", tripID: trip)?.count == allLines.filter { $0.tripID == trip }.count)
        }
        #expect(try await session.recallRailLines(tripID: trips[1]).allSatisfy { $0.basis == .owner })
        #expect(try await session.recallRailLines(tripID: trips[0]).count == 4)
    }

    /// A record SQLite cannot read as JSON sends the read back to the full one.
    @Test func aRecordThatIsNotJSONFallsBackToTheFullRead() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try LibrarySession.create(at: f.library, title: "Rows")
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let trip = UUID()
        try insert(db, Self.facts(trip: trip, modes: [.ferry], previous: nil), kind: "tripTravelFacts")
        try db.execute("INSERT INTO entities(id,kind,payload) VALUES(?,?,?)", [.text(UUID().uuidString), .text("tripTravelFacts"), .data(Data("not json".utf8))])
        #expect(db.rowsOfTrip(kind: "tripTravelFacts", tripID: trip) == nil)
    }
}
