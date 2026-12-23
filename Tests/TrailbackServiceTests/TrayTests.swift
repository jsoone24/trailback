import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// 임시 보관함 through the service: put in, listed in trip.open and day.photos, taken out, undone.
struct TrayTests {
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func photosGoInAndOutOfTheTrayAndUndo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-tray-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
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

        func tray() async throws -> [String] {
            let open = try await call(service, 10, "trip.open", ["tripID": tripID])
            return try #require((open["result"] as? [String: Any])?["tray"] as? [String], "\(open)")
        }
        #expect(try await tray().isEmpty)

        let put = try await call(service, 3, "trip.setTray", ["tripID": tripID, "photoIDs": [ids[1], ids[1]], "held": true])
        let token = try #require((put["result"] as? [String: Any])?["undoToken"] as? String, "\(put)")
        #expect(try await tray() == [ids[1]])

        let open = try await call(service, 11, "trip.open", ["tripID": tripID])
        let day = try #require((((open["result"] as? [String: Any])?["days"]) as? [[String: Any]])?.first?["id"] as? String)
        let photos = try await call(service, 12, "day.photos", ["tripID": tripID, "day": day])
        let rows = try #require((photos["result"] as? [String: Any])?["photos"] as? [[String: Any]], "\(photos)")
        #expect(rows.filter { $0["held"] as? Bool == true }.compactMap { $0["photoID"] as? String } == [ids[1]])

        // Putting in a photo already held changes nothing.
        let again = try await call(service, 4, "trip.setTray", ["tripID": tripID, "photoIDs": [ids[1]], "held": true])
        #expect((again["result"] as? [String: Any])?["undoToken"] == nil || (again["result"] as? [String: Any])?["undoToken"] is NSNull)

        _ = try await call(service, 5, "edit.undo", ["token": token])
        #expect(try await tray().isEmpty)

        // No landmark store here: no visits, and an answer to one that is not there is refused.
        let visits = try await call(service, 6, "landmark.visits", ["tripID": tripID])
        #expect(((visits["result"] as? [String: Any])?["visits"] as? [Any])?.isEmpty == true, "\(visits)")
        let refused = try await call(service, 7, "landmark.answer",
                                     ["tripID": tripID, "visitID": UUID().uuidString, "decision": "confirmed"])
        #expect(refused["error"] != nil, "\(refused)")

        // 제안 행: nothing to offer in the synthetic trip, and an answer to a suggestion that is not there is refused.
        let offered = try await call(service, 8, "suggestions.list", ["tripID": tripID])
        #expect(((offered["result"] as? [String: Any])?["suggestions"] as? [Any])?.isEmpty == true, "\(offered)")
        let noSuggestion = try await call(service, 9, "suggestion.accept", ["tripID": tripID, "id": "airport:none"])
        #expect(noSuggestion["error"] != nil, "\(noSuggestion)")
        let none = try await call(service, 10, "suggestions.acceptAll", ["tripID": tripID])
        #expect(none["error"] == nil, "\(none)")

        // 공항 정류장: no flight in the synthetic trip.
        let airStops = try await call(service, 13, "air.stops", ["tripID": tripID])
        #expect(((airStops["result"] as? [String: Any])?["stops"] as? [Any])?.isEmpty == true, "\(airStops)")

        // 사진 묶음: the trip has no journal photo cell here.
        let groups = try await call(service, 14, "journal.groups", ["tripID": tripID])
        #expect(groups["error"] == nil && ((groups["result"] as? [String: Any])?["groups"] as? [Any]) != nil, "\(groups)")

        // 교통망: another source needs its attribution; a file that is not there is refused.
        let noSource = try await call(service, 11, "network.import", ["path": "/nonexistent.osm", "origin": "other"])
        #expect(noSource["error"] != nil, "\(noSource)")
        let noFile = try await call(service, 12, "network.import", ["path": "/nonexistent.osm"])
        #expect(noFile["error"] != nil, "\(noFile)")

        // 위치: a place without a photo, in the itinerary between 10:00 and 11:00 (Tokyo), changed, undone and taken out.
        let stopID = UUID().uuidString
        let stopSaved = try await call(service, 20, "placeStop.save", ["tripID": tripID, "id": stopID, "name": "금각사", "latitude": 35.0394,
            "longitude": 135.7292, "time": "2025-11-02T01:30:00Z"])
        let addToken = try #require((stopSaved["result"] as? [String: Any])?["undoToken"] as? String, "\(stopSaved)")
        func places() async throws -> [[String: Any]] {
            let itinerary = try await call(service, 21, "day.itinerary", ["tripID": tripID, "day": day])
            return try #require((itinerary["result"] as? [String: Any])?["places"] as? [[String: Any]], "\(itinerary)")
        }
        var stopRows = try await places()
        #expect(stopRows.count == 1 && stopRows[0]["title"] as? String == "금각사" && stopRows[0]["localTime"] as? String == "10:30", "\(stopRows)")
        let renamed = try await call(service, 22, "placeStop.save", ["tripID": tripID, "id": stopID, "name": "킨카쿠지"])
        #expect((renamed["result"] as? [String: Any])?["undoToken"] != nil, "\(renamed)")
        stopRows = try await places()
        #expect(stopRows.first?["title"] as? String == "킨카쿠지" && stopRows.first?["timeIsEstimate"] as? Bool == false, "\(stopRows)")
        let undoRename = try #require((renamed["result"] as? [String: Any])?["undoToken"] as? String)
        _ = try await call(service, 23, "edit.undo", ["token": undoRename])
        #expect(try await places().first?["title"] as? String == "금각사")
        let marks = try await call(service, 26, "map.places", ["tripID": tripID])
        #expect(((marks["result"] as? [String: Any])?["marks"] as? [[String: Any]])?.first?["id"] as? String == "stop:\(stopID.lowercased())"
                || ((marks["result"] as? [String: Any])?["marks"] as? [[String: Any]])?.count == 1, "\(marks)")
        _ = try await call(service, 24, "placeStop.remove", ["tripID": tripID, "id": stopID])
        #expect(try await places().isEmpty)
        _ = try await call(service, 25, "edit.undo", ["token": addToken])
        #expect(try await places().isEmpty)

        // 이동 합치기: one join over the photos' time, listed on the day, taken back by undo.
        let joined = try await call(service, 30, "move.join", ["tripID": tripID, "start": "2025-11-02T01:00:00Z", "end": "2025-11-02T03:00:00Z", "apart": false])
        let joinToken = try #require((joined["result"] as? [String: Any])?["undoToken"] as? String, "\(joined)")
        func joins() async throws -> [[String: Any]] {
            let itinerary = try await call(service, 31, "day.itinerary", ["tripID": tripID, "day": day])
            return try #require((itinerary["result"] as? [String: Any])?["moveJoins"] as? [[String: Any]], "\(itinerary)")
        }
        #expect(try await joins().first?["kind"] as? String == "join")
        _ = try await call(service, 32, "edit.undo", ["token": joinToken])
        #expect(try await joins().isEmpty)

        // 사진 숨김: day.photos marks it, undo shows it again.
        let hide = try await call(service, 40, "photo.hide", ["tripID": tripID, "photoIDs": [ids[0]], "hidden": true])
        let hideToken = try #require((hide["result"] as? [String: Any])?["undoToken"] as? String, "\(hide)")
        func hiddenIDs() async throws -> [String] {
            let result = try await call(service, 41, "day.photos", ["tripID": tripID, "day": day])
            let rows = try #require((result["result"] as? [String: Any])?["photos"] as? [[String: Any]])
            return rows.filter { $0["hidden"] as? Bool == true }.compactMap { $0["photoID"] as? String }
        }
        #expect(try await hiddenIDs() == [ids[0]])
        _ = try await call(service, 42, "edit.undo", ["token": hideToken])
        #expect(try await hiddenIDs().isEmpty)

        // 받은 사진: an ordinary photo has no estimate to decide on.
        let info = try await call(service, 50, "photo.info", ["photoID": ids[0]])
        #expect((info["result"] as? [String: Any])?.keys.contains("received") == false || (info["result"] as? [String: Any])?["received"] is NSNull, "\(info)")
        let decided = try await call(service, 51, "photo.decideEstimate", ["tripID": tripID, "photoID": ids[0], "decision": "confirm"])
        #expect(decided["error"] != nil, "\(decided)")
    }
}
