import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// 사진 속 장소 and 촬영 시간대 후보 through the service, on synthetic geotagged photos.
struct PhotoDetailsTests {
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func library() async throws -> (root: URL, service: TrailbackService, photoIDs: [String], tripID: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-details-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<3 {
            let file = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 %02d:00:00", 10 + index), offset: "+09:00",
                                   latitude: 35.0 + Double(index) * 0.002, longitude: 135.76).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        }
        let libraryURL = root.appendingPathComponent("Photos.trailback")
        let session = try LibrarySession.create(at: libraryURL, title: "Photos")
        _ = try await session.reference(folder: folder)
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let service = TrailbackService(resources: resources)
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        let ids = try await session.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id.uuidString)
        let saved = try await call(service, 2, "trip.save", ["title": "교토", "start": "2025-11-02", "end": "2025-11-02", "zone": "Asia/Tokyo",
            "photoIDs": ids, "sourceIDs": [String]()])
        let tripID = try #require((saved["result"] as? [String: Any])?["id"] as? String, "\(saved)")
        return (root, service, ids, tripID)
    }

    @Test func aPhotoSubjectIsRecordedListedAndRemoved() async throws {
        let (root, service, ids, _) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let photo = ids[0]
        let none = try #require(try await call(service, 3, "photo.subjects", ["photoID": photo])["result"] as? [String: Any])
        #expect((none["subjects"] as? [Any])?.isEmpty == true)
        #expect(none["line"] == nil)

        let saved = try #require(try await call(service, 4, "photo.recordSubject", ["photoID": photo, "name": "  청수사  "])["result"] as? [String: Any])
        let subjects = try #require(saved["subjects"] as? [[String: Any]])
        #expect(subjects.count == 1 && subjects[0]["name"] as? String == "청수사")
        #expect(saved["line"] as? String == "사진 속 장소: 청수사")
        // Another photo has none.
        let other = try #require(try await call(service, 5, "photo.subjects", ["photoID": ids[1]])["result"] as? [String: Any])
        #expect((other["subjects"] as? [Any])?.isEmpty == true)
        // The same name twice is refused, as on the Mac.
        let twice = try await call(service, 6, "photo.recordSubject", ["photoID": photo, "name": "청수사"])
        #expect(twice["error"] != nil)
        // An empty name too.
        #expect(try await call(service, 7, "photo.recordSubject", ["photoID": photo, "name": "   "])["error"] != nil)
        // A subject without an AI review has no review to read.
        let id = try #require(subjects[0]["id"] as? String)
        #expect(try await call(service, 8, "photo.subjectReview", ["photoID": photo, "subjectID": id])["error"] != nil)

        let removed = try #require(try await call(service, 9, "photo.removeSubject", ["photoID": photo, "subjectID": id])["result"] as? [String: Any])
        #expect((removed["subjects"] as? [Any])?.isEmpty == true)
        #expect(try await call(service, 10, "photo.removeSubject", ["photoID": photo, "subjectID": id])["error"] != nil)
    }

    @Test func recordingZoneCandidatesKeepTheEmbeddedOffsetAndNameTheTripZone() async throws {
        let (root, service, ids, tripID) = try await library()
        defer { try? FileManager.default.removeItem(at: root) }
        let hello = try #require(try await call(service, 20, "hello")["result"] as? [String: Any])
        #expect(hello["timeZonesLoaded"] as? Bool == true, "\(hello)")
        let answer = try await call(service, 3, "photo.timeZoneCandidates", ["photoID": ids[1], "tripID": tripID])
        let result = try #require(answer["result"] as? [String: Any], "\(answer)")
        let candidates = try #require(result["candidates"] as? [[String: Any]])
        #expect(!candidates.isEmpty)
        // The photo's own UTC offset is a candidate, and so is the trip's zone (the same instant here).
        let embedded = try #require(candidates.first { $0["usesEmbeddedOffset"] as? Bool == true })
        #expect(embedded["title"] as? String == "카메라 시각 · 원본 UTC 오프셋 유지")
        #expect((embedded["parameters"] as? [String: Any])?["timeZoneID"] == nil || (embedded["parameters"] as? [String: Any])?["timeZoneID"] is NSNull)
        #expect(embedded["utc"] as? String == "2025-11-02T02:00:00Z")
        #expect((embedded["localReadings"] as? [String])?.first?.contains("Asia/Tokyo") == true, "\(embedded)")
        #expect((embedded["projectedDay"] as? String)?.hasPrefix("기존 일정 기준 1일차") == true, "\(embedded)")
        // Other zones read the same wall clock as another instant.
        let others = candidates.filter { $0["usesEmbeddedOffset"] as? Bool != true }
        #expect(others.allSatisfy { ($0["parameters"] as? [String: Any])?["repeatedTime"] is String })
        // Without a trip there is no day to name.
        let alone = try #require(try await call(service, 4, "photo.timeZoneCandidates", ["photoID": ids[1]])["result"] as? [String: Any])
        let first = try #require((alone["candidates"] as? [[String: Any]])?.first)
        #expect(first["projectedDay"] == nil || first["projectedDay"] is NSNull)
        #expect(try await call(service, 5, "photo.timeZoneCandidates", ["photoID": UUID().uuidString])["error"] != nil)
    }
}
