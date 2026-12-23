import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
@testable import JourneyCore

/// A trip sent as one file is shown on the receiving side as it was worked out: the same routes, with
/// nothing calculated again, its photos showing from the copies that came with it.
struct TripExchangeTests {
    @Test func aReceivedTripShowsTheSameRoutesWithoutWorkingThemOutAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (sender, trip) = try await h.trip(f)
        let tripID = trip.trip.id
        let analysis = try await sender.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let area = f.root.appendingPathComponent("Area.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: area)
        let dataset = try await sender.importNetwork(at: area, origin: .synthetic)
        _ = try await sender.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .walking)
        let sent = try await sender.recallPresentation(tripID: tripID).map.map
        #expect(sent.layers.contains { $0.roadMode == .walking })

        let file = f.root.appendingPathComponent("Trip.\(LibrarySession.tripPackageExtension)")
        let export = try await sender.exportTrip(tripID, to: file)
        #expect(export.photos == 2 && export.photosWithoutOriginal == 0)
        let summary = try LibrarySession.tripPackageSummary(at: file)
        #expect(summary.tripID == tripID && summary.photoCount == 2)

        let receiver = try LibrarySession.create(at: f.root.appendingPathComponent("Receiver.journeylibrary"), title: "Receiver")
        try await receiver.importTrip(from: file)
        let workspace = try await receiver.tripWorkspace(tripID: tripID)
        #expect(workspace.analysis?.id == analysis.id && !workspace.isAnalysisStale)
        let received = try await receiver.recallPresentation(tripID: tripID).map.map
        #expect(received.layers.map(\.id) == sent.layers.map(\.id))
        #expect(received.layers.contains { $0.roadMode == .walking })
        // The photos' originals are not here; their previews and viewing copies are.
        let snapshot = try await receiver.snapshot()
        #expect(Set(snapshot.photos.map(\.id)) == Set(trip.trip.photoIDs))
        #expect(snapshot.unavailablePhotoIDs == Set(trip.trip.photoIDs))
        for id in trip.trip.photoIDs {
            #expect(receiver.thumbnailData(for: id) != nil && receiver.receivedPhotoData(for: id) != nil)
            let preview = try await receiver.photoDisplayPreview(photoID: id)
            #expect(preview?.isStoredPreview == true)
        }
        // Taking the same trip in twice is refused, and the library is left as it was.
        await #expect(throws: LibraryError.self) { try await receiver.importTrip(from: file) }
    }

    /// A new trip file gets the app's extension; one sent before the rename, with the earlier extension and
    /// the same file inside, still comes in.
    @Test func aTripFileWithTheEarlierExtensionStillComesIn() async throws {
        #expect(LibrarySession.tripPackageExtension == "trailbacktrip")
        #expect(LibrarySession.tripPackageExtensions == ["trailbacktrip", "journeytrip"])
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        let (sender, trip) = try await h.trip(f)
        let file = f.root.appendingPathComponent("Earlier.journeytrip")
        _ = try await sender.exportTrip(trip.trip.id, to: file)
        #expect(try LibrarySession.tripPackageSummary(at: file).tripID == trip.trip.id)
        let receiver = try LibrarySession.create(at: f.root.appendingPathComponent("Receiver.trailback"), title: "Receiver")
        try await receiver.importTrip(from: file)
        #expect(try await receiver.snapshot().trips.trips.map(\.trip.id) == [trip.trip.id])
    }

    @Test func anotherTripsRecordsStayBehind() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        let (library, trip) = try await h.trip(f)
        let other = try await library.saveTrip(title: "Other", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: trip.trip.photoIDs, evidenceSourceIDs: [])
        let plan = try await library.tripExchangePlan(trip.trip.id)
        #expect(plan.entityIDs.contains(trip.id.uuidString))
        #expect(!plan.entityIDs.contains(other.id.uuidString))
    }

    /// A library from before the iPhone companion was removed can still hold its session records and
    /// a journal memo copied from one. It opens and shows the trip, the old rows stay where they are and
    /// never travel with a trip, and the memo keeps where it came from.
#if canImport(PDFKit)
    @Test func aLibraryWithOldCompanionRecordsStillOpensAndKeepsThemOutOfASentTrip() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        let (library, trip) = try await h.trip(f)
        let session = UUID(), event = UUID()
        try await library.insertForTests(["id": session.uuidString, "tripID": trip.trip.id.uuidString, "origin": "device"], id: session, kind: "travelSession")
        try await library.insertForTests(["id": event.uuidString, "sessionID": session.uuidString, "memo": "memo"], id: event, kind: "travelSessionEvent")
        // The day's record with the memo as it was copied in, saved the way any day is saved.
        let day = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        var memo = JournalCell(kind: .note, title: "Memo", text: "memo")
        memo.liveMemoSource = .init(sessionID: session, eventID: event, capturedAt: TripTests.start, isSimulated: false)
        var notebook = try JournalNotebook(revision: day.revision)
        try notebook.insert(memo, at: notebook.cells.count)
        _ = try await library.saveJournalNotebook(journalID: day.day.id, expectedRevisionID: day.revision.id, title: "Day", notebook: notebook)
        let (reopened, snapshot) = try await LibrarySession.openWithSnapshot(at: library.url)
        #expect(Set(snapshot.photos.map(\.id)) == Set(trip.trip.photoIDs))
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).revision.trip.id == trip.trip.id)
        let plan = try await reopened.tripExchangePlan(trip.trip.id)
        #expect(!plan.entityIDs.contains(session.uuidString) && !plan.entityIDs.contains(event.uuidString))
        let cells = try await reopened.journalWorkspace(journalID: day.day.id).revision.cells ?? []
        let kept = try #require(cells.first { $0.id == memo.id })
        #expect(kept.text == "memo" && kept.liveMemoSource == memo.liveMemoSource && !kept.followsItinerary)
        // The book still prints the old memo, in every layout, without the old rows' internal IDs.
        for layout in BookLayout.allCases {
            let book = try await reopened.prepareBook(tripID: trip.trip.id, journalIDs: [day.day.id], title: "Book", layout: layout, includesMap: false)
            let text = try #require(PDFDocument(data: try await reopened.renderBook(book, fontDirectory: BookExportTests().fonts).data)?.string)
            #expect(text.contains("Memo") && text.contains("memo"))
            #expect(!text.contains(session.uuidString) && !text.contains(event.uuidString))
        }
    }
#endif

    /// Old companion rows, in the shape the removed receiver stored them (a session with its frozen plan,
    /// a location event and a memo event), sit beside an imported track. The reopened library still draws
    /// the track as recorded, from the track's own points only: the old location samples never become a line.
    @Test func aRecordedTrackStillDrawsBesideOldCompanionLocationRecords() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Old companion rows")
        let file = f.root.appendingPathComponent("Synthetic.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='10.0' lon='20.0'><time>2026-06-14T01:00:00Z</time></trkpt><trkpt lat='10.001' lon='20.001'><time>2026-06-14T01:01:00Z</time></trkpt><trkpt lat='10.002' lon='20.002'><time>2026-06-14T01:02:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: file)
        let source = try await library.importEvidence(at: file).id
        let trip = try await library.saveTrip(title: "Track", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let session = UUID(), location = UUID(), memo = UUID()
        let started = TripTests.start.addingTimeInterval(3600).timeIntervalSinceReferenceDate
        try await library.insertForTests(["id": .string(session.uuidString), "deviceID": .string(UUID().uuidString), "origin": .string("deviceGPS"),
            "startedAt": .number(started), "itinerary": .object(["tripID": .string(trip.trip.id.uuidString)])] as [String: OldRow], id: session, kind: "travelSession")
        try await library.insertForTests(["id": .string(location.uuidString), "sessionID": .string(session.uuidString), "sequence": .number(1),
            "capturedAt": .number(started + 30), "payload": .object(["location": .object(["_0": .object([
                "coordinate": .object(["latitude": .number(10.5), "longitude": .number(20.5)]), "accuracyMeters": .number(5)])])])] as [String: OldRow],
            id: location, kind: "travelSessionEvent")
        try await library.insertForTests(["id": .string(memo.uuidString), "sessionID": .string(session.uuidString), "sequence": .number(2),
            "capturedAt": .number(started + 60), "payload": .object(["memo": .object(["_0": .string("memo")])])] as [String: OldRow],
            id: memo, kind: "travelSessionEvent")
        let reopened = try LibrarySession.open(at: library.url)
        let map = try await reopened.recallMapSnapshot(tripID: trip.trip.id).map
        let traces = map.layers.filter { $0.kind == .sampleTrace }
        #expect(!traces.isEmpty)
        let drawn = traces.flatMap(\.geometry)
        #expect(drawn.contains { abs($0.latitude - 10.001) < 1e-9 && abs($0.longitude - 20.001) < 1e-9 })
        #expect(!map.layers.flatMap(\.geometry).contains { abs($0.latitude - 10.5) < 1e-6 })
    }

    @Test func aSecondTripFromTheSameFolderIsReceivedToo() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "A.jpg")
        _ = try h.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (sender, all) = try await h.trip(f)
        let photos = all.trip.photoIDs
        let first = try await sender.saveTrip(title: "First", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [photos[0]], evidenceSourceIDs: [])
        let second = try await sender.saveTrip(title: "Second", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [photos[1]], evidenceSourceIDs: [])
        let receiver = try LibrarySession.create(at: f.root.appendingPathComponent("Receiver.journeylibrary"), title: "Receiver")
        for (index, trip) in [first, second].enumerated() {
            let file = f.root.appendingPathComponent("\(index).\(LibrarySession.tripPackageExtension)")
            _ = try await sender.exportTrip(trip.trip.id, to: file)
            try await receiver.importTrip(from: file)
        }
        let received = try await receiver.snapshot()
        #expect(Set(received.trips.trips.map(\.trip.id)) == [first.trip.id, second.trip.id])
        #expect(received.photos.count == 2)
    }

    @Test func recordsOfOtherTripsPhotosAndJournalsStayOut() {
        let trip = UUID().uuidString, revision = UUID().uuidString, photo = UUID().uuidString, journal = UUID().uuidString
        let scope = TripExchangeScope(tripID: trip, revisions: [revision], photos: [photo], journals: [journal])
        func payload(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
        #expect(!scope.excludes(payload(["tripID": trip, "photoID": photo])))
        #expect(scope.excludes(payload(["tripID": UUID().uuidString])))
        #expect(scope.excludes(payload(["photoID": UUID().uuidString, "sourceID": UUID().uuidString])))
        #expect(scope.excludes(payload(["journalID": UUID().uuidString, "cells": [photo]])))
        #expect(!scope.excludes(payload(["journalID": journal])))
        #expect(scope.excludes(payload(["tripRevisionID": UUID().uuidString])))
        #expect(scope.excludes(payload(["trip": ["id": UUID().uuidString]])))
    }
}

/// A JSON value for writing rows whose Swift types no longer exist.
private enum OldRow: Encodable {
    case string(String), number(Double), object([String: OldRow])
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
