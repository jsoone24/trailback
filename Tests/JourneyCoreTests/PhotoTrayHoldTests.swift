import Foundation
import Testing
@testable import JourneyCore

/// 임시 보관함 in the library: the newest record of a photo wins, the tray keeps the order photos were put
/// in, the library is copied before the first one, and a held photo's GPS is no route evidence until it
/// is taken out. Synthetic photos only.
struct PhotoTrayHoldTests {
    @Test func theNewestRecordOfEachPhotoWinsAndTheTrayKeepsItsOrder() {
        let trip = UUID(), a = UUID(), b = UUID(), c = UUID()
        let base = Date(timeIntervalSince1970: 1_781_434_800)
        func at(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
        let records = [
            PhotoTrayHold(tripID: trip, photoID: b, held: true, decidedAt: at(0)),
            PhotoTrayHold(tripID: trip, photoID: a, held: true, decidedAt: at(1)),
            PhotoTrayHold(tripID: trip, photoID: c, held: true, decidedAt: at(2)),
            PhotoTrayHold(tripID: trip, photoID: a, held: false, decidedAt: at(3)),
        ]
        #expect(PhotoTrayHold.held(records) == [b, c])
        // Put in again, it goes to the end.
        #expect(PhotoTrayHold.held(records + [PhotoTrayHold(tripID: trip, photoID: a, held: true, decidedAt: at(4))]) == [b, c, a])
        #expect(PhotoTrayHold.held([]).isEmpty)
    }

    @Test func aHeldPhotoIsKeptLeftOutOfTheRouteAndTheLibraryIsCopiedFirst() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["10:00:00", "10:20:00", "10:40:00"].enumerated() {
            _ = try fixture.photo("Tray\(index).jpg", wallTime: "2026:06:14 \(wall)", longitudeEast: 20.2 + Double(index) * 0.01)
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Tray")
        await library.setKeepsAutomaticCopies(true)
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos.sorted { $0.filename < $1.filename }
        let trip = try await library.saveTrip(title: "Tray", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        _ = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let middle = photos[1].id
        #expect(try await library.tripWorkspace(tripID: tripID).observations.contains { $0.recallPhotoID == middle })
        let copies = library.snapshotsURL
        let before = (try? FileManager.default.contentsOfDirectory(atPath: copies.path).filter { $0.hasPrefix("Archive-") }) ?? []
        for name in before { try FileManager.default.removeItem(at: copies.appendingPathComponent(name)) }

        #expect(try await library.setTrayHold(tripID: tripID, photoIDs: [middle, photos[2].id], held: true) == [middle, photos[2].id])
        let after = try FileManager.default.contentsOfDirectory(atPath: copies.path).filter { $0.hasPrefix("Archive-") }
        #expect(after.count == 1)
        #expect(try await library.setTrayHold(tripID: tripID, photoIDs: [photos[2].id], held: false) == [middle])
        // Another trip's photo, or none of this trip's, is refused.
        await #expect(throws: (any Error).self) { try await library.setTrayHold(tripID: tripID, photoIDs: [UUID()], held: true) }

        // The route is out of date, and worked out again it leaves the held photo out.
        #expect(try await library.tripWorkspace(tripID: tripID).isAnalysisStale)
        _ = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let held = try await library.tripWorkspace(tripID: tripID)
        #expect(!held.observations.contains { $0.recallPhotoID == middle })
        #expect(held.observations.contains { $0.recallPhotoID == photos[0].id })
        // Still in the trip: only set aside.
        #expect(held.photos.contains { $0.id == middle })

        // Kept across a relaunch; taken out, it is route evidence again.
        let reopened = try LibrarySession.open(at: fixture.library)
        await reopened.setKeepsAutomaticCopies(true)
        #expect(try await reopened.trayPhotoIDs(tripID: tripID) == [middle])
        _ = try await reopened.setTrayHold(tripID: tripID, photoIDs: [middle], held: false)
        _ = try await reopened.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        #expect(try await reopened.tripWorkspace(tripID: tripID).observations.contains { $0.recallPhotoID == middle })
    }
}
