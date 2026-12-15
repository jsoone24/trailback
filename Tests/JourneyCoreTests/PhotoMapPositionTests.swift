import Foundation
import Testing
@testable import JourneyCore

struct PhotoMapPositionTests {
    @Test func embeddedGPSNeedsNeitherImportedTrackNorCaptureTime() throws {
        for dated in [true, false] {
            let photo = photo(latitude: 10.065, longitude: 20.077, dated: dated)
            let result = snapshot().mapPosition(for: photo)
            #expect(result.basis == .embedded)
            #expect(result.coordinate == (try GeoCoordinate(latitude: 10.065, longitude: 20.077)))
            #expect(!result.hasStaleReview && !result.hasStaleProposal)
        }
    }

    @Test func absentPartialInvalidAndNonfiniteGPSStayUnknown() {
        for pair: (Double?, Double?) in [(nil, nil), (10, nil), (nil, 20), (91, 20), (10, 181), (.nan, 20), (10, .infinity)] {
            let result = snapshot().mapPosition(for: photo(latitude: pair.0, longitude: pair.1))
            #expect(result.basis == .unknown)
            #expect(result.coordinate == nil)
        }
    }

    @Test func manualAnchorOverridesGPSIncludingNameOnly() throws {
        let photo = photo(latitude: 10.065, longitude: 20.077)
        for coordinate in [try GeoCoordinate(latitude: 10.07, longitude: 20.08), nil] {
            let anchor = try ManualPhotoAnchor(placeName: "합성 장소", coordinate: coordinate,
                radiusMeters: coordinate == nil ? nil : 100, reason: "합성 검증", originalSHA256: nil)
            let review = revision(photo: photo, anchor: anchor)
            let result = snapshot(reviews: [review]).mapPosition(for: photo)
            #expect(result.basis == .humanAnchor)
            #expect(result.coordinate == coordinate)
        }
    }

    @Test func reviewedEstimateAndRestorationRetainOriginalFallback() {
        let photo = photo(latitude: 10.065, longitude: 20.077)
        let reviewed = revision(photo: photo, estimate: estimate())
        let accepted = snapshot(reviews: [reviewed]).mapPosition(for: photo)
        #expect(accepted.basis == .reviewedEstimate)
        #expect(accepted.coordinate == reviewed.estimate?.coordinate)
        let restored = revision(photo: photo)
        let result = snapshot(reviews: [reviewed, restored]).mapPosition(for: photo)
        #expect(result.basis == .embedded)
        #expect(!result.hasStaleReview)
    }

    @Test func staleReviewFallsBackWithoutShowingOldEstimate() {
        for gps in [true, false] {
            let photo = photo(latitude: gps ? 10.065 : nil, longitude: gps ? 20.077 : nil)
            let clock = ClockRevision(id: UUID(), photoID: photo.id, parameters: nil,
                createdAt: .distantPast, reason: "Restored clock", supersedesID: nil)
            let result = snapshot(clocks: [clock], reviews: [revision(photo: photo, estimate: estimate())]).mapPosition(for: photo)
            #expect(result.hasStaleReview)
            #expect(result.basis == (gps ? .embedded : .unknown))
            #expect(result.coordinate != estimate().coordinate)
        }
    }

    @Test func onlyCurrentSamePhotoAndTimeProposalCanBeDisplayed() throws {
        let photo = photo(latitude: 10.065, longitude: 20.077)
        let corrected = try #require(CameraClock.resolve(photo.metadata).corrected)
        let valid = GeotagProposal(photoID: photo.id, correctedTime: corrected, clockRevisionID: nil, estimate: estimate())
        let result = snapshot().mapPosition(for: photo, proposal: valid)
        #expect(result.basis == .proposal)
        #expect(result.coordinate == valid.estimate.coordinate)
        #expect(!result.hasStaleProposal)
        let wrongPhoto = GeotagProposal(photoID: UUID(), correctedTime: corrected, clockRevisionID: nil, estimate: estimate())
        let foreign = snapshot().mapPosition(for: photo, proposal: wrongPhoto)
        #expect(foreign.basis == .embedded)
        #expect(!foreign.hasStaleProposal)
        let wrongTime = GeotagProposal(photoID: photo.id, correctedTime: corrected.addingTimeInterval(1), clockRevisionID: nil, estimate: estimate())
        let stale = snapshot().mapPosition(for: photo, proposal: wrongTime)
        #expect(stale.basis == .embedded)
        #expect(stale.hasStaleProposal)
        let wrongClock = GeotagProposal(photoID: photo.id, correctedTime: corrected, clockRevisionID: UUID(), estimate: estimate())
        #expect(snapshot().mapPosition(for: photo, proposal: wrongClock).hasStaleProposal)
    }

    @Test func unknownTimeCannotValidateProposalButKeepsGPS() {
        let photo = photo(latitude: 10.065, longitude: 20.077, dated: false)
        let proposal = GeotagProposal(photoID: photo.id, correctedTime: .distantPast, clockRevisionID: nil, estimate: estimate())
        let result = snapshot().mapPosition(for: photo, proposal: proposal)
        #expect(result.basis == .embedded)
        #expect(result.hasStaleProposal)
    }

    private func photo(latitude: Double?, longitude: Double?, dated: Bool = true) -> PhotoRecord {
        PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: "Synthetic.jpg",
            fingerprint: FileFingerprint(bytes: 1, modified: .distantPast),
            metadata: PhotoMetadata(capturedAt: dated ? "2026:06:14 09:00:00" : nil,
                timezoneOffset: dated ? "+09:00" : nil, camera: "Synthetic", lens: nil,
                width: 1, height: 1, orientation: 1, latitude: latitude, longitude: longitude),
            previewIssue: nil, contentDigest: nil)
    }
    private func snapshot(clocks: [ClockRevision] = [], reviews: [PhotoLocationRevision] = []) -> TemporalSnapshot {
        TemporalSnapshot(sources: [], points: [], clockRevisions: clocks, locationRevisions: reviews, intervals: [])
    }
    private func estimate() -> LocationEstimate {
        LocationEstimate(coordinate: try! GeoCoordinate(latitude: 11, longitude: 20), kind: .recorded,
            sourceID: UUID(), evidencePointIDs: [], radiusMeters: 25, method: "synthetic", assumptions: nil)
    }
    private func revision(photo: PhotoRecord, estimate: LocationEstimate? = nil, anchor: ManualPhotoAnchor? = nil) -> PhotoLocationRevision {
        PhotoLocationRevision(id: UUID(), photoID: photo.id, estimate: estimate, correctedTime: nil,
            clockRevisionID: nil, createdAt: .distantPast, reason: "Synthetic", supersedesID: nil, manualAnchor: anchor)
    }
}
