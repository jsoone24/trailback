import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// A trip of synthetic geotagged photos, through the service as the Windows screen drives it.
struct PhotoDayTests {
    /// A tiny JPEG with an EXIF capture time, its UTC offset and GPS, as a camera writes them.
    static func jpeg(time: String, offset: String, latitude: Double, longitude: Double) -> Data {
        var tiff = Data()
        func u16(_ v: Int) { tiff.append(UInt8((v >> 8) & 0xff)); tiff.append(UInt8(v & 0xff)) }
        func u32(_ v: Int) { u16((v >> 16) & 0xffff); u16(v & 0xffff) }
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) { u16(tag); u16(type); u32(count); u32(value) }
        func rational(_ degrees: Double) -> [(Int, Int)] {
            let whole = Int(degrees), minutes = (degrees - Double(whole)) * 60
            return [(whole, 1), (Int((minutes * 10000).rounded()), 10000), (0, 1)]
        }
        // Header, IFD0 (Exif and GPS pointers) at 8, Exif IFD at 38, its strings at 68, GPS IFD at 96, rationals at 150.
        tiff.append(contentsOf: Array("MM".utf8)); u16(42); u32(8)
        u16(2); entry(0x8769, 4, 1, 38); entry(0x8825, 4, 1, 96); u32(0)
        u16(2); entry(0x9003, 2, 20, 68); entry(0x9011, 2, 7, 88); u32(0)
        tiff.append(contentsOf: Array((time + "\0").utf8)); tiff.append(contentsOf: Array((offset + "\0").utf8)); tiff.append(0)
        u16(4)
        entry(0x0001, 2, 2, Int(latitude >= 0 ? UInt8(ascii: "N") : UInt8(ascii: "S")) << 24)
        entry(0x0002, 5, 3, 150)
        entry(0x0003, 2, 2, Int(longitude >= 0 ? UInt8(ascii: "E") : UInt8(ascii: "W")) << 24)
        entry(0x0004, 5, 3, 174)
        u32(0)
        for (n, d) in rational(abs(latitude)) + rational(abs(longitude)) { u32(n); u32(d) }
        let app1 = Data(Array("Exif\0\0".utf8)) + tiff
        var out = Data([0xFF, 0xD8, 0xFF, 0xE1, UInt8((app1.count + 2) >> 8), UInt8((app1.count + 2) & 0xff)]) + app1
        out += base.dropFirst(2)
        return out
    }
    static let base = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAA0JCgsKCA0LCgsODg0PEyAVExISEyccHhcgLikxMC4pLSwzOko+MzZGNywtQFdBRkxOUlNSMj5aYVpQYEpRUk//2wBDAQ4ODhMREyYVFSZPNS01T09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT09PT0//wAARCAAMABADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwB1FFFesecf/9k=")!

    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aTripOfPhotosKeepsItsLastDayAndShowsMemos() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-photos-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Two photos a day over three days, an hour apart, walking north through Kyoto.
        var index = 0
        for day in 2...4 {
            for hour in [10, 11] {
                let file = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
                try Self.jpeg(time: String(format: "2025:11:%02d %02d:00:00", day, hour), offset: "+09:00",
                              latitude: 35.0 + Double(index) * 0.002, longitude: 135.76).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
                index += 1
            }
        }
        let libraryURL = root.appendingPathComponent("Photos.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Photos")
        let report = try await library.reference(folder: folder)
        #expect(report.imported == 6 && report.withCaptureTime == 6 && report.withCoordinates == 6)

        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let service = TrailbackService(resources: resources)
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let snapshot = try await library.snapshot()
        let photoIDs = snapshot.photos.sorted { $0.filename < $1.filename }.map(\.id.uuidString)
        let saved = try await call(service, 2, "trip.save", ["title": "교토", "start": "2025-11-02", "end": "2025-11-04", "zone": "Asia/Tokyo",
            "photoIDs": photoIDs, "sourceIDs": [String]()])
        let trip = try #require(saved["result"] as? [String: Any], "\(saved)")
        let tripID = try #require(trip["id"] as? String)

        let opened = try #require(try await call(service, 3, "trip.open", ["tripID": tripID])["result"] as? [String: Any])
        let days = try #require(opened["days"] as? [[String: Any]])
        #expect(days.count == 3)
        // The end date is the trip's last whole day, as the Mac editor saves it.
        let counts = days.map { $0["photoCount"] as? Int }
        #expect(counts == [2, 2, 2], "\(days)")

        // A memo written in front of the last day's second photo stands in front of its row.
        let lastDay = try #require(days.last?["id"] as? String)
        let before = try #require(try await call(service, 4, "day.itinerary", ["tripID": tripID, "day": lastDay])["result"] as? [String: Any])
        #expect((before["blocks"] as? [[String: Any]]) != nil)
        let rows = try #require(before["entries"] as? [[String: Any]])
        let photoRows = rows.filter { $0["kind"] as? String == "photos" }
        #expect(!photoRows.isEmpty, "\(rows)")
        let target = try #require((photoRows.last?["photoIDs"] as? [String])?.first)
        let inserted = try await call(service, 5, "journal.insert", ["tripID": tripID, "day": lastDay, "beforePhotoID": target, "text": "점심"])
        let note = try #require((inserted["result"] as? [String: Any])?["cellID"] as? String, "\(inserted)")
        let after = try #require(try await call(service, 6, "day.itinerary", ["tripID": tripID, "day": lastDay])["result"] as? [String: Any])
        let entries = try #require(after["entries"] as? [[String: Any]])
        let at = try #require(entries.firstIndex { $0["id"] as? String == note }, "\(entries)")
        #expect(entries[at]["text"] as? String == "점심")
        #expect((entries[at + 1]["photoIDs"] as? [String])?.contains(target) == true, "The memo stands in front of its photo's row")
        let end = try await call(service, 7, "journal.insert", ["tripID": tripID, "day": lastDay, "text": "저녁"])
        let endID = try #require((end["result"] as? [String: Any])?["cellID"] as? String)
        let last = try #require(try await call(service, 8, "day.itinerary", ["tripID": tripID, "day": lastDay])["result"] as? [String: Any])
        #expect((last["entries"] as? [[String: Any]])?.last?["id"] as? String == endID, "A memo with no photo after it ends the day")

        // The first day too, a memo in front of its first photo.
        let firstDay = try #require(days.first?["id"] as? String)
        let opening = try #require(try await call(service, 10, "day.itinerary", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        let first = try #require((opening["entries"] as? [[String: Any]])?.first { $0["kind"] as? String == "photos" }?["photoIDs"] as? [String])
        let morning = try await call(service, 11, "journal.insert", ["tripID": tripID, "day": firstDay, "beforePhotoID": first[0], "text": "출발"])
        let morningID = try #require((morning["result"] as? [String: Any])?["cellID"] as? String)
        let firstAfter = try #require(try await call(service, 12, "day.itinerary", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect((firstAfter["entries"] as? [[String: Any]])?.contains { $0["id"] as? String == morningID } == true, "\(firstAfter)")

        // 새 묶음 from the first photo to the end of its group: then 묶음 풀기 is offered, and ⌘Z takes the block back.
        let options = try #require(try await call(service, 90, "journal.runOptions", ["tripID": tripID, "day": firstDay, "photoID": first[0]])["result"] as? [String: Any])
        let newRun = try #require((options["items"] as? [[String: Any]])?.first { $0["action"] as? String == "newRun" }, "\(options)")
        let ok = try #require(try await call(service, 91, "journal.runRefusal", ["tripID": tripID, "day": firstDay,
            "firstPhotoID": newRun["firstPhotoID"] as Any, "lastPhotoID": newRun["lastPhotoID"] as Any])["result"] as? [String: Any])
        #expect(ok["refusal"] == nil, "\(ok)")
        let made = try #require(try await call(service, 92, "journal.makeRun", ["tripID": tripID, "day": firstDay,
            "firstPhotoID": newRun["firstPhotoID"] as Any, "lastPhotoID": newRun["lastPhotoID"] as Any])["result"] as? [String: Any], "\(newRun)")
        let blockOptions = try #require(try await call(service, 93, "journal.runOptions", ["tripID": tripID, "day": firstDay, "photoID": first[0]])["result"] as? [String: Any])
        #expect((blockOptions["items"] as? [[String: Any]])?.contains { $0["action"] as? String == "unmakeRun" } == true, "\(blockOptions)")
        let again = try #require(try await call(service, 94, "journal.runRefusal", ["tripID": tripID, "day": firstDay,
            "firstPhotoID": newRun["firstPhotoID"] as Any, "lastPhotoID": newRun["lastPhotoID"] as Any])["result"] as? [String: Any])
        #expect(again["refusal"] as? String == "이미 한 묶음입니다.", "\(again)")
        _ = try #require(try await call(service, 95, "edit.undo", ["token": made["undoToken"] as Any])["result"] as? [String: Any])
        // 사진 묶음 처음대로 되돌리기 saves a record, and 원래대로 복원 then offers the day's first one back.
        _ = try #require(try await call(service, 96, "journal.realign", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        let history = try #require(try await call(service, 97, "journal.restorePoints", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        let points = try #require(history["points"] as? [[String: Any]], "\(history)")
        let firstPoint = try #require(points.first { $0["role"] as? String == "first" }, "\(history)")
        let restored = try #require(try await call(service, 98, "journal.restore", ["tripID": tripID, "day": firstDay,
            "revisionID": firstPoint["revisionID"] as Any, "expectedRevisionID": history["currentRevisionID"] as Any])["result"] as? [String: Any])
        #expect(restored["revisionID"] as? String != history["currentRevisionID"] as? String, "\(restored)")
        let follow = try #require(try await call(service, 99, "route.followMissing", ["tripID": tripID])["result"] as? [String: Any])
        #expect(follow["jobID"] == nil, "Nothing was saved without a road: \(follow)")
        let unblocked = try #require(try await call(service, 96, "journal.runOptions", ["tripID": tripID, "day": firstDay, "photoID": first[0]])["result"] as? [String: Any])
        #expect((unblocked["items"] as? [[String: Any]])?.contains { $0["action"] as? String == "unmakeRun" } == false, "\(unblocked)")

        // 뒤 묶음과 합치기 at the end of a group, then ⌘Z: one step takes back the block and any places it wrote.
        if let lastOfGroup = first.last,
           let mergeOptions = try await call(service, 97, "journal.runOptions", ["tripID": tripID, "day": firstDay, "photoID": lastOfGroup])["result"] as? [String: Any],
           let merge = (mergeOptions["items"] as? [[String: Any]])?.first(where: { $0["action"] as? String == "mergeRun" }) {
            let merged = try #require(try await call(service, 98, "journal.mergeRun", ["tripID": tripID, "day": firstDay, "photoID": merge["photoID"] as Any])["result"] as? [String: Any])
            for question in (merged["followUps"] as? [[String: Any]]) ?? [] {
                #expect(question["declineTitle"] as? String == "그대로", "\(question)")
            }
            let unmerged = try await call(service, 99, "edit.undo", ["token": merged["undoToken"] as Any])
            #expect(unmerged["result"] != nil, "\(unmerged)")
            for _ in 0..<600 {
                try await Task.sleep(for: .milliseconds(50))
                let free = try await call(service, 100, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
                if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
            }
        }

        // 연결한 장소·랜드마크: the day's named places (none named in these photos yet, but the answer has its shape).
        let places = try #require(try await call(service, 101, "map.places", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect(places["pins"] as? [Any] != nil, "\(places)")

        // 이날 타지 않은 이동 수단: 비행 ruled out of the day, then ⌘Z.
        let dayModes = try #require(try await call(service, 102, "day.modes", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect((dayModes["choices"] as? [[String: Any]])?.compactMap { $0["mode"] as? String } == ["Rail / transit", "Ferry", "Flight", "Cycling"], "\(dayModes)")
        let noFlight = try #require(try await call(service, 103, "day.setUnusedMode", ["tripID": tripID, "day": firstDay, "mode": "Flight", "unused": true])["result"] as? [String: Any])
        let ruled = try #require(try await call(service, 104, "day.modes", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect((ruled["choices"] as? [[String: Any]])?.first { $0["mode"] as? String == "Flight" }?["unused"] as? Bool == true, "\(ruled)")
        _ = try #require(try await call(service, 105, "edit.undo", ["token": noFlight["undoToken"] as Any])["result"] as? [String: Any])
        let modesBack = try #require(try await call(service, 106, "day.modes", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect((modesBack["choices"] as? [[String: Any]])?.first { $0["mode"] as? String == "Flight" }?["unused"] as? Bool == false, "\(modesBack)")
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            let free = try await call(service, 107, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
            if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
        }

        // 지도 받기… before any route run: the areas the trip needs are not known yet.
        let estimate = try #require(try await call(service, 69, "maps.estimate", ["tripID": tripID])["result"] as? [String: Any])
        #expect(estimate["status"] as? String == "경로 다시 찾기를 한 번 마치면 필요한 지도를 알 수 있습니다", "\(estimate)")
        #expect(estimate["jobID"] == nil && estimate["question"] == nil, "\(estimate)")

        // 경로 다시 찾기 finds the moves between the photos: the itinerary then has their lines.
        // Without an offline map or a hosted road pack the run would send area boxes to the public server: the
        // owner is asked first, and here says no (the moves are found all the same, drawn unconfirmed).
        var started = try #require(try await call(service, 13, "trip.analyze", ["tripID": tripID])["result"] as? [String: Any])
        if started["asksBeforeSending"] as? Bool == true {
            #expect(started["jobID"] == nil)
            started = try #require(try await call(service, 13, "trip.analyze", ["tripID": tripID, "sendsToPublicServer": false])["result"] as? [String: Any])
        }
        #expect(started["jobID"] != nil)
        var analyzed = false
        for _ in 0..<1200 where !analyzed {
            try await Task.sleep(for: .milliseconds(50))
            let busy = try await call(service, 14, "trip.analyze", ["tripID": tripID, "sendsToPublicServer": false])
            if let job = (busy["result"] as? [String: Any])?["jobID"] as? String {
                // The first finished and this one started: let it finish too.
                _ = job; try await Task.sleep(for: .milliseconds(300)); analyzed = true
            }
        }
        #expect(analyzed)
        _ = try await call(service, 15, "trip.open", ["tripID": tripID])
        let moved = try #require(try await call(service, 16, "day.itinerary", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        #expect((moved["entries"] as? [[String: Any]])?.contains { $0["kind"] as? String == "hop" } == true, "\(moved)")

        // The mode menu of a hop: a walk is saved, then left unknown again; each is a step of the hop's history.
        let hops = ((moved["entries"] as? [[String: Any]]) ?? []).compactMap { $0["hop"] as? [String: Any] }
        let hop = try #require(hops.first)
        let movementID = try #require(hop["movementID"] as? String)
        let walked = try #require(try await call(service, 30, "hop.setMode", ["tripID": tripID, "movementID": movementID, "mode": "Walking"])["result"] as? [String: Any])
        #expect((walked["history"] as? [[String: Any]])?.last?["mode"] as? String == "Walking", "\(walked)")
        #expect((walked["status"] as? String)?.hasPrefix("이 이동을 걷기") == true, "\(walked)")
        let walkedID = try #require(walked["movementID"] as? String)
        let unknown = try #require(try await call(service, 31, "hop.setMode", ["tripID": tripID, "movementID": walkedID])["result"] as? [String: Any])
        #expect(unknown["status"] as? String == "이 이동을 모름으로 두었습니다", "\(unknown)")
        #expect((unknown["history"] as? [[String: Any]])?.count == 2 && (unknown["history"] as? [[String: Any]])?.last?["mode"] == nil, "\(unknown)")
        let nameless = try await call(service, 32, "hop.setMode", ["tripID": tripID, "movementID": walkedID, "mode": "Unknown"])
        #expect(((nameless["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "invalidParams", "\(nameless)")

        // 경로 그리기 between the day's two photos: one straight leg, saved, erased, and drawn again by ⌘Z.
        let draft = try #require(try await call(service, 60, "route.draft", ["tripID": tripID, "startPhotoID": photoIDs[0], "endPhotoID": photoIDs[1]])["result"] as? [String: Any])
        let from = try #require((draft["start"] as? [String: Any])?["coordinates"] as? [Double], "\(draft)")
        let to = try #require((draft["end"] as? [String: Any])?["coordinates"] as? [Double])
        let legged = try #require(try await call(service, 61, "route.leg", ["from": from, "to": to, "mode": "Unknown"])["result"] as? [String: Any])
        let leg = try #require(legged["leg"] as? [String: Any], "\(legged)")
        #expect(leg["basis"] as? String == "straight", "\(leg)")
        let savedRoute = try #require(try await call(service, 62, "route.save", ["tripID": tripID, "startPhotoID": photoIDs[0], "endPhotoID": photoIDs[1],
            "waypoints": [from, to], "legs": [leg], "dayKey": draft["dayKey"] as Any])["result"] as? [String: Any])
        #expect(savedRoute["status"] as? String == "직접 그린 경로를 저장했습니다", "\(savedRoute)")
        let erasedRoute = try #require(try await call(service, 63, "edit.undo", ["token": savedRoute["undoToken"] as Any])["result"] as? [String: Any])
        #expect(erasedRoute["status"] as? String == "자동 경로로 되돌렸습니다", "\(erasedRoute)")
        let redrawn = try #require(try await call(service, 64, "edit.undo", ["token": erasedRoute["undoToken"] as Any])["result"] as? [String: Any])
        #expect(redrawn["status"] as? String == "직접 그린 경로를 다시 그렸습니다", "\(redrawn)")

        // 자동 경로로 되돌리기 on the hop the drawn route covers: the route goes, and ⌘Z draws it again.
        let redrawnDay = try #require(try await call(service, 65, "day.itinerary", ["tripID": tripID, "day": firstDay])["result"] as? [String: Any])
        // The two photos of the drawing are one group, so no hop row is drawn by it: the night's hop has nothing to take back.
        let openHop = ((redrawnDay["entries"] as? [[String: Any]]) ?? []).compactMap { $0["hop"] as? [String: Any] }.first { $0["kind"] as? String == "open" }
        if let move = openHop?["movementID"] as? String {
            #expect(openHop?["reverts"] as? Bool == false, "\(openHop ?? [:])")
            let refused = try await call(service, 68, "hop.revert", ["tripID": tripID, "movementID": move])
            #expect(((refused["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "unsupported", "\(refused)")
        }
        let drawnHop = ((redrawnDay["entries"] as? [[String: Any]]) ?? []).compactMap { $0["hop"] as? [String: Any] }.first { $0["kind"] as? String == "drawn" }
        if let move = drawnHop?["movementID"] as? String {
            let reverted = try await call(service, 66, "hop.revert", ["tripID": tripID, "movementID": move])
            if let done = reverted["result"] as? [String: Any] {
                #expect(done["status"] as? String == "자동 경로로 되돌렸습니다", "\(done)")
                let again = try #require(try await call(service, 67, "edit.undo", ["token": done["undoToken"] as Any])["result"] as? [String: Any])
                #expect(again["status"] as? String == "되돌리기 전의 경로를 다시 그렸습니다", "\(again)")
            } else {
                Issue.record("hop.revert refused: \(reverted) \(redrawnDay)")
            }
        }

        // One letter is not searched, as in the Mac app's field: nothing is asked of any place data.
        let short = try #require(try await call(service, 17, "places.search", ["text": "a", "tripID": tripID])["result"] as? [String: Any])
        #expect((short["places"] as? [Any])?.isEmpty == true)

        // A photo of the trip with its own GPS can be placed on the map.
        let info = try #require(try await call(service, 9, "photo.info", ["photoID": photoIDs[0]])["result"] as? [String: Any])
        #expect(info["canPlaceOnMap"] as? Bool == true, "\(info)")

        // 위치 옮기기 on the map, then ⌘Z: each is a record of 이전 고친 기록, and the route work follows by itself.
        let placed = try #require(try await call(service, 50, "photo.setPlaces", ["places": [["photoID": photoIDs[1], "latitude": 35.01, "longitude": 135.77, "placeName": "산책길"]]])["result"] as? [String: Any])
        let token = try #require(placed["undoToken"] as? String, "\(placed)")
        let afterPlace = try #require(try await call(service, 51, "photo.info", ["photoID": photoIDs[1]])["result"] as? [String: Any])
        #expect((afterPlace["history"] as? [[String: Any]])?.first?["kind"] as? String == "location", "\(afterPlace)")
        let undone = try #require(try await call(service, 52, "edit.undo", ["token": token])["result"] as? [String: Any])
        #expect(undone["undoToken"] as? String != nil, "\(undone)")
        let retimed = try #require(try await call(service, 53, "photo.setTime", ["photoID": photoIDs[1], "time": "2025-11-02T02:30:00Z", "zone": "Asia/Tokyo",
                                                                               "tripID": tripID])["result"] as? [String: Any])
        #expect(retimed["undoToken"] as? String != nil, "\(retimed)")
        // ⌘Z after a time change puts the time back, whether or not the call named the trip.
        func shownTime(_ id: Int, _ photo: String? = nil) async throws -> String? {
            let all = try #require(try await call(service, id, "photos.days")["result"] as? [String: Any])
            let photos = ((all["days"] as? [[String: Any]]) ?? []).flatMap { ($0["photos"] as? [[String: Any]]) ?? [] }
            return photos.first { $0["photoID"] as? String == (photo ?? photoIDs[1]) }?["localTimestamp"] as? String
        }
        let shownNow = try await shownTime(110)
        #expect(shownNow == "2025:11:02 11:30:00", "\(shownNow ?? "nil")")
        let plain = try #require(try await call(service, 111, "photo.setTime", ["photoID": photoIDs[1], "time": "2025-11-02T03:45:00Z", "zone": "Asia/Tokyo"])["result"] as? [String: Any])
        #expect(try await shownTime(112) == "2025:11:02 12:45:00")
        _ = try #require(try await call(service, 113, "edit.undo", ["token": plain["undoToken"] as Any])["result"] as? [String: Any])
        #expect(try await shownTime(114) == shownNow, "undo of a setTime sent without tripID")
        let named = try #require(try await call(service, 115, "photo.setTime", ["photoID": photoIDs[1], "time": "2025-11-02T03:45:00Z", "zone": "Asia/Tokyo",
                                                                               "tripID": tripID])["result"] as? [String: Any])
        _ = try #require(try await call(service, 116, "edit.undo", ["token": named["undoToken"] as Any])["result"] as? [String: Any])
        #expect(try await shownTime(117) == shownNow, "undo of a setTime sent with tripID")
        // 카메라 시계의 시간대: the choices, a change that shows at once, and ⌘Z.
        let zones = try #require(try await call(service, 118, "photo.clockZones", ["photoID": photoIDs[2], "tripID": tripID])["result"] as? [String: Any])
        #expect(zones["available"] as? Bool == true && !((zones["likely"] as? [[String: Any]]) ?? []).isEmpty && !((zones["others"] as? [[String: Any]]) ?? []).isEmpty, "\(zones)")
        let zoned = try #require(try await call(service, 119, "photo.setClockZone", ["photoID": photoIDs[2], "timeZoneID": "America/New_York", "tripID": tripID])["result"] as? [String: Any])
        #expect(zoned["undoToken"] as? String != nil, "\(zoned)")
        let zonesNow = try #require(try await call(service, 125, "photo.clockZones", ["photoID": photoIDs[2]])["result"] as? [String: Any])
        #expect(zonesNow["current"] as? String == "America/New_York", "\(zonesNow)")
        let repeatedZone = try #require(try await call(service, 121, "photo.setClockZone", ["photoID": photoIDs[2], "timeZoneID": "America/New_York"])["result"] as? [String: Any])
        #expect(repeatedZone["undoToken"] == nil || repeatedZone["undoToken"] is NSNull, "reading in the same zone changes nothing: \(repeatedZone)")
        _ = try #require(try await call(service, 122, "edit.undo", ["token": zoned["undoToken"] as Any])["result"] as? [String: Any])
        let zonesBack = try #require(try await call(service, 126, "photo.clockZones", ["photoID": photoIDs[2]])["result"] as? [String: Any])
        #expect(zonesBack["current"] as? String != "America/New_York", "undo of a zone change: \(zonesBack)")
        // The questions after a time change: each names its buttons, and 그대로 lets it go.
        for question in (retimed["followUps"] as? [[String: Any]]) ?? [] {
            #expect(question["acceptTitle"] as? String != nil && question["declineTitle"] as? String != nil, "\(question)")
            let declined = try await call(service, 54, "edit.answer", ["followUpID": question["id"] as Any, "accept": false])
            #expect(declined["result"] != nil, "\(declined)")
        }
        // The edits' route pass runs as a job of its own: other work waits for it.
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            let free = try await call(service, 54, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
            if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
        }

                // 여행에서 빼기, then ⌘Z: the photo leaves the trip (it stays in the library) and comes back.
        // Under a loaded machine the route pass can start again after the wait above: ask again while the core says busy.
        var removed = try await call(service, 70, "trip.removePhotos", ["tripID": tripID, "photoIDs": [photoIDs[5]]])
        for _ in 0..<600 where ((removed["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "busy" {
            try await Task.sleep(for: .milliseconds(50))
            removed = try await call(service, 70, "trip.removePhotos", ["tripID": tripID, "photoIDs": [photoIDs[5]]])
        }
        let out = try #require(removed["result"] as? [String: Any])
        #expect((out["status"] as? String)?.contains("여행에서 뺐습니다") == true, "\(out)")
        let tripAfterOut = try #require(try await call(service, 71, "trip.open", ["tripID": tripID])["result"] as? [String: Any])
        _ = tripAfterOut
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            let free = try await call(service, 72, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
            if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
        }
        // Route work queued by the removal may take the library again between the wait above and the undo: ask again while it is busy.
        var undoAnswer = try await call(service, 73, "edit.undo", ["token": out["undoToken"] as Any])
        for _ in 0..<600 where ((undoAnswer["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String == "busy" {
            try await Task.sleep(for: .milliseconds(50))
            undoAnswer = try await call(service, 73, "edit.undo", ["token": out["undoToken"] as Any])
        }
        let back = try #require(undoAnswer["result"] as? [String: Any], "\(undoAnswer)")
        #expect((back["status"] as? String)?.contains("여행에 되돌렸습니다") == true, "\(back)")
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            let free = try await call(service, 74, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
            if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
        }

        // 사진 폴더 다시 연결: the folder moved (a drive mounted elsewhere); the copy is checked file by file and linked.
        let movedFolder = root.appendingPathComponent("Moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: movedFolder)
        let sourceID = try #require(snapshot.sources.first?.id.uuidString)
        let relinked = try #require(try await call(service, 40, "sources.relink", ["sourceID": sourceID, "path": movedFolder.path])["result"] as? [String: Any])
        #expect(relinked["matched"] as? Int == 6, "\(relinked)")
        let summary = try #require(try await call(service, 41, "library.summary")["result"] as? [String: Any])
        #expect((summary["sources"] as? [[String: Any]])?.first?["isAvailable"] as? Bool == true, "\(summary)")

        // 여행 보내기, then 여행 받기 in another library: the trip arrives as it was worked out, with its photos.
        let tripFile = root.appendingPathComponent("Sent.trailbacktrip")
        // Route work the edits queued may still run: the export waits for it (a busy answer), as the Mac's does.
        var exportAnswer: [String: Any] = [:]
        for _ in 0..<600 {
            exportAnswer = try await call(service, 80, "trip.export", ["tripID": tripID, "path": tripFile.path])
            if ((exportAnswer["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let exporting = try #require(exportAnswer["result"] as? [String: Any], "\(exportAnswer)")
        #expect(exporting["jobID"] != nil, "\(exporting)")
        for _ in 0..<600 {
            try await Task.sleep(for: .milliseconds(50))
            let free = try await call(service, 81, "sources.relink", ["sourceID": UUID().uuidString, "path": "/nonexistent"])
            if ((free["error"] as? [String: Any])?["data"] as? [String: Any])?["kind"] as? String != "busy" { break }
        }
        #expect(FileManager.default.fileExists(atPath: tripFile.path))
        let otherURL = root.appendingPathComponent("Other.trailback")
        _ = try LibrarySession.create(at: otherURL, title: "Other")
        let other = TrailbackService(resources: nil, notify: { _ in })
        _ = try await call(other, 82, "library.open", ["path": otherURL.path])
        let receiving = try #require(try await call(other, 83, "trip.import", ["path": tripFile.path])["result"] as? [String: Any])
        #expect(receiving["jobID"] != nil, "\(receiving)")
        var received: [[String: Any]] = []
        for _ in 0..<600 where received.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            received = try await call(other, 84, "trips.list")["result"] as? [[String: Any]] ?? []
        }
        #expect(received.first?["id"] as? String == tripID, "\(received)")
    }
}
