import Foundation
import Testing
@testable import JourneyCore

struct CoincidentPhotoWaypointTests {
    @Test(arguments: ["exact", "conflict", "sameBytes", "camera", "folder", "nearby"])
    func distinctPhotosAreOnlyConsolidatedAfterExplicitReanalysis(variant: String) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let mid = "2026:06:14 10:01:00"
        _ = try f.photo("start.jpg", wallTime: "2026:06:14 10:00:00", longitudeEast: 1)
        _ = try f.photo("a.jpg", wallTime: mid, longitudeEast: 1.001)
        _ = try f.photo(variant == "folder" ? "elsewhere/b.jpg" : "b.jpg",
            orientation: variant == "sameBytes" ? 1 : 3, camera: variant == "camera" ? "Other" : "X-T5",
            wallTime: mid, longitudeEast: variant == "nearby" ? 1.00102 : 1.001)
        if variant == "conflict" { _ = try f.photo("c.jpg", wallTime: mid, longitudeEast: 1.015) }
        _ = try f.photo("end.jpg", wallTime: "2026:06:14 10:02:00", longitudeEast: 1.002)
        let s = try LibrarySession.create(at: f.library, title: "Distinct exposures")
        _ = try await s.reference(folder: f.source, minimumAge: 0)
        let photos = try await s.snapshot().photos
        if variant == "nearby" {
            let middle = photos.filter { $0.metadata.capturedAt == mid }
            #expect(Set(middle.compactMap(\.metadata.longitude)).count == 2)
        }
        let trip = try await s.saveTrip(title: "Travel", start: Date(timeIntervalSince1970: 1781308800),
            end: Date(timeIntervalSince1970: 1781568000), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let original = try await s.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
        // Photos of the same second at one place are one stop; only a position far away is a conflict.
        #expect(original.coincidentPhotoWaypoints == nil)
        #expect(original.movements.contains { $0.kind == .gap && $0.start == $0.end } == (variant == "conflict"))
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id).isAnalysisStale == false)
        #expect(try await reopened.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections).id == original.id)
        let result = try await reopened.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections, groupCoincidentPhotos: true)
        if variant != "exact" { #expect(result.id == original.id); return }
        let group = try #require(result.coincidentPhotoWaypoints?.first)
        #expect(group.members.map(\.photoID) == photos.filter { ["a.jpg","b.jpg"].contains($0.filename) }.sorted { $0.filename < $1.filename }.map(\.id))
        let workspace = try await reopened.tripWorkspace(tripID: trip.trip.id)
        let representative = PhotoRouteUsage(photoID: group.members[0].photoID, in: workspace)
        let sibling = PhotoRouteUsage(photoID: group.members[1].photoID, in: workspace)
        #expect(representative.intervals.map(\.id) == result.movements.map(\.id))
        #expect(representative.intervals.first?.sharedWaypoint == false && sibling.intervals.first?.sharedWaypoint == true)
        #expect(sibling.intervals.map(\.id) == representative.intervals.map(\.id) && sibling.intervals.first?.position == .middle)
        #expect(result.movements.count == 1 && result.movements.first?.pointIDs.count == 3)
        #expect(result.movements.first?.pointIDs.contains(group.members[0].pointID) == true)
        #expect(result.movements.first?.end.timeIntervalSince(result.movements[0].start) == 120)
        #expect(Set(result.observationIDs ?? []) == Set(original.observationIDs ?? []) && result.photos.count == 4)
        #expect(try await reopened.tripWorkspace(tripID: trip.trip.id, analysisID: original.id).analysis == original)
        #expect(try await reopened.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections, groupCoincidentPhotos: true).id == result.id)
    }
}
