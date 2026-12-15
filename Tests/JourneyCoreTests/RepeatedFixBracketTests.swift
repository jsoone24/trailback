import Foundation
import Testing
@testable import JourneyCore

struct RepeatedFixBracketTests {
    enum Case: CaseIterable { case stationary, moving, tieConflict, multipleStreams, separateFolders, correctedAnchor, lateAnchor, indistinctGPS }
    @Test(arguments: Case.allCases) func independentlyTimedBracket(_ scenario: Case) async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        func photo(_ name: String, _ stamp: String, _ model: String, _ lat: Double, _ offset: String = "+00:00") throws {
            _ = try helper.photo(f, name + ".jpg", time: "2026:06:14 " + stamp, offset: offset, coordinate: (lat, 0), camera: model)
        }
        for (name, stamp) in [("start","05:00:00"),("target","05:05:00"),("last","05:12:00")] {
            try photo(name, stamp, "Camera A", 2)
        }
        let other = scenario == .indistinctGPS ? 2.001 : 1.0
        try photo("before","14:04:58","Camera B",other,"+09:00")
        try photo("after",scenario == .lateAnchor ? "14:07:01" : "14:05:02","Camera B",
                  scenario == .moving ? other + 0.0008 : other,"+09:00")
        if scenario == .tieConflict { try photo("alsoBefore","14:04:58","Camera B",3,"+09:00") }
        if scenario == .multipleStreams { try photo("third","05:05:01","Camera C",3) }
        if scenario == .separateFolders {
            let folder = f.source.appendingPathComponent("Elsewhere")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: f.source.appendingPathComponent("after.jpg"), to: folder.appendingPathComponent("after.jpg"))
        }
        let (s, rev) = try await helper.trip(f); let trip = rev.trip.id
        let records = try await s.snapshot().photos
        let target = try #require(records.first { $0.filename == "target.jpg" })
        let after = try #require(records.first { $0.filename == "after.jpg" })
        if scenario == .correctedAnchor {
            _ = try await s.correctClock(photoIDs: [after.id], parameters: ClockParameters(timeZoneID: "Asia/Tokyo"), reason: "Synthetic clock edit")
        }
        let analysis = scenario == .stationary ? try await s.analyzeTrip(tripID: trip, photoEvidence: .exifGPSAndCorrections) : nil
        let item = try await s.photoMetadataReviewTarget(tripID: trip, photoID: target.id)
        // The cameras are read together. Camera A repeats one position for twelve minutes while
        // Camera B, seconds before and after the target, is 111 km away. When B's photos agree with
        // each other the target is offered B's position, whichever folder B's photos are in and
        // whether or not B's clock was corrected. When the other cameras disagree among themselves,
        // or B is within GPS noise of A, nothing is proposed.
        switch scenario {
        case .tieConflict, .multipleStreams, .indistinctGPS, .lateAnchor:
            // lateAnchor: Camera B also repeats one position for two minutes, so neither camera
            // is a moving witness for the other and nothing is decided.
            #expect(item.proposedCoordinate == nil)
            return
        case .stationary, .moving, .separateFolders, .correctedAnchor:
            #expect(item.method == "frozen-fix-fusion-v1" && item.issue == .suspectLocation)
            #expect(item.references.map { ref in records.first { $0.id == ref.photoID }?.filename } == ["before.jpg","after.jpg"])
            let proposed = try #require(item.proposedCoordinate)
            #expect(abs(proposed.latitude - other) < 0.001 && (item.radiusMeters ?? 0) >= 100)
        }
        guard scenario == .stationary else { return }
        #expect(try await s.photoMetadataSuggestions(tripID: trip).contains(item))
        // The repeated position is no longer routed, so no movement starts or ends at the target.
        let analysisID = try #require(analysis?.id)
        let day = try #require(TripRecallDay.days(for: rev.trip).first { $0.contains(item.target.time!) })
        let metadata = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0.metadata) })
        #expect(try await s.snapshot().temporal.locationRevision(for: target.id) == nil)
        let digest = try FileDigest.sha256(of: f.source.appendingPathComponent("target.jpg"))
        let review = try await s.reviewPhotoMetadataSuggestion(item, decision: .apply, placeName: "함께 있던 장소", applyLocation: true,
            reportedTime: nil, displayTimeZoneID: "UTC", reason: "합성 장면 확인")
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.snapshot().temporal.locationRevision(for: target.id)?.manualAnchor?.coordinate == item.proposedCoordinate)
        #expect(try await reopened.snapshot().temporal.locationRevision(for: after.id) == nil)
        let updated = try await reopened.tripWorkspace(tripID: trip)
        #expect(RouteCameraSequence.review(in: updated, day: day, movementID: nil) { metadata[$0] }.isEmpty)
        _ = try await reopened.restorePhotoMetadataReview(reviewID: review.id, reason: "합성 되돌리기")
        _ = try await reopened.correctClock(photoIDs: [after.id], parameters: ClockParameters(timeZoneID: "Asia/Tokyo"), reason: "근거 변경")
        await #expect(throws: AIPhotoError.staleInput) {
            try await reopened.reviewPhotoMetadataSuggestion(item, decision: .apply, placeName: "old", applyLocation: true, reportedTime: nil,
                displayTimeZoneID: "UTC", reason: "만료된 제안")
        }
        #expect(try FileDigest.sha256(of: f.source.appendingPathComponent("target.jpg")) == digest)
    }
}
