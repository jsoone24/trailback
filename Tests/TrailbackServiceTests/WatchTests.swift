import Foundation
#if os(Windows)
import ucrt
#endif
import Testing
import JourneyCore
@testable import TrailbackService

/// 새 사진 자동 추가: a folder turned on picks up a photo that appears later, tells the screen, and is remembered per library.
struct WatchTests {
    private final class Notes: @unchecked Sendable {
        private let lock = NSLock(); private var items: [(String, [String: Any])] = []
        func add(_ data: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let method = object["method"] as? String else { return }
            lock.withLock { items.append((method, object["params"] as? [String: Any] ?? [:])) }
        }
        func first(_ method: String) -> [String: Any]? { lock.withLock { items.first { $0.0 == method }?.1 } }
    }
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aFolderTurnedOnTakesInANewPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-watch-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #if os(Windows)
        _putenv_s("TRAILBACKD_STATE_DIR", root.appendingPathComponent("state").path)
        #else
        #if os(Windows)
        _putenv_s("TRAILBACKD_STATE_DIR", root.appendingPathComponent("state").path)
        #else
        setenv("TRAILBACKD_STATE_DIR", root.appendingPathComponent("state").path, 1)
        #endif
        #endif
        func add(_ name: String, hour: Int) throws {
            let file = folder.appendingPathComponent(name)
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 %02d:00:00", hour), offset: "+09:00", latitude: 35.0 + Double(hour) * 0.002, longitude: 135.76).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        }
        try add("IMG_0001.jpg", hour: 10)
        let libraryURL = root.appendingPathComponent("Watch.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Watch")
        #expect(try await library.reference(folder: folder).imported == 1)
        let notes = Notes()
        let service = TrailbackService(resources: nil, notify: { notes.add($0) })
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let sourceID = try #require(try await library.snapshot().sources.first?.id.uuidString)
        let off = try #require(try await call(service, 2, "sources.watchStatus")["result"] as? [String: Any])
        #expect((off["statuses"] as? [Any])?.isEmpty == true, "\(off)")
        let on = try #require(try await call(service, 3, "sources.watch", ["sourceID": sourceID, "enabled": true])["result"] as? [String: Any], "turning on")
        #expect((on["statuses"] as? [[String: Any]])?.first?["sourceID"] as? String == sourceID, "\(on)")
        try add("IMG_0002.jpg", hour: 11)
        // The folder is looked at every few seconds and a file must be quiet for a while before it is read.
        for _ in 0..<1200 {
            if notes.first("photos.arrived") != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let arrived = try #require(notes.first("photos.arrived"), "no photo arrived")
        #expect(arrived["added"] as? Int ?? 0 >= 1, "\(arrived)")
        #expect(try await library.snapshot().photos.count == 2)
        // Turned off again, the folder is forgotten.
        let gone = try #require(try await call(service, 4, "sources.watch", ["sourceID": sourceID, "enabled": false])["result"] as? [String: Any])
        #expect((gone["statuses"] as? [Any])?.isEmpty == true, "\(gone)")
        _ = try await call(service, 5, "library.close")
    }

    @Test func timesWithFractionsAreRead() throws {
        struct Stamp: Decodable { let at: Date }
        for text in ["2025-11-02T02:30:00Z", "2025-11-02T02:30:00.000Z", "2025-11-02T02:30:00.250Z"] {
            let stamp = try RPC.decoder.decode(Stamp.self, from: Data("{\"at\":\"\(text)\"}".utf8))
            #expect(Int(stamp.at.timeIntervalSince1970) == 1_762_050_600, "\(text)")
        }
    }

    @Test func signSuggestionsStartEmptyAndReadingNeedsTheSwitchOn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-signs-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Trip", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = folder.appendingPathComponent("IMG_0001.jpg")
        try PhotoDayTests.jpeg(time: "2025:11:02 10:00:00", offset: "+09:00", latitude: 35.0, longitude: 135.76).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
        let libraryURL = root.appendingPathComponent("Signs.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Signs")
        _ = try await library.reference(folder: folder)
        let service = TrailbackService(resources: nil, notify: { _ in })
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let photoID = try #require(try await library.snapshot().photos.first?.id.uuidString)
        let saved = try #require(try await call(service, 2, "trip.save", ["title": "교토", "start": "2025-11-02", "end": "2025-11-02", "zone": "Asia/Tokyo",
            "photoIDs": [photoID], "sourceIDs": [String]()])["result"] as? [String: Any])
        let tripID = try #require(saved["id"] as? String)
        let none = try #require(try await call(service, 3, "signs.suggestions", ["tripID": tripID])["result"] as? [String: Any])
        #expect((none["suggestions"] as? [Any])?.isEmpty == true, "\(none)")
        // 이름 바꾸기 on a block named only by its photos puts a 위치 at its start, where its photo is.
        let renamed = try await call(service, 8, "block.rename", ["tripID": tripID, "name": "교토역", "photoID": photoID, "start": "2025-11-02T01:00:00Z"])
        #expect(renamed["result"] != nil, "\(renamed)")
        _ = try await call(service, 9, "trip.open", ["tripID": tripID])
        let day = try #require(try await call(service, 10, "day.itinerary", ["tripID": tripID, "day": "2025-11-02"])["result"] as? [String: Any])
        #expect((day["places"] as? [[String: Any]] ?? []).contains { $0["name"] as? String == "교토역" }, "the new 위치 is in the day: \(day)")
        let missing = try await call(service, 4, "signs.accept", ["tripID": tripID, "photoID": photoID])
        #expect(((missing["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "notFound", "\(missing)")
    }

    @Test func idleReadingCanBePausedAndResumed() async throws {
        let service = TrailbackService(resources: nil, notify: { _ in })
        let off = try #require(try await call(service, 1, "scenes.setIdle", ["on": false])["result"] as? [String: Any])
        #expect(off["idleReading"] as? Bool == false && off["running"] as? Bool == false, "\(off)")
        let paused = try #require(try await call(service, 2, "scenes.pause")["result"] as? [String: Any])
        #expect(paused["paused"] as? Bool == true && paused["running"] as? Bool == false, "\(paused)")
        let resumed = try #require(try await call(service, 3, "scenes.resume")["result"] as? [String: Any])
        #expect(resumed["paused"] as? Bool == false && resumed["running"] as? Bool == false, "\(resumed)")
        let status = try #require(try await call(service, 4, "scenes.status")["result"] as? [String: Any])
        #expect(status["activity"] as? String == "", "\(status)")
    }

    @Test func roadChoicesAreRememberedPerTripAndShowNothingWithoutAFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-roadfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Road.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Road")
        let service = TrailbackService(resources: nil, notify: { _ in })
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        let datasets = try #require(try await call(service, 2, "roadFile.datasets")["result"] as? [Any])
        #expect(datasets.isEmpty)
        let trip = UUID().uuidString
        let bad = try await call(service, 3, "roadFile.setChoices", ["tripID": trip, "choices": [["dataset": UUID().uuidString, "digest": "x", "mode": "flying"]]])
        #expect(bad["error"] != nil, "\(bad)")
        let choice: [String: Any] = ["dataset": UUID().uuidString, "digest": "abc", "mode": "walking"]
        let saved = try #require(try await call(service, 4, "roadFile.setChoices", ["tripID": trip, "choices": [choice, choice]])["result"] as? [Any])
        #expect(saved.count == 1)
        let again = try #require(try await call(service, 5, "roadFile.choices", ["tripID": trip])["result"] as? [Any])
        #expect(again.count == 1)
        _ = try await call(service, 6, "roadFile.setChoices", ["tripID": trip, "choices": []])
        let cleared = try #require(try await call(service, 7, "roadFile.choices", ["tripID": trip])["result"] as? [Any])
        #expect(cleared.isEmpty)
    }

    @Test func journalAttachmentsAreStoredAndFoundAgain() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-attach-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Attach.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Attach")
        let file = root.appendingPathComponent("영수증.pdf")
        try Data("%PDF-1.4".utf8).write(to: file)
        let service = TrailbackService(resources: nil, notify: { _ in })
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        let blob: [String: Any] = ["base64": Data([1, 2, 3]).base64EncodedString(), "ext": "png", "name": "화면"]
        let made = try #require(try await call(service, 2, "journal.attach",
            ["files": [file.path, root.appendingPathComponent("없음.exe").path], "blobs": [blob]])["result"] as? [String: Any])
        let markdown = try #require(made["markdown"] as? [String])
        #expect(markdown.count == 2 && markdown[0].hasPrefix("[영수증.pdf]") && markdown[1].hasPrefix("![화면]"), "\(made)")
        #expect((made["errors"] as? [String])?.count == 1, "\(made)")
        let id = try #require(markdown[0].split(separator: ":").last.map { String($0.dropLast()) })
        let found = try #require(try await call(service, 3, "journal.attachment", ["id": id])["result"] as? [String: Any])
        #expect(found["path"] as? String != nil, "\(found)")
        let missing = try #require(try await call(service, 4, "journal.attachment", ["id": "../x.png"])["result"] as? [String: Any])
        #expect(missing["path"] == nil || missing["path"] is NSNull, "\(missing)")
        let doubts = try #require(try await call(service, 5, "clock.doubts", ["tripID": UUID().uuidString])["result"] as? [String: Any])
        #expect((doubts["doubts"] as? [Any])?.isEmpty == true, "\(doubts)")
    }

    @Test func semanticSearchNeedsReviewedDescriptionsAndAChosenPolicy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-semantic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Semantic.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Semantic")
        let service = TrailbackService(resources: nil, notify: { _ in })
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let policy = try #require(try await call(service, 2, "photos.semanticPolicy")["result"] as? [String: Any])
        #expect(policy["policy"] as? String == "off", "\(policy)")
        let none = try await call(service, 3, "photos.semanticSearch", ["query": "라멘"])
        #expect(((none["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "noDescriptions", "\(none)")
        let photoID = UUID().uuidString
        let panel = try #require(try await call(service, 5, "ai.state", ["photoID": photoID])["result"] as? [String: Any])
        #expect((panel["vision"] as? [String: Any])?["policy"] as? String == "off" && (panel["jobs"] as? [Any])?.isEmpty == true, "\(panel)")
        let read = try await call(service, 6, "ai.readPhoto", ["photoID": photoID])
        #expect(((read["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "policyOff", "\(read)")
        let review = try await call(service, 7, "ai.review", ["resultID": photoID, "decision": "maybe", "text": "x"])
        #expect(((review["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "invalid", "\(review)")
        let bad = try await call(service, 4, "photos.setSemanticPolicy", ["policy": "cloud"])
        #expect(((bad["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "invalid", "\(bad)")
    }

    @Test func settingsListWhatIsKeptAndTakeChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-settings-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Settings.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Settings")
        let service = TrailbackService(resources: nil, notify: { _ in })
        let before = UserDefaults.standard.object(forKey: OfflineRoadStore.publicServerKey)
        defer { UserDefaults.standard.set(before, forKey: OfflineRoadStore.publicServerKey) }
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let maps = try #require(try await call(service, 2, "settings.maps")["result"] as? [String: Any])
        #expect(maps["offlineSummary"] is String && (maps["areas"] as? [Any])?.isEmpty == true, "\(maps)")
        let off = try #require(try await call(service, 3, "settings.setMaps", ["fetchesFromInternet": false])["result"] as? [String: Any])
        #expect(off["fetchesFromInternet"] as? Bool == false, "\(off)")
        let deleted = try #require(try await call(service, 4, "settings.deleteAutomaticAreas")["result"] as? [String: Any])
        #expect((deleted["automatic"] as? [String: Any])?["count"] as? Int == 0, "\(deleted)")
        let cleared = try await call(service, 5, "settings.clearRouteCache")
        #expect(cleared["result"] != nil, "\(cleared)")
        let models = try #require(try await call(service, 6, "settings.models")["result"] as? [String: Any])
        let names = try #require(try await call(service, 7, "hop.otherNames")["result"] as? [String: Any])
        #expect((names["names"] as? [Any])?.isEmpty == true, "\(names)")
        #expect(models["defaultModel"] as? String != nil && models["unanswered"] as? Int == 0, "\(models)")
    }
}
