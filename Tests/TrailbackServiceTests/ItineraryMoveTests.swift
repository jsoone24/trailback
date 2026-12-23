import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// 일정에서 옮기기 through the service: the gaps a picked-up photo can land in, landing it at the day's end, undo.
struct ItineraryMoveTests {
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aPhotoLandsAtTheEndOfTheDayAndUndoPutsItBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-move-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<4 {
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
        let open = try await call(service, 3, "trip.open", ["tripID": tripID])
        let day = try #require((((open["result"] as? [String: Any])?["days"]) as? [[String: Any]])?.first?["id"] as? String)

        func order() async throws -> [String] {
            let photos = try await call(service, 20, "day.photos", ["tripID": tripID, "day": day])
            let rows = try #require((photos["result"] as? [String: Any])?["photos"] as? [[String: Any]], "\(photos)")
            return rows.compactMap { $0["photoID"] as? String }
        }
        #expect(try await order() == ids)

        let gaps = try await call(service, 4, "itinerary.gaps", ["tripID": tripID, "day": day, "photoIDs": [ids[0]]])
        let list = try #require((gaps["result"] as? [String: Any])?["gaps"] as? [[String: Any]], "\(gaps)")
        #expect(!list.isEmpty)
        let end = try #require(list.first { $0["place"] as? String == "end" }, "\(list)")
        #expect((end["outcome"] as? String)?.isEmpty == false)
        #expect((end["time"] as? String)?.hasPrefix("≈") == true)

        let landed = try await call(service, 5, "itinerary.land", ["tripID": tripID, "day": day, "photoIDs": [ids[0]], "gapID": try #require(end["id"] as? String)])
        #expect(landed["error"] == nil, "\(landed)")
        let token = try #require((landed["result"] as? [String: Any])?["undoToken"] as? String, "\(landed)")
        #expect(try await order() == Array(ids[1...]) + [ids[0]])

        _ = try await call(service, 6, "edit.undo", ["token": token])
        #expect(try await order() == ids)

        // A gap that is not there is refused.
        let refused = try await call(service, 7, "itinerary.land", ["tripID": tripID, "day": day, "photoIDs": [ids[0]], "gapID": "gap|nowhere"])
        #expect(refused["error"] != nil, "\(refused)")
    }

    @Test func aPhotoLetGoInsideAnOwnersBlockJoinsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-move2-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<4 {
            let file = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 %02d:00:00", 8 + index * 2), offset: "+09:00",
                                   latitude: 35.0, longitude: 135.76).write(to: file)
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
        let open = try await call(service, 3, "trip.open", ["tripID": tripID])
        let day = try #require((((open["result"] as? [String: Any])?["days"]) as? [[String: Any]])?.first?["id"] as? String)
        // The owner's block of the first three photos.
        let made = try await call(service, 4, "journal.makeRun", ["tripID": tripID, "day": day, "firstPhotoID": ids[0], "lastPhotoID": ids[2]])
        #expect(made["error"] == nil, "\(made)")
        let gaps = try await call(service, 5, "itinerary.gaps", ["tripID": tripID, "day": day, "photoIDs": [ids[3]]])
        let list = try #require((gaps["result"] as? [String: Any])?["gaps"] as? [[String: Any]], "\(gaps)")
        let inner = try #require(list.first { $0["kind"] as? String == "inner" && $0["afterPhotoID"] as? String == ids[1] }, "\(list)")
        #expect((inner["outcome"] as? String)?.hasSuffix("에 넣기") == true || (inner["outcome"] as? String)?.contains("묶음") == true, "\(inner)")
        let landed = try await call(service, 6, "itinerary.land", ["tripID": tripID, "day": day, "photoIDs": [ids[3]], "gapID": try #require(inner["id"] as? String)])
        #expect(landed["error"] == nil, "\(landed)")
        let photos = try await call(service, 7, "day.photos", ["tripID": tripID, "day": day])
        let order = try #require((photos["result"] as? [String: Any])?["photos"] as? [[String: Any]]).compactMap { $0["photoID"] as? String }
        #expect(order == [ids[0], ids[3], ids[1], ids[2]], "\(order)")
    }

    @Test func aPhotoMovesToAnotherDayAndBack_andAMoveEndChangesPlace() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-move3-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<3 {
            let file = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 %02d:00:00", 9 + index * 3), offset: "+09:00",
                                   latitude: 35.0 + Double(index) * 0.05, longitude: 135.76).write(to: file)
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
        let saved = try await call(service, 2, "trip.save", ["title": "교토", "start": "2025-11-02", "end": "2025-11-03", "zone": "Asia/Tokyo",
            "photoIDs": ids, "sourceIDs": [String]()])
        let tripID = try #require((saved["result"] as? [String: Any])?["id"] as? String, "\(saved)")
        let open = try await call(service, 3, "trip.open", ["tripID": tripID])
        let days = try #require((((open["result"] as? [String: Any])?["days"]) as? [[String: Any]])?.compactMap { $0["id"] as? String })
        #expect(days.count == 2, "\(days)")

        func rows(_ day: String) async throws -> [[String: Any]] {
            let photos = try await call(service, 20, "day.photos", ["tripID": tripID, "day": day])
            return try #require((photos["result"] as? [String: Any])?["photos"] as? [[String: Any]], "\(photos)")
        }
        #expect(try await rows(days[0]).count == 3)
        let moved = try await call(service, 4, "photo.moveToDay", ["tripID": tripID, "photoIDs": [ids[2]], "day": days[1]])
        #expect(moved["error"] == nil, "\(moved)")
        let token = try #require((moved["result"] as? [String: Any])?["undoToken"] as? String, "\(moved)")
        #expect(try await rows(days[0]).count == 2)
        let there = try await rows(days[1])
        #expect(there.compactMap { $0["photoID"] as? String } == [ids[2]])
        #expect(there.first?["placedElsewhere"] as? Bool == true, "\(there)")
        _ = try await call(service, 5, "edit.undo", ["token": token])
        #expect(try await rows(days[0]).count == 3)
        _ = try await call(service, 6, "photo.moveToDay", ["tripID": tripID, "photoIDs": [ids[2]], "day": days[1]])
        let back = try await call(service, 7, "photo.returnToCaptureDay", ["tripID": tripID, "photoIDs": [ids[2]]])
        #expect(back["error"] == nil && (back["result"] as? [String: Any])?["undoToken"] is String, "\(back)")
        #expect(try await rows(days[0]).count == 3)

        // A move's arrival end: the photo the move reaches goes to the place chosen, under its name, in one undo step.
        let params: [String: Any] = ["tripID": tripID, "side": "end", "rowKey": "hop@\(days[0])",
            "start": "2025-11-02T01:00:00Z", "end": "2025-11-02T02:30:00Z", "leaving": [ids[0]], "arriving": [ids[1]],
            "place": ["latitude": 35.2, "longitude": 135.9, "name": "새 장소"]]
        let target = try await call(service, 8, "hop.endTarget", params)
        #expect((target["result"] as? [String: Any])?["photoID"] as? String == ids[1], "\(target)")
        let changed = try await call(service, 9, "hop.endChange", params)
        #expect(changed["error"] == nil, "\(changed)")
        let place = try await rows(days[0]).first { $0["photoID"] as? String == ids[1] }
        #expect(abs((place?["latitude"] as? Double ?? 0) - 35.2) < 0.001, "\(String(describing: place))")
        let undone = try await call(service, 10, "edit.undo", ["token": try #require((changed["result"] as? [String: Any])?["undoToken"] as? String)])
        #expect(undone["error"] == nil, "\(undone)")
        let unplaced = try await rows(days[0]).first { $0["photoID"] as? String == ids[1] }
        #expect(abs((unplaced?["latitude"] as? Double ?? 0) - 35.2) > 0.01, "\(String(describing: unplaced))")
    }
}
