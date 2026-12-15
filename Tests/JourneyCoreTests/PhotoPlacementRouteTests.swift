import Foundation
import Testing
@testable import JourneyCore

struct PhotoPlacementRouteTests {
    /// A reading that jumps three kilometres for one minute is set aside and moved by the app: it
    /// shapes the route at the estimate as an inferred position, kept as an automatic location
    /// revision with its rule and witnesses. The owner's decision wins: trusted, it shapes the route
    /// where it was recorded and the automatic revision is withdrawn; confirmed, it is a decided
    /// place at the estimate; back to the default, the app moves it again.
    @Test func placementDecisionsReachTheAnalysisAndAreReversible() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        let urls = [try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (-10.5000, 21.50), camera: "Phone"),
            try h.photo(f, "Spike.jpg", time: "2026:06:14 10:01:00", coordinate: (-10.4730, 21.50), camera: "Phone"),
            try h.photo(f, "C.jpg", time: "2026:06:14 10:02:00", coordinate: (-10.4998, 21.50), camera: "Phone")]
        let originals = try urls.map { try Data(contentsOf: $0) }
        let (s, trip) = try await h.trip(f)
        let tripID = trip.trip.id
        let spike = try #require(try await s.snapshot().photos.first { $0.filename == "Spike.jpg" })
        func spikePoint() async throws -> TrackObservation? {
            try await s.tripWorkspace(tripID: tripID).observations.first { $0.recallPhotoID == spike.id }
        }
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let automatic = try #require(try await spikePoint())
        #expect(automatic.origin == .automaticPhotoPlace && abs(automatic.coordinate.latitude + 10.4999) < 0.001)
        let photos = try await s.snapshot().photos
        let witnesses = Set(photos.filter { $0.filename != "Spike.jpg" }.map(\.id))
        let revision = try #require(try await s.automaticPhotoPlacements(tripID: tripID)[spike.id])
        #expect(revision.rule == .singleJump && Set(revision.witnessPhotoIDs) == witnesses && abs(revision.recorded.latitude + 10.4730) < 1e-6)
        #expect(!revision.explanation.isEmpty && revision.supersedesID == nil)
        // Analysing again with nothing changed adds no revision.
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        #expect(try await s.automaticPhotoPlacementHistory(tripID: tripID).count == 1)

        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: .recorded)
        #expect(try await s.tripWorkspace(tripID: tripID).isAnalysisStale)
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let recorded = try #require(try await spikePoint())
        #expect(recorded.origin == .photoGPS && abs(recorded.coordinate.latitude + 10.4730) < 1e-6)
        #expect(try await s.automaticPhotoPlacements(tripID: tripID).isEmpty)
        let withdrawn = try #require(try await s.automaticPhotoPlacementHistory(tripID: tripID).last)
        #expect(withdrawn.placed == nil && withdrawn.supersedesID == revision.id)

        try await Task.sleep(for: .milliseconds(5))
        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: .confirmed)
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let confirmed = try #require(try await spikePoint())
        #expect(confirmed.origin == .humanPhotoPlace && abs(confirmed.coordinate.latitude + 10.4730) > 0.01)
        #expect(try await !s.tripWorkspace(tripID: tripID).isAnalysisStale)

        try await Task.sleep(for: .milliseconds(5))
        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: nil)
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        #expect(try await spikePoint()?.origin == .automaticPhotoPlace)
        #expect(try await s.automaticPhotoPlacements(tripID: tripID)[spike.id]?.rule == .singleJump)

        // Hiding a set-aside photo is only a display decision: it is stored, changes no route input and is reversible.
        try await Task.sleep(for: .milliseconds(5))
        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: .hidden)
        #expect(try await s.photoPlacementChoices(tripID: tripID)[spike.id] == .hidden)
        #expect(try await !s.tripWorkspace(tripID: tripID).isAnalysisStale)
        #expect(try await s.tripWorkspace(tripID: tripID).revision.trip.photoIDs.contains(spike.id))
        try await Task.sleep(for: .milliseconds(5))
        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: nil)
        #expect(try await s.photoPlacementChoices(tripID: tripID)[spike.id] == .estimate)
        #expect(try urls.map { try Data(contentsOf: $0) } == originals)
    }

    /// With a 장소 수정 pin elsewhere in the trip the composite bundle is built: a set-aside reading
    /// is routed at the app's estimate as an automatic position, a confirmed estimate is routed where the map pin is drawn, and a
    /// confirmed photo without GPS is routed at its estimate. Going back to the default undoes both.
    @Test func confirmedEstimatesReachTheAnalysisNextToManualPins() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        let urls = [try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (-10.5000, 21.50), camera: "Phone"),
            try h.photo(f, "Spike.jpg", time: "2026:06:14 10:01:00", coordinate: (-10.4730, 21.50), camera: "Phone"),
            try h.photo(f, "C.jpg", time: "2026:06:14 10:02:00", coordinate: (-10.4998, 21.50), camera: "Phone"),
            try h.photo(f, "NoGPS.jpg", time: "2026:06:14 10:03:00", coordinate: nil, camera: "Phone"),
            try h.photo(f, "Pinned.jpg", time: "2026:06:14 10:20:00", coordinate: (-10.4950, 21.50), camera: "Phone")]
        let originals = try urls.map { try Data(contentsOf: $0) }
        let (s, trip) = try await h.trip(f)
        let tripID = trip.trip.id
        let photos = try await s.snapshot().photos
        let spike = try #require(photos.first { $0.filename == "Spike.jpg" })
        let unlocated = try #require(photos.first { $0.filename == "NoGPS.jpg" })
        let pinned = try #require(photos.first { $0.filename == "Pinned.jpg" })
        _ = try await s.setPhotoPlaceAnchor(photoID: pinned.id, expectedRevisionID: nil, placeName: "Synthetic place",
            coordinate: try GeoCoordinate(latitude: -10.4940, longitude: 21.50), radiusMeters: 50, reason: "Synthetic correction")
        func point(_ id: UUID) async throws -> TrackObservation? {
            try await s.tripWorkspace(tripID: tripID).observations.first { $0.recallPhotoID == id }
        }
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        #expect(try await point(pinned.id)?.origin == .humanPhotoPlace)
        let automatic = try #require(try await point(spike.id))
        #expect(automatic.origin == .automaticPhotoPlace && abs(automatic.coordinate.latitude + 10.4999) < 0.001)
        #expect(try await s.automaticPhotoPlacements(tripID: tripID)[spike.id] != nil)
        #expect(try await point(unlocated.id) == nil)

        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: .confirmed)
        try await s.choosePhotoPlacement(tripID: tripID, photoID: unlocated.id, choice: .confirmed)
        #expect(try await s.tripWorkspace(tripID: tripID).isAnalysisStale)
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        let confirmed = try #require(try await point(spike.id))
        #expect(confirmed.origin == .humanPhotoPlace && abs(confirmed.coordinate.latitude + 10.4999) < 0.001)
        let placed = try #require(try await point(unlocated.id))
        #expect(placed.origin == .humanPhotoPlace && abs(placed.coordinate.latitude + 10.4998) < 0.001)
        #expect(try await point(pinned.id)?.origin == .humanPhotoPlace)
        #expect(try await !s.tripWorkspace(tripID: tripID).isAnalysisStale)

        try await Task.sleep(for: .milliseconds(5))
        try await s.choosePhotoPlacement(tripID: tripID, photoID: spike.id, choice: nil)
        try await s.choosePhotoPlacement(tripID: tripID, photoID: unlocated.id, choice: nil)
        _ = try await s.analyzeTrip(tripID: tripID, photoEvidence: .exifGPSAndCorrections)
        #expect(try await point(spike.id)?.origin == .automaticPhotoPlace)
        #expect(try await point(unlocated.id) == nil)
        #expect(try urls.map { try Data(contentsOf: $0) } == originals)
    }

    @Test func unsavedPreviewsFollowTheirHopWhenThePlanChanges() throws {
        let movement = UUID(), other = UUID(), first = UUID(), second = UUID()
        let start = Date(timeIntervalSince1970: 1_000)
        func point(_ id: UUID) throws -> RecallRouteWaypoint {
            .init(id: id, coordinate: try GeoCoordinate(latitude: 0, longitude: 0), time: start, basis: .sourceObservation)
        }
        func request(_ id: String, _ movement: UUID, stage: UUID?, from: UUID, mode: TravelMode) throws -> RecallOnlineRoadPlan.Request {
            .init(id: id, movementID: movement, stageID: stage, mode: mode, points: [try point(from), try point(UUID())], exclusions: [],
                humanSelectedMode: false, start: start, end: start.addingTimeInterval(60))
        }
        func plan(_ requests: [RecallOnlineRoadPlan.Request]) -> RecallOnlineRoadPlan {
            .init(tripID: UUID(), tripRevisionID: UUID(), analysisID: UUID(), fingerprint: requests.map(\.id).joined(), requests: requests, warnings: [])
        }
        let before = plan([try request("a", movement, stage: UUID(), from: first, mode: .walking),
            try request("b", movement, stage: UUID(), from: second, mode: .road),
            try request("c", other, stage: nil, from: UUID(), mode: .road)])
        // Saving stage "a" makes new stage IDs and request IDs; "c" was removed.
        let after = plan([try request("a2", movement, stage: UUID(), from: first, mode: .rail),
            try request("b2", movement, stage: UUID(), from: second, mode: .road)])
        #expect(after.carrying(["b": TravelMode.cycling, "c": .walking], from: before) == ["b2": .cycling])
    }
}
