import Foundation
import Testing
#if canImport(PDFKit)
import PDFKit
#endif
@testable import JourneyCore

struct ManualPhotoAnchorTests {
#if canImport(PDFKit)
    @Test func rememberedPlaceWorksWithoutGPSAndNeverBecomesTrackEvidence() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("Camera.jpg", includeGPS: false)
        let digest = try FileDigest.sha256(of: original)
        let library = try LibrarySession.create(at: fixture.library, title: "Human place")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let trip = try await library.saveTrip(title: "사진만의 여행", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [])
        let journal = try await library.startJournalDay(tripID: trip.trip.id, day: "2026-06-14")
        let named = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil,
            placeName: "호텔 & 산책", coordinate: nil, radiusMeters: nil, reason: "직접 쓴 합성 검증 메모")
        var workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.photos[0].coordinate == nil && workspace.photos[0].manualAnchor?.placeName == "호텔 & 산책")
        #expect(workspace.photos[0].locationBasis == .humanAnchor)
        let saved = try await library.journalWorkspace(journalID: journal.day.id)
        #expect(saved.isSourceStale && saved.revision.sources.photos[0].manualAnchor == nil)
        let coordinate = try GeoCoordinate(latitude: 10.123, longitude: 20.456)
        let pinned = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: named.id,
            placeName: "호텔 & 산책", coordinate: coordinate, radiusMeters: 100, reason: "기억을 바탕으로 지도에서 고른 합성 위치")
        _ = try await library.correctClock(photoIDs: [photo.id], parameters: ClockParameters(offsetSeconds: 120), reason: "합성 시계 보정")
        workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.photos[0].coordinate == coordinate && workspace.photos[0].locationRevisionID == pinned.id)
        #expect(try await library.snapshot().temporal.locationIsStale(for: photo.id) == false)
        #expect(try await library.snapshot().temporal.points.isEmpty)
        #expect(try await library.recallMapSnapshot(tripID: trip.trip.id).map.layers.isEmpty)
        let input = try await library.prepareAIPhotoInput(photoID: photo.id, tripID: trip.trip.id)
        #expect(input.context.locationBasis == .humanAnchor && input.context.manualAnchor?.placeName == "호텔 & 산책")
        let sidecar = try await library.exportSidecar(photoID: photo.id, to: fixture.root)
        let xml = try String(contentsOf: sidecar, encoding: .utf8)
        #expect(xml.contains("human-place-anchor") && xml.contains("호텔 &amp; 산책") && !xml.contains("user-accepted-derived-location"))
        #expect(!xml.contains("journey:originalGPSLatitude") && !xml.contains("journey:originalGPSLongitude"))
        #expect(try FileDigest.sha256(of: original) == digest)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.snapshot().temporal.locationRevision(for: photo.id)?.manualAnchor?.coordinate == coordinate)
        let backup = fixture.root.appendingPathComponent("Backup.journeylibrary")
        try await library.backup(to: backup)
        let restored = try LibrarySession.open(at: backup)
        #expect(try await restored.snapshot().temporal.locationRevision(for: photo.id)?.manualAnchor?.placeName == "호텔 & 산책")
        let bookTrip = try await library.saveTrip(title: "사용자 장소 출판", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
            timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [])
        let fresh = try await library.startJournalDay(tripID: bookTrip.trip.id, day: "2026-06-14")
        #expect(fresh.revision.sources.photos.first?.manualAnchor?.placeName == "호텔 & 산책")
        let book = try await library.prepareBook(tripID: bookTrip.trip.id, journalIDs: [fresh.day.id], title: "직접 연결 & ©", layout: .journal, includesMap: true)
        let pdf = try await library.renderBook(book, fontDirectory: BookExportTests().fonts)
        #expect(PDFDocument(data: pdf.data)?.string?.contains("호텔 & 산책") == true)
        #expect(PDFDocument(data: pdf.data)?.string?.contains("직접 연결 & ©") == true)
        #expect(PDFDocument(data: pdf.data)?.string?.contains("확정 아님") == false)
    }
#endif

    @Test func sidecarKeepsOriginalGPSSeparateFromReviewedWorkingCoordinate() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let original = try fixture.photo("GPS.jpg")
        let hash = try FileDigest.sha256(of: original)
        let library = try LibrarySession.create(at: fixture.library, title: "Two coordinate sources")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        _ = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil, placeName: "합성 장소",
            coordinate: .init(latitude: 10.5, longitude: 20.25), radiusMeters: 250, reason: "합성 직접 기록")
        let path = try await library.exportSidecar(photoID: photo.id, to: fixture.root)
        let xml = try String(contentsOf: path, encoding: .utf8)
        #expect(xml.contains("journey:originalGPSLatitude=\"-33.5\"") && xml.contains("journey:originalGPSLongitude=\"151.2\""))
        #expect(xml.contains("exif:GPSLatitude=\"10,30.00000000N\"") && xml.contains("exif:GPSLongitude=\"20,15.00000000E\""))
        #expect(xml.contains("human-association-not-sensor-GPS") && xml.contains("journey:radiusMeters=\"250.0\""))
        #expect(try FileDigest.sha256(of: original) == hash)
    }

    @Test func editsAreGuardedReversibleAndOldPayloadsRemainReadable() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("GPS.jpg")
        let library = try LibrarySession.create(at: fixture.library, title: "Restore")
        _ = try await library.reference(folder: fixture.source)
        let photo = try #require(try await library.snapshot().photos.first)
        let first = try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil,
            placeName: "이름만 아는 장소", coordinate: nil, radiusMeters: nil, reason: "합성 직접 기록")
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: nil, placeName: "이전 화면", coordinate: nil, radiusMeters: nil, reason: "오래된 편집")
        }
        for radius in [-1.0, .nan, .infinity] {
            await #expect(throws: (any Error).self) {
                try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: first.id,
                    placeName: "잘못된 범위", coordinate: GeoCoordinate(latitude: 0, longitude: 0), radiusMeters: radius, reason: "합성 검증")
            }
        }
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: first.id,
                placeName: " ", coordinate: nil, radiusMeters: nil, reason: "합성 검증")
        }
        let invalidCoordinate = try JSONDecoder().decode(GeoCoordinate.self, from: Data("{\"latitude\":999,\"longitude\":0}".utf8))
        await #expect(throws: (any Error).self) {
            try await library.setPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: first.id,
                placeName: "좌표 검증", coordinate: invalidCoordinate, radiusMeters: nil, reason: "합성 검증")
        }
        _ = try await library.clearPhotoPlaceAnchor(photoID: photo.id, expectedRevisionID: first.id)
        let state = try await library.snapshot()
        #expect(state.temporal.locationRevisions.count == 2 && state.temporal.locationRevision(for: photo.id)?.manualAnchor == nil)
        let payload = try JSONEncoder().encode(state.temporal.locationRevisions[1])
        var legacy = try #require(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        legacy.removeValue(forKey: "manualAnchor")
        #expect(try JSONDecoder().decode(PhotoLocationRevision.self, from: JSONSerialization.data(withJSONObject: legacy)).manualAnchor == nil)
    }
}
