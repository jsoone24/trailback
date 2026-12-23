import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// 한 곳으로 모으기 / 나눠 보기 / 앱 판단으로 되돌리기 on a map bundle, through the service.
struct BundleShapeTests {
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func gatherSpreadAndTakeBack() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-bundle-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Eight photos in ten minutes within a few metres of each other.
        for n in 0..<8 {
            let file = folder.appendingPathComponent("IMG_\(n).jpg")
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 10:%02d:00", n), offset: "+09:00",
                                   latitude: 35.0 + Double(n) * 0.000005, longitude: 135.76 + Double(n % 2) * 0.000005).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        }
        let libraryURL = root.appendingPathComponent("B.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "B")
        _ = try await library.reference(folder: folder)
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let service = TrailbackService(resources: resources)
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        let ids = try await library.snapshot().photos.map(\.id.uuidString)
        let saved = try await call(service, 2, "trip.save", ["title": "묶음", "start": "2025-11-02", "end": "2025-11-02", "zone": "Asia/Tokyo",
                                                              "photoIDs": ids, "sourceIDs": [String]()])
        let tripID = try #require((saved["result"] as? [String: Any])?["id"] as? String, "\(saved)")
        let opened = try await call(service, 3, "trip.open", ["tripID": tripID])
        let dayID = try #require(((opened["result"] as? [String: Any])?["days"] as? [[String: Any]])?.first?["id"] as? String)
        let viewport: [String: Any] = ["latitude": 35.0, "longitude": 135.76, "latitudeSpan": 0.02, "longitudeSpan": 0.02, "width": 800, "height": 600]
        func bundle() async throws -> [String: Any] {
            let reply = try await call(service, 10, "map.photoGroups", ["tripID": tripID, "day": dayID, "viewport": viewport])
            let groups = try #require((reply["result"] as? [String: Any])?["groups"] as? [[String: Any]], "\(reply)")
            return try #require(groups.first { $0["bundleID"] != nil }, "\(groups)")
        }
        let first = try await bundle()
        var bundleID = try #require(first["bundleID"] as? String)
        #expect(first["bundleChange"] as? String == "spread", "Photos kept to one place show as one icon, so 나눠 보기 is offered: \(first)")
        #expect(first["bundleCanReset"] as? Bool == false)

        let spread = try await call(service, 11, "map.setBundleShape", ["tripID": tripID, "day": dayID, "bundleID": bundleID, "choice": "spread"])
        #expect(spread["error"] == nil, "\(spread)")
        let afterSpread = try await bundle()
        #expect(afterSpread["bundleChange"] as? String == "gather")
        #expect(afterSpread["bundleCanReset"] as? Bool == true)
        // The app's own group became a block of the owner's: its id is "owner:<block>" from now on.
        bundleID = try #require(afterSpread["bundleID"] as? String)
        #expect(bundleID.hasPrefix("owner:"), "\(bundleID)")
        #expect((afterSpread["photoIDs"] as? [String])?.count ?? 0 >= 1)

        let gather = try await call(service, 12, "map.setBundleShape", ["tripID": tripID, "day": dayID, "bundleID": bundleID, "choice": "gather"])
        #expect(gather["error"] == nil, "\(gather)")
        let afterGather = try await bundle()
        #expect(afterGather["bundleChange"] as? String == "spread")
        #expect(afterGather["bundleCanReset"] as? Bool == true)

        let reset = try await call(service, 13, "map.setBundleShape", ["tripID": tripID, "day": dayID, "bundleID": bundleID, "choice": "app"])
        #expect(reset["error"] == nil, "\(reset)")
        #expect(try await bundle()["bundleCanReset"] as? Bool == false)

        let undoToken = try #require(((reset["result"] as? [String: Any])?["undoToken"]) as? String)
        _ = try await call(service, 14, "edit.undo", ["token": undoToken])
        #expect(try await bundle()["bundleCanReset"] as? Bool == true, "Undo puts the owner's choice back")

        let bad = try await call(service, 15, "map.setBundleShape", ["tripID": tripID, "day": dayID, "bundleID": bundleID, "choice": "nope"])
        #expect(bad["error"] != nil)
    }
}

struct ErrorTextTests {
    @Test func aCoreErrorCarriesTheMacsTechnicalText() async throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let service = TrailbackService(resources: resources)
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).trailback").path
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "library.open", "params": ["path": missing]])
        let reply = try #require(await service.handle(request))
        let error = try #require((try JSONSerialization.jsonObject(with: reply) as? [String: Any])?["error"] as? [String: Any], "\(String(decoding: reply, as: UTF8.self))")
        let data = try #require(error["data"] as? [String: String])
        #expect(data["kind"] != nil)
        #expect(error["message"] as? String != nil)
        if data["kind"] == "core" { #expect(data["technical"]?.isEmpty == false, "\(data)") }
    }
}
