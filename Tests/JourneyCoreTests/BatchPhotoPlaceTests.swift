import Foundation
import Testing
@testable import JourneyCore

/// One place given to several photos at once, and the routes worked out again only around them.
struct BatchPhotoPlaceTests {
    @Test func severalPhotosTakeOnePlaceTogetherOrNotAtAll() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let originals = [
            try helper.photo(fixture, "A.jpg"),
            try helper.photo(fixture, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.001)),
            try helper.photo(fixture, "C.jpg", time: "2026:06:14 00:10:00", coordinate: nil)
        ]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let library = try LibrarySession.create(at: fixture.library, title: "Batch place")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos.sorted { $0.filename < $1.filename }
        try #require(photos.count == 3)
        let prior = try await library.setPhotoPlaceAnchor(photoID: photos[1].id, expectedRevisionID: nil,
            placeName: "Earlier synthetic place", coordinate: nil, radiusMeters: nil, reason: "Synthetic earlier record")
        let pin = try GeoCoordinate(latitude: 0, longitude: 0.002)
        // The screen opened before the earlier record: one stale photo saves none of the three.
        await #expect(throws: LibraryError.self) {
            try await library.setPhotoPlaceAnchors(photos.map { ($0.id, nil) }, placeName: "", coordinate: pin,
                radiusMeters: 30, reason: "Synthetic batch")
        }
        var temporal = try await library.snapshot().temporal
        #expect(temporal.locationRevision(for: photos[0].id) == nil && temporal.locationRevision(for: photos[2].id) == nil)
        #expect(temporal.locationRevision(for: photos[1].id)?.id == prior.id)
        // A photo listed twice and an empty list are refused.
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaceAnchors([(photos[0].id, nil), (photos[0].id, nil)], placeName: "", coordinate: pin,
                radiusMeters: nil, reason: "Synthetic batch")
        }
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaceAnchors([], placeName: "", coordinate: pin, radiusMeters: nil, reason: "Synthetic batch")
        }
        let saved = try await library.setPhotoPlaceAnchors(photos.map { ($0.id, $0.id == photos[1].id ? prior.id : nil) },
            placeName: "", coordinate: pin, radiusMeters: 30, reason: "Synthetic batch")
        #expect(saved.map(\.photoID) == photos.map(\.id))
        #expect(saved[1].supersedesID == prior.id && saved[0].supersedesID == nil)
        let reopened = try LibrarySession.open(at: fixture.library)
        temporal = try await reopened.snapshot().temporal
        for photo in photos {
            let anchor = try #require(temporal.locationRevision(for: photo.id)?.manualAnchor)
            #expect(anchor.coordinate == pin && anchor.placeName.isEmpty && anchor.radiusMeters == 30 && anchor.aiExplanation == nil)
        }
        // A pin is not GPS evidence, and the originals are untouched.
        #expect(temporal.points.isEmpty)
        #expect(try originals.map { try FileDigest.sha256(of: $0) } == hashes)
    }

    @Test func aPlaceGivenToTwoPhotosRoutesOnlyTheirMovesAndKeepsEveryOtherRoad() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        // A morning and an evening walk each end at a photo recorded far off the streets; the afternoon
        // walk between them has a reviewed road.
        let originals = [
            try helper.photo(fixture, "M1.jpg"),
            try helper.photo(fixture, "M2.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.01)),
            try helper.photo(fixture, "P1.jpg", time: "2026:06:14 12:00:00", coordinate: (0, 0.002)),
            try helper.photo(fixture, "P2.jpg", time: "2026:06:14 12:05:00", coordinate: (0.002, 0.002)),
            try helper.photo(fixture, "E1.jpg", time: "2026:06:14 18:00:00", coordinate: (0, 0)),
            try helper.photo(fixture, "E2.jpg", time: "2026:06:14 18:05:00", coordinate: (0, 0.012))
        ]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let library = try LibrarySession.create(at: fixture.library, title: "Two photos, one place")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        func photo(_ name: String) throws -> UUID { try #require(photos.first { $0.filename == name }).id }
        let trip = try await library.saveTrip(title: "Batch correction", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86_400 + 600), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let id = trip.trip.id
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let old = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections)
        let afternoon = try #require(old.movements.first { $0.kind == .movement && $0.start >= TripTests.start.addingTimeInterval(12 * 3600)
            && $0.end < TripTests.start.addingTimeInterval(18 * 3600) && $0.pointIDs.count == 2 })
        let stable = try await library.proposeRoadRoute(tripID: id, movementID: afternoon.id,
            datasetID: dataset.id, mode: .walking, maximumSnapDistance: 30)
        let path = try #require(stable.options.first { $0.path.feasibleUnderProfile == true })
        let review = try await library.reviewRoadRoute(proposalID: stable.id, pathID: path.id, reason: "Verified synthetic route")
        let edited: Set<UUID> = [try photo("M2.jpg"), try photo("E2.jpg")]
        // One pin with no name for both, as the place screen saves it for two picked photos.
        _ = try await library.setPhotoPlaceAnchors(edited.map { ($0, nil) }, placeName: "",
            coordinate: GeoCoordinate(latitude: 0, longitude: 0.002), radiusMeters: 20, reason: "Synthetic batch pin")
        // A day scope with the photos is refused, as is a photo outside the trip; nothing is written.
        let days = try TripRecallDay.days(for: trip.trip)
        await #expect(throws: (any Error).self) {
            try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections,
                preservingUnchangedRoadsOutside: days[0], recalculatingPhotos: edited)
        }
        await #expect(throws: (any Error).self) {
            try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, recalculatingPhotos: edited.union([UUID()]))
        }
        let current = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections, recalculatingPhotos: edited)
        #expect(current.id != old.id)
        await #expect(throws: (any Error).self) {
            try await library.prepareRegionalRecallRoadRouting(tripID: id, restrictingTo: days[0], usingPhotos: edited)
        }
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: id, usingPhotos: edited)
        let workspace = try await library.tripWorkspace(tripID: id)
        let scopes = edited.map { Set(PhotoRouteUsage(photoID: $0, in: workspace).intervals.map(\.id)) }
        let union = scopes.reduce(into: Set<UUID>()) { $0.formUnion($1) }
        let selected = Set(plan.assignments.filter { $0.datasetIDs.contains(dataset.id) }.map(\.task.movementID))
        // Only the moves into and out of the two photos are planned, and the moves of each of them are.
        #expect(!selected.isEmpty && selected.isSubset(of: union))
        #expect(scopes.allSatisfy { !selected.isDisjoint(with: $0) })
        let one = try await library.prepareRegionalRecallRoadRouting(tripID: id, usingPhoto: try photo("M2.jpg"))
        #expect(Set(one.assignments.map(\.task.movementID)).isStrictSubset(of: Set(plan.assignments.map(\.task.movementID))))
        // The afternoon's reviewed road goes along with the new analysis, review and all.
        let saved = try await LibrarySession.open(at: fixture.library).routingSnapshot()
        let carried = try #require(saved.proposals.first { $0.carriedFromProposalID == stable.id })
        #expect(carried.analysisID == current.id && carried.options == stable.options)
        #expect(saved.review(for: carried.id)?.carriedFromReviewID == review.id && saved.review(for: carried.id)?.pathID == path.id)
        #expect(!selected.contains(carried.movementID))
        #expect(try originals.map { try FileDigest.sha256(of: $0) } == hashes)
    }
}
