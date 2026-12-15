import Foundation
import Testing
@testable import JourneyCore

struct FlightCabinPhotoLinkTests {
    @Test func multiPhotoSelectionIsAtomicAndRepeatable() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("pass.jpg"); _ = try f.photo("first.jpg", orientation: 3); _ = try f.photo("second.jpg", orientation: 6)
        let (s, t) = try await PhotoGPSEvidenceTests().trip(f), id = t.trip.id
        let records = try await s.snapshot().photos
        let pass = try #require(records.first { $0.filename == "pass.jpg" })
        let photos = records.filter { $0.id != pass.id }
        #expect(photos.count == 2)
        let ticket = try await s.saveFlightTicketNote(tripID: id, expectedTripRevisionID: t.id, photo: pass,
            facts: #require(FlightTicketFacts(origin: "AAA", destination: "BBB")))
        await #expect(throws: LibraryError.self) {
            try await s.linkFlightCabinPhotos(tripID: id, expectedTripRevisionID: t.id, ticketNoteID: ticket.id, photos: photos + [pass])
        }
        #expect(try await s.flightCabinPhotoLinks(tripID: id).isEmpty)
        let saved = try await s.linkFlightCabinPhotos(tripID: id, expectedTripRevisionID: t.id, ticketNoteID: ticket.id, photos: photos)
        let reopened = try LibrarySession.open(at: f.library)
        let repeated = try await reopened.linkFlightCabinPhotos(tripID: id, expectedTripRevisionID: t.id, ticketNoteID: ticket.id, photos: photos.reversed())
        #expect(repeated.map(\.id) == saved.reversed().map(\.id))
        #expect(Set(try await reopened.flightCabinPhotoLinks(tripID: id).map(\.photoID)) == Set(photos.map(\.id)))
    }
    @Test func cabinReviewIsTicketScopedReversibleAndPreservesRawPhotos() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let files = try [f.photo("Ticket-A.jpg"), f.photo("Ticket-B.jpg", orientation: 3),
                         f.photo("Cabin.jpg", includeMetadata: false)]
        let bytes = try files.map { try Data(contentsOf: $0) }
        let (session, trip) = try await PhotoGPSEvidenceTests().trip(f)
        let photos = try await session.snapshot().photos
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        func photo(_ name: String) throws -> PhotoRecord { try #require(photos.first { $0.filename == name }) }
        let a = try photo("Ticket-A.jpg"), b = try photo("Ticket-B.jpg"), cabin = try photo("Cabin.jpg")
        let facts = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB"))
        let id = trip.trip.id
        let note = try await session.saveFlightTicketNote(tripID: id, expectedTripRevisionID: trip.id, photo: a, facts: facts)
        let other = try await session.saveFlightTicketNote(tripID: id, expectedTripRevisionID: trip.id, photo: b, facts: facts)
        let otherEntities = try db.rows("SELECT payload FROM entities WHERE kind != 'flightCabinPhotoLink' ORDER BY id")
        let rawPhotos = try db.rows("SELECT payload FROM photos ORDER BY id")
        let first = try await session.linkFlightCabinPhoto(tripID: id, expectedTripRevisionID: trip.id, ticketNoteID: note.id, photo: cabin)
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.flightCabinPhotoLinks(tripID: id).map(\.id) == [first.id])
        #expect(try await reopened.linkFlightCabinPhoto(tripID: id, expectedTripRevisionID: trip.id, ticketNoteID: note.id, photo: cabin).id == first.id)
        for (revision, ticket, source) in [(trip.id, other.id, cabin), (UUID(), note.id, cabin), (trip.id, note.id, a)] {
            await #expect(throws: LibraryError.self) {
                try await reopened.linkFlightCabinPhoto(tripID: id, expectedTripRevisionID: revision, ticketNoteID: ticket, photo: source)
            }
        }
        try await reopened.unlinkFlightCabinPhoto(tripID: id, expectedTripRevisionID: trip.id, ticketNoteID: note.id, linkID: first.id)
        #expect(try await reopened.flightCabinPhotoLinks(tripID: id).isEmpty)
        let history = try db.entities("flightCabinPhotoLink", as: FlightCabinPhotoLink.self)
        #expect(history.map(\.linked) == [true, false])
        #expect(history.last?.supersedesID == first.id)
        #expect(try db.rows("SELECT payload FROM entities WHERE kind != 'flightCabinPhotoLink' ORDER BY id") == otherEntities)
        #expect(try db.rows("SELECT payload FROM photos ORDER BY id") == rawPhotos)
        _ = try await reopened.linkFlightCabinPhoto(tripID: id, expectedTripRevisionID: trip.id, ticketNoteID: other.id, photo: cabin)
        _ = try await reopened.saveFlightTicketNote(tripID: id, expectedTripRevisionID: trip.id, photo: b,
            facts: try #require(FlightTicketFacts(origin: "BBB", destination: "CCC")), replacing: other.id)
        #expect(try await reopened.flightCabinPhotoLinks(tripID: id).isEmpty)
        #expect(try files.map { try Data(contentsOf: $0) } == bytes)
    }
    @Test func offlinePhotoFirstReviewKeepsTheExactSourceAndNeverChoosesATicketByRoute() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("cabin.jpg",includeMetadata:false)
        _ = try f.photo("ticket.jpg",orientation:3)
        _ = try f.photo("another-trip-date.jpg",orientation:6)
        let (s,trip) = try await PhotoGPSEvidenceTests().trip(f)
        let photos = try await s.snapshot().photos
        let cabin = try #require(photos.first { $0.filename == "cabin.jpg" })
        let ticket = try #require(photos.first { $0.filename == "ticket.jpg" })
        let other = try #require(photos.first { $0.filename == "another-trip-date.jpg" })
        let id = trip.trip.id, facts = try #require(FlightTicketFacts(origin:"AAA",destination:"BBB"))
        try FileManager.default.moveItem(at:f.source,to:f.root.appendingPathComponent("disconnected"))
        let db = try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let counts = try db.rows("SELECT kind,count(*) FROM entities GROUP BY kind ORDER BY kind")
        let noTickets = try await s.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[])
        #expect(noTickets.tickets.isEmpty && noTickets.link == nil)
        #expect(try db.rows("SELECT kind,count(*) FROM entities GROUP BY kind ORDER BY kind") == counts)
        let n = try await s.saveFlightTicketNote(tripID:id,expectedTripRevisionID:trip.id,photo:ticket,facts:facts)
        let m = try await s.saveFlightTicketNote(tripID:id,expectedTripRevisionID:trip.id,photo:other,facts:facts)
        let choices = try await s.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[])
        #expect(choices.link == nil && Set(choices.tickets.map(\.id)) == [n.id,m.id])
        #expect(try await s.cabinReview(for:ticket,tripID:id,revisionID:trip.id,excluding:[]).tickets.map(\.id) == [m.id])
        #expect(try await s.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[other.id]).tickets.map(\.id) == [n.id])
        await #expect(throws:LibraryError.self) { try await s.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[cabin.id]) }
        await #expect(throws:LibraryError.self) { try await s.cabinReview(for:cabin,tripID:id,revisionID:UUID(),excluding:[]) }
        _ = try await s.linkFlightCabinPhoto(tripID:id,expectedTripRevisionID:trip.id,ticketNoteID:m.id,photo:cabin)
        let reopened = try LibrarySession.open(at:f.library)
        let review = try await reopened.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[])
        let link = try #require(review.link)
        #expect(link.ticketNoteID == m.id && link.refersTo(cabin))
        try await reopened.unlinkFlightCabinPhoto(tripID:id,expectedTripRevisionID:trip.id,ticketNoteID:m.id,linkID:link.id)
        #expect(try await reopened.cabinReview(for:cabin,tripID:id,revisionID:trip.id,excluding:[]).link == nil)
    }

}
