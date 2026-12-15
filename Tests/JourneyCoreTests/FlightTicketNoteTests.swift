import Foundation
import Testing
@testable import JourneyCore

struct FlightTicketNoteTests {
    @Test func missingGPSBrowserFindsUndatedMaterialWithoutAssigningAirportOrTime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(fixture, "Airport.jpg", time: "2026:06:14 09:00:00")
        let ticketFile = try helper.photo(fixture, "Frame.jpg", time: "2026:06:14 09:03:00", coordinate: nil)
        _ = try helper.photo(fixture, "Earlier.jpg", time: "2026:06:14 07:30:00", coordinate: nil)
        _ = try helper.photo(fixture, "NoOffset.jpg", offset: nil, coordinate: nil)
        _ = try helper.photo(fixture, "Changed.jpg", coordinate: nil)
        _ = try helper.photo(fixture, "OtherTrip.jpg", coordinate: nil)
        let hash = try FileDigest.sha256(of: ticketFile)
        let (session, trip) = try await helper.trip(fixture)
        let snap = try await session.snapshot(), workspace = try await session.tripWorkspace(tripID: trip.trip.id)
        func id(_ name: String) throws -> UUID { try #require(snap.photos.first { $0.filename == name }?.id) }
        let frame = try id("Frame.jpg"), anchor = try id("Airport.jpg")
        let description = PhotoContentDocument(photoID: frame, jobID: UUID(), resultID: UUID(), reviewID: UUID(),
            originalSHA256: hash, text: "탑승권과 여권", model: "fixture", reviewedAt: .distantPast)
        let index = FlightCluePhotoIndex(photos: snap.photos, members: Set(trip.trip.photoIDs).subtracting([try id("OtherTrip.jpg")]),
            changed: [try id("Changed.jpg")], moments: workspace.photos, nearby: [anchor],
            dates: PhotoCaptureDisplayIndex(photos: snap.photos, clockRevisions: []),
            content: PhotoContentIndex(documents: [description], excludedDescriptionCount: 0))
        #expect(index.photos(withoutGPS: true, query: "").map(\.filename) == ["Frame.jpg", "Earlier.jpg", "NoOffset.jpg"])
        #expect(index.photos(withoutGPS: false, query: "Airport").map(\.id) == [anchor])
        let ticket = try #require(index.photos(withoutGPS: true, query: "탑승권 Frame").first)
        let facts = try #require(FlightTicketFacts(origin: "AAA", destination: "CCC"))
        _ = try await session.saveFlightTicketNote(tripID: trip.trip.id, expectedTripRevisionID: trip.id, photo: ticket, facts: facts)
        let reopened = try LibrarySession.open(at: fixture.library)
        let found = try #require(try await reopened.snapshot().photos.first { $0.id == frame })
        #expect(found.metadata == ticket.metadata && found.metadata.latitude == nil)
        #expect(try await reopened.flightTicketNotes(tripID: trip.trip.id).first?.refersTo(found) == true)
        #expect(try await reopened.flightRouteSnapshot().evidence.isEmpty)
        #expect(try FileDigest.sha256(of: ticketFile) == hash)
    }

    @Test func ticketWithoutArrivalReopensAndCanBeCorrectedWithoutCreatingRouteEvidence() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let file = try helper.photo(fixture, "AuthoredTicket.jpg", time: "2026:06:06 00:00:00", coordinate: nil)
        let digest = try FileDigest.sha256(of: file)
        let (library, trip) = try await helper.trip(fixture)
        let photo = try #require(try await library.snapshot().photos.first)
        let facts = try #require(FlightTicketFacts(origin: " aaa ", destination: "bbb", flightNumber: "ab123",
            scheduledDepartureLocal: "2026-06-15 11:30", gate: "7"))
        #expect(FlightTicketFacts(origin: "AAA", destination: "BBB", scheduledDepartureLocal: "2026-04-31 10:00") == nil)
        #expect(FlightTicketFacts(origin: "AAA", destination: "AAA") == nil)
        let saved = try await library.saveFlightTicketNote(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
            photo: photo, facts: facts)
        let reopened = try LibrarySession.open(at: fixture.library)
        let notes = try await reopened.flightTicketNotes(tripID: trip.trip.id)
        #expect(notes.map(\.id) == [saved.id])
        #expect(notes.first?.facts.scheduledDepartureLocal == "2026-06-15 11:30")
        #expect(notes.first?.refersTo(photo) == true)
        let correctedFacts = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB", gate: "8"))
        let corrected = try await reopened.saveFlightTicketNote(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
            photo: photo, facts: correctedFacts, replacing: saved.id)
        #expect(corrected.supersedesID == saved.id)
        #expect(corrected.facts.scheduledDepartureLocal == nil)
        #expect(try await reopened.flightTicketNotes(tripID: trip.trip.id).map(\.id) == [corrected.id])
        await #expect(throws: LibraryError.self) {
            try await reopened.saveFlightTicketNote(tripID: trip.trip.id, expectedTripRevisionID: trip.id,
                photo: photo, facts: facts, replacing: saved.id)
        }
        let changedTrip = try await reopened.saveTrip(id: trip.trip.id, title: "Trip without the linked photo",
            start: trip.trip.start, end: trip.trip.end, timeZoneID: trip.trip.timeZoneID, photoIDs: [], evidenceSourceIDs: [])
        for revision in [trip, changedTrip] {
            await #expect(throws: LibraryError.self) {
                try await reopened.saveFlightTicketNote(tripID: trip.trip.id, expectedTripRevisionID: revision.id,
                    photo: photo, facts: facts)
            }
        }
        let flight = try await reopened.flightRouteSnapshot()
        #expect(flight.evidence.isEmpty && flight.proposals.isEmpty && flight.reviews.isEmpty)
        #expect(try FileDigest.sha256(of: file) == digest)
    }
}
