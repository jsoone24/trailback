import Foundation
import Testing
@testable import JourneyCore

struct SimultaneousCameraReviewTests {
    @Test func differentOffsetsCompareAtOneInstantThenEditOnlyChosenPhotoOffline() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        func write(_ name: String, _ time: String, _ offset: String, _ lat: Double, _ model: String) throws {
            _ = try h.photo(f, name + ".jpg", time: "2026:06:14 " + time, offset: offset, coordinate: (lat, 0), camera: model)
        }
        try write("A-before","01:59:00","+00:00", 1, "A")
        try write("A","02:00:00","+00:00", 1, "A")
        try write("B","11:00:00","+09:00", 1.02, "B")
        try write("B-after","11:01:00","+09:00", 1.02, "B")
        try write("A-late","02:04:00","+00:00", 1, "A")
        try write("A-last","02:14:00","+00:00", 1, "A")
        let (s,t) = try await h.trip(f); let trip = t.trip.id
        let origin = try FileDigest.sha256(of: f.source.appendingPathComponent("A.jpg"))
        let photos = try await s.snapshot().photos
        let names = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.filename) })
        try FileManager.default.moveItem(at: f.source, to: f.root.appendingPathComponent("Detached"))
        let items = try await s.photoMetadataSuggestions(tripID: trip, scope: .simultaneousCameras)
        #expect(items.count == 2)
        let a = try #require(items.first { names[$0.target.photoID] == "A.jpg" })
        let b = try #require(items.first { names[$0.target.photoID] == "B.jpg" })
        let context = try #require(a.simultaneousContext)
        #expect(a.references == [b.target] && a.target.time == b.target.time && a.proposedCoordinate == nil && a.radiusMeters == nil)
        #expect(context.targetRun?.count == 4 && context.comparisonRun == nil)
        #expect(context.targetRun.flatMap { names[$0.first.photoID] } == "A-before.jpg")
        #expect(context.targetRun.flatMap { names[$0.last.photoID] } == "A-last.jpg")
        #expect(context.targetNeighbors.compactMap { names[$0.photoID] } == ["A-before.jpg"])
        #expect(context.comparisonNeighbors.compactMap { names[$0.photoID] } == ["B-after.jpg"])
        #expect(try await s.photoMetadataReviewTarget(tripID: trip, photoID: a.target.photoID) == a)
        #expect(try await s.photoMetadataSuggestions(tripID: trip).contains(b))
        await #expect(throws: AIPhotoError.invalidContext) {
            try await s.reviewPhotoMetadataSuggestion(a, decision: .apply, placeName: "test", applyLocation: true,
                reportedTime: nil, displayTimeZoneID: "UTC", reason: "No user-selected pin")
        }
        _ = try await s.reviewPhotoMetadataSuggestion(b, decision: .deferReview, placeName: "", applyLocation: false,
            reportedTime: nil, displayTimeZoneID: "UTC", reason: "Possibly separate travelers")
        let pin = try GeoCoordinate(latitude: 1.001, longitude: 0)
        let saved = try await s.reviewPhotoMetadataSuggestion(a, decision: .apply, placeName: "Chosen place", applyLocation: true,
            reportedTime: nil, displayTimeZoneID: "UTC", reason: "Manual comparison", coordinateOverride: pin, radiusMetersOverride: 50)
        let reopened = try LibrarySession.open(at: f.library)
        let snap = try await reopened.snapshot()
        #expect(snap.temporal.locationRevision(for: a.target.photoID)?.manualAnchor?.coordinate == pin)
        #expect(snap.temporal.locationRevision(for: b.target.photoID) == nil)
        #expect(try await reopened.photoMetadataSuggestions(tripID: trip, scope: .simultaneousCameras).isEmpty)
        await #expect(throws: AIPhotoError.staleInput) {
            try await reopened.reviewPhotoMetadataSuggestion(b, decision: .deferReview, placeName: "", applyLocation: false,
                reportedTime: nil, displayTimeZoneID: "UTC", reason: "Outdated paired comparison")
        }
        _ = try await reopened.restorePhotoMetadataReview(reviewID: saved.id, reason: "Undo synthetic review")
        #expect(try await reopened.photoMetadataSuggestions(tripID: trip, scope: .simultaneousCameras).count == 2)
        #expect(try FileDigest.sha256(of: f.root.appendingPathComponent("Detached/A.jpg")) == origin)
    }

    @Test func missingFixConflictingTieAndLongGapBreakRepeatedCoordinates() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }; let h = PhotoGPSEvidenceTests()
        for (name, minute, lon) in [("start",0,0.0),("near",4,0),("middle",8,0),("target",12,0),
                                     ("missing",7,-1),("tie",8,0.1),("later",50,0),("next",52,0)] {
            _ = try h.photo(f,name+".jpg",time:String(format:"2026:06:14 05:%02d:00", minute),
                coordinate: lon == -1 ? nil : (0.5,lon), camera:"A")
        }
        _ = try h.photo(f,"other.jpg",time:"2026:06:14 05:12:00",coordinate:(0.5,0.04),camera:"B")
        let (s,t) = try await h.trip(f)
        let a = try #require(try await s.photoMetadataSuggestions(tripID:t.trip.id,scope:.simultaneousCameras).first)
        let context = try #require(a.simultaneousContext)
        #expect(context.targetRun == nil && context.comparisonRun == nil)
    }

    @Test func nearbyPositionsOverlappingUncertaintySameModelAndDifferentInstantsStayOut() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }; let h = PhotoGPSEvidenceTests()
        for (minute, lat, model, offset, error) in [
            (1,0.0002,"B","+00:00",0.0), (2,0.0011,"B","+00:00",100.0),
            (3,0.10,"A","+00:00",0.0), (4,0.10,"B","+01:00",0.0)] {
            let stamp = String(format: "2026:06:14 02:%02d:00",minute)
            _ = try h.photo(f,"a-\(minute).jpg",time:stamp,coordinate:(0,0),camera:"A",horizontalError:100)
            _ = try h.photo(f,"b-\(minute).jpg",time:stamp,offset:offset,coordinate:(lat,0),camera:model,horizontalError:error)
        }
        let (s,t) = try await h.trip(f)
        #expect(try await s.photoMetadataSuggestions(tripID: t.trip.id, scope: .simultaneousCameras).isEmpty)
    }

    @Test func manyPhotosAreComparedSideBySideAsOneAtATime() throws {
        // 400 photos: two cameras at the same instants, every third pair far apart.
        let start = Date(timeIntervalSince1970: 1_780_000_000), source = UUID()
        var facts: [UUID: LibrarySession.PhotoSimilarityFacts] = [:]
        for index in 0..<200 {
            for (model, lat) in [("A", 0.0), ("B", index.isMultiple(of: 3) ? 0.05 : 0.0)] {
                let id = UUID(), lon = Double(index) * 0.001
                let metadata = PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: model, lens: nil, width: 10, height: 10,
                                             orientation: 1, latitude: lat, longitude: lon)
                facts[id] = .init(photoID: id, recordSHA256: "", clockRevisionID: nil, locationRevisionID: nil,
                    time: start.addingTimeInterval(Double(index) * 600), timeBasis: .embedded,
                    coordinate: try GeoCoordinate(latitude: lat, longitude: lon), locationBasis: .embedded, placeName: nil,
                    catalogSourceID: source, catalogFolder: "", camera: model, metadata: metadata)
            }
        }
        let timed = facts.values.sorted { $0.time == $1.time ? $0.photoID.uuidString < $1.photoID.uuidString : $0.time! < $1.time! }
        let trip = TravelTrip(id: UUID(), title: "Synthetic", start: start, end: start.addingTimeInterval(200 * 600), timeZoneID: "UTC",
                              photoIDs: [], evidenceSourceIDs: [])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let index = try SimultaneousCameraIndex(facts)
        func compared(_ width: Int) throws -> [PhotoMetadataSuggestion] {
            try LibrarySession.eachPhotoSideBySide(timed, width: width) { index.suggestion(for: $0.photoID, revision: revision) }
        }
        let plain = try compared(1)
        #expect(plain.count == 2 * 67)
        #expect(try compared(4) == plain)
        // The first photo in order whose work fails is the one whose error is thrown.
        struct Failed: Error, Equatable { let at: UUID }
        let failing = Set([timed[150].photoID, timed[390].photoID])
        #expect(throws: Failed(at: timed[150].photoID)) {
            try LibrarySession.eachPhotoSideBySide(timed, width: 4) { fact in
                if failing.contains(fact.photoID) { throw Failed(at: fact.photoID) }
                return nil
            }
        }
    }
}
