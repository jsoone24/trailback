import Foundation
import Testing
@testable import JourneyCore

struct RecordingTimeZoneSuggestionsTests {
    func photo(time: String?, offset: String?, camera: String?, coordinate: GeoCoordinate? = nil) -> PhotoRecord {
        .init(id: UUID(), sourceID: UUID(), relativePath: "Synthetic/2026-06-25.jpg", fingerprint: .init(bytes: 100, modified: Date(timeIntervalSince1970: 0)),
            metadata: .init(capturedAt: time, timezoneOffset: offset, camera: camera, lens: nil, width: 10, height: 10, orientation: 1,
                latitude: coordinate?.latitude, longitude: coordinate?.longitude), previewIssue: nil, contentDigest: nil)
    }
    @Test func retainedHomeRecordingClockAndAwayDisplayZoneStaySeparate() throws {
        let position = try GeoCoordinate(latitude: 35.0, longitude: -60.0)
        let target = photo(time: "2026:06:25 10:00:00", offset: nil, camera: "Fujifilm X-T5")
        let reference = photo(time: "2026:06:24 21:01:00", offset: "-04:00", camera: "Phone", coordinate: position)
        let values = try RecordingTimeZoneSuggestions.candidates(photo: target, photos: [target, reference], clockRevisions: [],
            proposedZoneIDs: ["America/Santo_Domingo", "Pacific/Palau"], coordinate: position, trip: nil)
        let first = try #require(values.first)
        #expect(first.parameters.timeZoneID == "Pacific/Palau" && first.nearbyReferencePhotoIDs == [reference.id])
        #expect(first.minimumReferenceTimeDifference == 60)
        #expect(first.reviewReceipt(for: first.parameters, photoCount: 1)?.contains(reference.id.uuidString) == true)
        #expect(first.reviewReceipt(for: first.parameters, photoCount: 2) == nil)
        #expect(first.reviewReceipt(for: .init(timeZoneID: "UTC"), photoCount: 1) == nil)
        #expect(values.contains { $0.parameters.timeZoneID == "America/Santo_Domingo" && $0.nearbyReferencePhotoIDs.isEmpty })
        #expect(target.metadata.timezoneOffset == nil && target.metadata.capturedAt == "2026:06:25 10:00:00")
    }
    @Test func onlyTripMembersWithIndependentEmbeddedClocksSupportAutomaticComparison() throws {
        let point = try GeoCoordinate(latitude: 35.0, longitude: -60.0)
        let target = photo(time: "2026:06:25 10:00:00", offset: nil, camera: "Camera A", coordinate: point)
        let member = photo(time: "2026:06:24 21:01:00", offset: "-04:00", camera: "Camera B", coordinate: point)
        let unrelated = photo(time: "2026:06:24 21:00:00", offset: "-04:00", camera: "Camera C", coordinate: point)
        let adjusted = photo(time: "2026:06:24 21:00:00", offset: "-04:00", camera: "Camera D", coordinate: point)
        let time = try #require(try CameraClock.resolve(member.metadata).corrected)
        let trip = TravelTrip(id: UUID(), title: "Fixture", start: time.addingTimeInterval(-86400),
            end: time.addingTimeInterval(86400), timeZoneID: "America/Santo_Domingo", photoIDs: [target.id, member.id, adjusted.id], evidenceSourceIDs: [])
        let revision = ClockRevision(id: UUID(), photoID: adjusted.id, parameters: .init(timeZoneID: "America/Santo_Domingo"),
            createdAt: time, reason: "synthetic", supersedesID: nil)
        let options = try RecordingTimeZoneSuggestions.candidates(photo: target, photos: [adjusted, unrelated, member, target],
            clockRevisions: [revision], proposedZoneIDs: ["Pacific/Palau", "America/Santo_Domingo"], coordinate: point, trip: trip)
        #expect(options.first?.nearbyReferencePhotoIDs == [member.id])
        #expect(options.first?.minimumReferenceTimeDifference == 60)
        #expect(options.count == 2 && options.last?.nearbyReferencePhotoIDs.isEmpty == true)
    }

    @Test func fallDSTKeepsBothRecordingOccurrencesAndUnknownCameraIsNotIndependentEvidence() throws {
        let position = try GeoCoordinate(latitude: 35.0, longitude: -60.0)
        let target = photo(time: "2026:11:01 01:30:00", offset: nil, camera: "Camera")
        let unknownCamera = photo(time: "2026:11:01 01:30:00", offset: "-04:00", camera: nil, coordinate: position)
        let values = try RecordingTimeZoneSuggestions.candidates(photo: target, photos: [target, unknownCamera], clockRevisions: [],
            proposedZoneIDs: ["America/New_York"], coordinate: position, trip: nil)
        #expect(values.count == 2 && abs(values[0].correctedTime.timeIntervalSince(values[1].correctedTime)) == 3600)
        #expect(values.allSatisfy { $0.nearbyReferencePhotoIDs.isEmpty })
    }
    @Test func nonexistentDSTWallTimeAndMissingEXIFNeverUseFilenameOrTravelPeriodAsTime() throws {
        for recorded in [String?.none, "2026:03:08 02:30:00"] {
            let target = photo(time: recorded, offset: nil, camera: "Camera")
            let values = try RecordingTimeZoneSuggestions.candidates(photo: target, photos: [target], clockRevisions: [],
                proposedZoneIDs: ["America/New_York"], coordinate: nil, trip: nil)
            #expect(values.isEmpty)
        }
    }
}
