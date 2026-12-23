import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// Requests as the screen sends them, one line each, and the answers read back as plain JSON.
struct TrailbackServiceTests {
    private func send(_ service: TrailbackService, _ line: String) async throws -> [String: Any] {
        let data = try #require(await service.handle(Data(line.utf8)))
        #expect(!data.contains(UInt8(ascii: "\n")), "An answer is one line")
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let line = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        let answer = try await send(service, line)
        #expect(answer["id"] as? Int == id)
        return answer
    }

    private func errorKind(_ answer: [String: Any]) -> String? {
        ((answer["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String
    }

    @Test func helloNamesTheProtocolAndMethods() async throws {
        let service = TrailbackService(resources: nil)
        let answer = try await call(service, 1, "hello", ["protocol": 1, "locale": "ko"])
        let result = try #require(answer["result"] as? [String: Any])
        #expect(result["protocol"] as? Int == RPC.protocolVersion)
        #expect((result["methods"] as? [String])?.contains("trip.map") == true)
        #expect(result["timeZonesLoaded"] as? Bool == false)

        let mismatch = try await call(service, 2, "hello", ["protocol": 99])
        #expect(errorKind(mismatch) == "protocolMismatch")

        // 사진 장면 읽기: the switch, and either the model photo reading uses or why there is none.
        let localAI = try #require(try await call(service, 3, "settings.localAI", [:])["result"] as? [String: Any])
        #expect(localAI["sceneReading"] is Bool)
        #expect((localAI["model"] as? String != nil) != (localAI["problem"] as? String != nil), "\(localAI)")
    }

    @Test func badInputIsAnsweredNotFatal() async throws {
        let service = TrailbackService(resources: nil)
        let garbage = try await send(service, "not json")
        #expect((garbage["error"] as? [String: Any])?["code"] as? Int == -32700)

        let unknown = try await call(service, 3, "trip.fly")
        #expect((unknown["error"] as? [String: Any])?["code"] as? Int == -32601)

        let missing = try await call(service, 4, "trip.open")
        #expect((missing["error"] as? [String: Any])?["code"] as? Int == -32602)

        let closed = try await call(service, 5, "trips.list")
        #expect(errorKind(closed) == "noLibrary")

        // A request without an id is a notification: it is carried out and gets no answer.
        let silent = await service.handle(Data(#"{"jsonrpc":"2.0","method":"hello"}"#.utf8))
        #expect(silent == nil)
    }

    @Test func readsATripDayAndItsMap() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TrailbackService-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // A recorded walk of twelve minutes heading north, one record a minute (the map breaks a
        // recording at a gap of over two minutes).
        let start = try #require(ISO8601DateFormatter().date(from: "2026-06-14T01:00:00Z"))
        let formatter = ISO8601DateFormatter()
        let points = (0..<13).map { step in
            "<trkpt lat='\(35.0 + Double(step) * 0.0005)' lon='139.0'><time>\(formatter.string(from: start.addingTimeInterval(Double(step) * 60)))</time><hdop>1</hdop></trkpt>"
        }
        let gpx = root.appendingPathComponent("walk.gpx")
        try Data(("<gpx><trk><trkseg>" + points.joined() + "</trkseg></trk></gpx>").utf8).write(to: gpx)
        let libraryURL = root.appendingPathComponent("Test.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Service test")
        let evidence = try await library.importEvidence(at: gpx)
        let trip = try await library.saveTrip(title: "산책", start: start, end: start.addingTimeInterval(3600),
                                              timeZoneID: "Asia/Tokyo", photoIDs: [], evidenceSourceIDs: [evidence.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)

        let service = TrailbackService(resources: nil)
        let opened = try #require(try await call(service, 10, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        #expect(opened["title"] as? String == "Service test")
        let trips = try #require(opened["trips"] as? [[String: Any]])
        #expect(trips.count == 1)
        #expect(trips.first?["id"] as? String == trip.trip.id.uuidString)
        #expect(trips.first?["line"] as? String == TripHeaderText.listLine(trip.trip), "The list row reads as the Mac app's")

        let tripID = trip.trip.id.uuidString
        let tripResult = try #require(try await call(service, 11, "trip.open", ["tripID": tripID])["result"] as? [String: Any])
        let days = try #require(tripResult["days"] as? [[String: Any]])
        #expect(days.map { $0["id"] as? String } == ["2026-06-14"])
        #expect(days.first?["number"] as? Int == 1)
        let color = try #require(days.first?["color"] as? [String: String])
        #expect(color["light"] == DayColors.hex(DayPalette.rgb(1, background: .light)), "Day 1 has the Mac app's day colour")
        #expect(color["light"]?.count == 7 && color["dark"]?.hasPrefix("#") == true && color["satellite"]?.hasPrefix("#") == true)
        #expect((tripResult["severalDaysColor"] as? [String: String])?["light"] == "#666666")
        #expect(days.first?["journal"] as? Bool == false)
        #expect(days.first?["title"] as? String == "1일차")
        #expect((days.first?["dateText"] as? String)?.hasPrefix("2026년 6월 14일") == true, "The day bar's date reads as the Mac app's")
        #expect(days.first?["summary"] == nil, "A day without photos has no summary")
        let subtitle = try #require(tripResult["subtitle"] as? String)
        #expect(subtitle.hasPrefix(TripHeaderText.period(trip.trip.start, startZone: "Asia/Tokyo", trip.trip.end, endZone: "Asia/Tokyo")))
        #expect(subtitle.contains(" · 1일 · "), "The heading counts the trip's one day: \(subtitle)")
        #expect((tripResult["line"] as? String)?.isEmpty == false)
        let bounds = try #require(tripResult["bounds"] as? [Double])
        #expect(bounds.count == 4 && bounds[1] >= 34.99 && bounds[3] <= 35.03)

        for params: [String: Any] in [["tripID": tripID], ["tripID": tripID, "day": "2026-06-14"]] {
            let map = try #require(try await call(service, 12, "trip.map", params)["result"] as? [String: Any])
            #expect(map["type"] as? String == "FeatureCollection")
            let bbox = try #require(map["bbox"] as? [Double], "The map's frame, as the Mac app fits it")
            #expect(bbox.count == 4 && bbox[1] >= 34.99 && bbox[3] <= 35.01)
            let features = try #require(map["features"] as? [[String: Any]])
            let styles = features.compactMap { ($0["properties"] as? [String: Any])?["style"] as? String }
            #expect(styles.contains("observed"), "The recorded walk is drawn as observed")
            let line = try #require(features.first { ($0["properties"] as? [String: Any])?["style"] as? String == "observed" })
            let geometry = try #require(line["geometry"] as? [String: Any])
            let coordinates = try #require(geometry["coordinates"] as? [[Double]])
            #expect(coordinates.first?.first == 139.0, "GeoJSON puts longitude first")
            #expect((line["properties"] as? [String: Any])?["day"] as? Int == 1, "The walk is drawn on day 1")
        }

        let viewport: [String: Any] = ["latitude": 35.003, "longitude": 139.0, "latitudeSpan": 0.01, "longitudeSpan": 0.01, "width": 800, "height": 600]
        let grouped = try #require(try await call(service, 17, "map.photoGroups", ["tripID": tripID, "day": "2026-06-14", "viewport": viewport])["result"] as? [String: Any])
        #expect((grouped["groups"] as? [Any])?.isEmpty == true, "A day without photos has no photo icons")
        var flat = viewport; flat["latitudeSpan"] = 0
        #expect(errorKind(try await call(service, 18, "map.photoGroups", ["tripID": tripID, "viewport": flat])) == "invalidParams")
        let otherDay = try await call(service, 13, "trip.map", ["tripID": tripID, "day": "2026-06-15"])
        #expect(errorKind(otherDay) == "notFound")

        let photos = try #require(try await call(service, 14, "day.photos", ["tripID": tripID, "day": "2026-06-14"])["result"] as? [String: Any])
        #expect((photos["photos"] as? [Any])?.isEmpty == true)
        let itinerary = try #require(try await call(service, 21, "day.itinerary", ["tripID": tripID, "day": "2026-06-14"])["result"] as? [String: Any])
        #expect(itinerary["day"] as? String == "2026-06-14")
        #expect((itinerary["entries"] as? [Any])?.isEmpty == true, "A day without photos has no photo groups")
        #expect(itinerary["warning"] == nil)
        #expect(itinerary["canWrite"] as? Bool == true)
        #expect(itinerary["journal"] == nil, "No record yet")

        // Writing in the day: each memo is saved at once, in the record's order, as the Mac itinerary writes.
        let day: [String: Any] = ["tripID": tripID, "day": "2026-06-14"]
        #expect(errorKind(try await call(service, 40, "journal.insert", day.merging(["text": "  "]) { a, _ in a })) == "invalidParams",
                "An empty memo is never saved")
        let first = try #require(try await call(service, 41, "journal.insert", day.merging(["text": "아침 산책"]) { a, _ in a })["result"] as? [String: Any])
        let firstCell = try #require(first["cellID"] as? String)
        let firstRevision = try #require(first["revisionID"] as? String)
        let second = try #require(try await call(service, 42, "journal.insert",
            day.merging(["text": "점심", "expectedRevisionID": firstRevision]) { a, _ in a })["result"] as? [String: Any])
        let secondCell = try #require(second["cellID"] as? String)
        let edited = try #require(try await call(service, 43, "journal.setText",
            day.merging(["cellID": firstCell, "title": "아침", "text": "강변을 걸었다"]) { a, _ in a })["result"] as? [String: Any])
        #expect(edited["revisionID"] as? String != firstRevision)
        #expect(errorKind(try await call(service, 44, "journal.setText",
            day.merging(["cellID": firstCell, "text": "덮어쓰기", "expectedRevisionID": firstRevision]) { a, _ in a })) == "changed",
            "Writing saved since the revision read is never overwritten")
        _ = try #require(try await call(service, 45, "journal.move", day.merging(["cellID": secondCell, "by": -1]) { a, _ in a })["result"] as? [String: Any])
        let written = try #require(try await call(service, 46, "day.itinerary", day)["result"] as? [String: Any])
        let notes = try #require(written["entries"] as? [[String: Any]])
        #expect(notes.map { $0["kind"] as? String } == ["note", "note"])
        #expect(notes.map { $0["id"] as? String } == [secondCell, firstCell], "점심 moved up in front of 아침")
        #expect(notes.last?["title"] as? String == "아침" && notes.last?["text"] as? String == "강변을 걸었다")
        #expect(notes.map { $0["index"] as? Int } == [0, 1] && notes.first?["count"] as? Int == 2)
        #expect((written["journal"] as? [String: Any])?["revisionID"] != nil)
        _ = try #require(try await call(service, 47, "journal.remove", day.merging(["cellID": secondCell]) { a, _ in a })["result"] as? [String: Any])
        let left = try #require(try await call(service, 48, "day.itinerary", day)["result"] as? [String: Any])
        #expect((left["entries"] as? [[String: Any]])?.map { $0["id"] as? String } == [firstCell])
        let reopened = try #require(try await call(service, 49, "trip.open", ["tripID": tripID])["result"] as? [String: Any])
        #expect((reopened["days"] as? [[String: Any]])?.first?["journal"] as? Bool == true, "The day strip's dot shows the writing")

        let summary = try #require(try await call(service, 22, "library.summary")["result"] as? [String: Any])
        #expect(summary["title"] as? String == "Service test")
        #expect(summary["line"] as? String == PhotoBrowsing.photoCount(0), "모든 사진's count line reads as the Mac app's")
        #expect((summary["sources"] as? [Any])?.isEmpty == true)
        let browsed = try #require(try await call(service, 23, "photos.days")["result"] as? [String: Any])
        #expect((browsed["days"] as? [Any])?.isEmpty == true)
        #expect(browsed["line"] as? String == PhotoBrowsing.photoCount(0))
        let month = try #require(try await call(service, 24, "photos.days", ["month": "2026-06", "search": "x"])["result"] as? [String: Any])
        #expect((month["days"] as? [Any])?.isEmpty == true)

        let draft = try #require(try await call(service, 25, "trip.draft", ["tripID": tripID])["result"] as? [String: Any])
        #expect(draft["title"] as? String == "산책")
        #expect(draft["heading"] as? String == String(localized: "여행 편집"))
        #expect(draft["startDate"] as? String == "2026-06-14")
        let fresh = try #require(try await call(service, 26, "trip.draft")["result"] as? [String: Any])
        #expect(fresh["periodKnown"] as? Bool == false, "No photos: the editor starts with no dates")
        #expect((fresh["modeChoices"] as? [Any])?.count == TripTravelFacts.choices.count)
        let period = try #require(try await call(service, 27, "trip.periodPhotos", ["tripID": tripID, "start": "2026-06-14", "end": "2026-06-14",
            "startZone": "Asia/Tokyo", "endZone": "Asia/Tokyo", "datesChanged": true])["result"] as? [String: Any])
        #expect((period["summary"] as? String)?.contains("0") == true)
        #expect((period["chosen"] as? [Any])?.isEmpty == true)
        let refused = try await call(service, 28, "trip.save", ["title": " ", "start": "2026-06-20", "end": "2026-06-21",
            "zone": "Asia/Tokyo", "photoIDs": [String](), "sourceIDs": [String]()])
        #expect(errorKind(refused) == "invalidTrip")
        let saved = try #require(try await call(service, 29, "trip.save", ["title": "새 여행", "start": "2026-06-20", "end": "2026-06-21",
            "zone": "Asia/Tokyo", "photoIDs": [String](), "sourceIDs": [String]()])["result"] as? [String: Any])
        let newID = try #require(saved["id"] as? String)
        let deleted = try #require(try await call(service, 30, "trip.delete", ["tripID": newID])["result"] as? [String: Any])
        #expect(deleted["deleted"] as? Bool == true)
        #expect((try #require(try await call(service, 31, "trips.list")["result"] as? [Any])).count == 1)

        #expect(errorKind(try await call(service, 34, "sources.add", ["path": root.appendingPathComponent("absent").path])) == "notFound")
        #expect(errorKind(try await call(service, 35, "job.cancel", ["jobID": UUID().uuidString])) == "notFound")

        #expect(errorKind(try await call(service, 36, "photo.info", ["photoID": UUID().uuidString])) == "notFound")
        let question = try #require(try await call(service, 37, "trip.removal", ["tripID": tripID])["result"] as? [String: Any])
        #expect(question["action"] as? String == String(localized: "여행 삭제"))

        let closed = try await call(service, 15, "library.close")
        #expect((closed["result"] as? [String: Any])?["closed"] as? Bool == true)
        #expect(errorKind(try await call(service, 16, "trips.list")) == "noLibrary")
        let created = try #require(try await call(service, 32, "library.create",
            ["path": root.appendingPathComponent("New.trailback").path, "title": "새 보관함"])["result"] as? [String: Any])
        #expect(created["title"] as? String == "새 보관함")
        #expect(errorKind(try await call(service, 33, "library.create", ["path": libraryURL.path])) == "exists")
    }

    /// Adding an empty folder runs as a job: progress first, then done with the Mac's summary line.
    @Test func addingAFolderReportsProgressAndEnd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-job-\(UUID().uuidString)", isDirectory: true)
        let photos = root.appendingPathComponent("Photos", isDirectory: true)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Jobs.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Jobs")

        final class Lines: @unchecked Sendable {
            private let lock = NSLock(); private var lines: [[String: Any]] = []
            func add(_ data: Data) {
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                lock.lock(); lines.append(object); lock.unlock()
            }
            var all: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return lines }
        }
        let lines = Lines()
        let service = TrailbackService(resources: nil, notify: { lines.add($0) })
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        let started = try #require(try await call(service, 2, "sources.add", ["path": photos.path])["result"] as? [String: Any])
        let jobID = try #require(started["jobID"] as? String)
        for _ in 0..<200 where !lines.all.contains(where: { $0["method"] as? String == "job.done" }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        let all = lines.all
        #expect(all.first?["method"] as? String == "job.progress")
        let done = try #require(all.first { $0["method"] as? String == "job.done" }?["params"] as? [String: Any])
        #expect(done["jobID"] as? String == jobID)
        #expect(done["outcome"] as? String == "done", "\(done)")
        #expect((done["report"] as? [String: Any])?["imported"] as? Int == 0)
        let summary = try #require(try await call(service, 3, "library.summary")["result"] as? [String: Any])
        #expect((summary["sources"] as? [Any])?.count == 1, "The folder is in the library")
        let sourceID = try #require(((summary["sources"] as? [[String: Any]])?.first)?["id"] as? String)
        let removal = try #require(try await call(service, 4, "sources.removal", ["sourceID": sourceID])["result"] as? [String: Any])
        #expect(removal["action"] as? String == String(localized: "보관함에서 빼기"))
        let removed = try #require(try await call(service, 5, "sources.remove", ["sourceID": sourceID])["result"] as? [String: Any])
        #expect(removed["deleted"] as? Bool == true)
    }

    /// 위치 기록 가져오기 and 보관함 백업 as jobs, with the Mac panel's words from files.panel.
    @Test func importsALocationRecordAndBacksUp() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-files-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let libraryURL = root.appendingPathComponent("Files.trailback")
        _ = try LibrarySession.create(at: libraryURL, title: "Files")
        let gpx = root.appendingPathComponent("walk.gpx")
        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>
        <trkpt lat="37.5665" lon="126.9780"><time>2025-05-01T01:00:00Z</time></trkpt>
        <trkpt lat="37.5670" lon="126.9790"><time>2025-05-01T01:05:00Z</time></trkpt>
        <trkpt lat="37.5680" lon="126.9800"><time>2025-05-01T01:10:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.write(to: gpx, atomically: true, encoding: .utf8)

        final class Lines: @unchecked Sendable {
            private let lock = NSLock(); private var lines: [[String: Any]] = []
            func add(_ data: Data) {
                guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
                lock.lock(); lines.append(object); lock.unlock()
            }
            var all: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return lines }
        }
        let lines = Lines()
        let service = TrailbackService(resources: nil, notify: { lines.add($0) })
        _ = try await call(service, 1, "library.open", ["path": libraryURL.path])
        func finished(_ jobID: String) async throws -> [String: Any] {
            for _ in 0..<400 {
                if let done = lines.all.first(where: { $0["method"] as? String == "job.done"
                    && ($0["params"] as? [String: Any])?["jobID"] as? String == jobID })?["params"] as? [String: Any] { return done }
                try await Task.sleep(for: .milliseconds(25))
            }
            throw CancellationError()
        }

        let panel = try #require(try await call(service, 2, "files.panel", ["kind": "backup"])["result"] as? [String: Any])
        #expect(panel["suggestedName"] as? String == "Files 백업.trailback", "\(panel)")
        #expect(panel["saves"] as? Bool == true)
        #expect(errorKind(try await call(service, 3, "files.panel", ["kind": "tripExport"])) == "invalidParams")

        let imported = try #require(try await call(service, 4, "evidence.import", ["path": gpx.path])["result"] as? [String: Any])
        let evidence = try await finished(try #require(imported["jobID"] as? String))
        #expect(evidence["outcome"] as? String == "done", "\(evidence)")
        #expect(evidence["status"] as? String == "위치 기록 3개를 보관함에 가져왔습니다 · 여행 편집에서 여행에 더할 수 있습니다", "\(evidence)")
        #expect(evidence["evidenceID"] as? String != nil && evidence["analyzesTrip"] == nil)

        let backupURL = root.appendingPathComponent("Copy.trailback")
        let backing = try #require(try await call(service, 5, "library.backup", ["path": backupURL.path])["result"] as? [String: Any])
        let backedUp = try await finished(try #require(backing["jobID"] as? String))
        #expect(backedUp["status"] as? String == "보관함 백업을 만들었습니다: Copy.trailback", "\(backedUp)")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
    }
}
