import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// 책 만들기 through the service as the Windows screen drives it, with the screen drawing the map pictures.
struct BookTests {
    /// What the core wrote to the screen besides answers: notifications and its own requests.
    final class Screen: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [[String: Any]] = []
        var service: TrailbackService?
        /// How the screen answers map.snapshot: a picture of the asked frame, or an error (offline).
        var draws = true
        let folder: URL
        init(folder: URL) { self.folder = folder }

        func received(_ data: Data) {
            guard let line = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            lock.lock(); lines.append(line); lock.unlock()
            guard line["method"] as? String == "map.snapshot", let id = line["id"] as? String,
                  let params = line["params"] as? [String: Any], let frame = params["frame"] else { return }
            var answer: [String: Any] = ["jsonrpc": "2.0", "id": id]
            if draws {
                let file = folder.appendingPathComponent("map-\(id).jpg")
                try? Self.mapPicture.write(to: file)
                answer["result"] = ["path": file.path, "frame": frame, "attribution": "© OpenFreeMap © OpenStreetMap"]
            } else {
                answer["error"] = ["code": -32000, "message": "offline"]
            }
            let reply = try! JSONSerialization.data(withJSONObject: answer)
            Task { [service] in _ = await service?.handle(reply) }
        }

        /// A 32x18 blue picture with a light line: not the photos' own bytes, so it is its own image in the PDF.
        static let mapPicture = Data(base64Encoded: "/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBQYFBAYGBQYHBwYIChAKCgkJChQODwwQFxQYGBcUFhYaHSUfGhsjHBYWICwgIyYnKSopGR8tMC0oMCUoKSj/2wBDAQcHBwoIChMKChMoGhYaKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCj/wAARCAASACADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwClRWp/bt3/AM8dO/8ABdb/APxFH9u3f/PHTv8AwXW//wARX015dvx/4B83aPf8P+CZdFan9u3f/PHTv/Bdb/8AxFH9u3f/ADx07/wXW/8A8RReXb8f+AFo9/w/4Jl0UUVRAUUUUAf/2Q==")!

        func all(_ method: String) -> [[String: Any]] {
            lock.lock(); defer { lock.unlock() }
            return lines.filter { $0["method"] as? String == method }
        }

        func done(_ jobID: String) async throws -> [String: Any] {
            for _ in 0..<600 {
                if let line = all("job.done").first(where: { ($0["params"] as? [String: Any])?["jobID"] as? String == jobID }) {
                    return try #require(line["params"] as? [String: Any])
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            Issue.record("job \(jobID) did not end"); return [:]
        }
    }

    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            Issue.record("\(method): \(String(decoding: data, as: UTF8.self))"); throw CancellationError()
        }
        return object
    }

    @Test func aBookIsMadeWithTheScreensMapPicturesAndSaved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-book-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("Kyoto", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var index = 0
        for day in 2...3 {
            for hour in [10, 11, 12] {
                let file = folder.appendingPathComponent(String(format: "IMG_%04d.jpg", index))
                try PhotoDayTests.jpeg(time: String(format: "2025:11:%02d %02d:00:00", day, hour), offset: "+09:00",
                                       latitude: 35.0 + Double(index) * 0.004, longitude: 135.76).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
                index += 1
            }
        }
        let libraryURL = root.appendingPathComponent("Photos.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Photos")
        _ = try await library.reference(folder: folder)

        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let screen = Screen(folder: root)
        let service = TrailbackService(resources: resources, previewDirectory: root.appendingPathComponent("previews"),
                                       notify: { screen.received($0) })
        screen.service = service
        _ = try #require(try await call(service, 1, "library.open", ["path": libraryURL.path])["result"] as? [String: Any])
        let photoIDs = try await library.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id.uuidString)
        let saved = try await call(service, 2, "trip.save", ["title": "교토", "start": "2025-11-02", "end": "2025-11-03", "zone": "Asia/Tokyo",
            "photoIDs": photoIDs, "sourceIDs": [String]()])
        let tripID = try #require((saved["result"] as? [String: Any])?["id"] as? String, "\(saved)")

        // A trip never made into a book: every day with photos, all chosen, titled after the trip.
        let first = try #require(try await call(service, 3, "book.composition", ["tripID": tripID, "day": "2025-11-03"])["result"] as? [String: Any])
        #expect(first["title"] as? String == "교토")
        let order = try #require(first["order"] as? [String])
        #expect(order.count == 2)
        #expect(first["selected"] as? [String] == order)
        #expect(first["offeredDay"] as? String == order.last)
        #expect(first["revisionID"] == nil)
        let days = try #require(first["days"] as? [[String: Any]])
        #expect(days.map { $0["title"] as? String } == ["2025-11-02", "2025-11-03"])
        #expect((days.first?["detail"] as? String)?.contains("3") == true)

        // The composition saves; read again it comes back as saved.
        let settings: [String: Any] = ["tripID": tripID, "title": "교토 책", "layout": "journal", "includesMap": true, "order": Array(order.reversed()),
                                       "selected": [order[0]]]
        let revision = try #require(try await call(service, 4, "book.saveComposition", settings)["result"] as? [String: Any])
        let again = try #require(try await call(service, 5, "book.composition", ["tripID": tripID])["result"] as? [String: Any])
        #expect(again["revisionID"] as? String == revision["revisionID"] as? String)
        #expect(again["title"] as? String == "교토 책")
        #expect(again["order"] as? [String] == Array(order.reversed()))
        #expect(again["selected"] as? [String] == [order[0]])

        // The preview: its map pictures come from the screen.
        var render = settings; render["selected"] = order
        let started = try #require(try await call(service, 6, "book.render", render)["result"] as? [String: Any])
        let done = try await screen.done(try #require(started["jobID"] as? String))
        #expect(done["outcome"] as? String == "done", "\(done)")
        let book = try #require(done["book"] as? [String: Any])
        let asked = screen.all("map.snapshot")
        #expect(!asked.isEmpty)
        let params = try #require(asked.first?["params"] as? [String: Any])
        #expect(params["width"] as? Int == 800 && params["height"] as? Int == 449 && params["style"] as? String == "light")
        let pdfPath = try #require(book["pdfPath"] as? String)
        let pdf = try Data(contentsOf: URL(fileURLWithPath: pdfPath))
        #expect(pdf.starts(with: Data("%PDF".utf8)))
        #expect((book["pageCount"] as? Int ?? 0) > 1)
        // Every map picture the screen drew was read and removed.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix("map-") }.isEmpty)

        // Offline screen (a fresh core, so no picture is kept from before): the same book prints schematic maps.
        let offlineScreen = Screen(folder: root)
        offlineScreen.draws = false
        let offlineService = TrailbackService(resources: resources, previewDirectory: root.appendingPathComponent("previews2"),
                                              notify: { offlineScreen.received($0) })
        offlineScreen.service = offlineService
        _ = try await call(offlineService, 1, "library.open", ["path": libraryURL.path])
        let second = try #require(try await call(offlineService, 7, "book.render", render)["result"] as? [String: Any])
        let schematic = try await offlineScreen.done(try #require(second["jobID"] as? String))
        #expect(schematic["outcome"] as? String == "done", "\(schematic)")
        #expect(!offlineScreen.all("map.snapshot").isEmpty)
        let plain = try #require((schematic["book"] as? [String: Any])?["pdfPath"] as? String)
        let plainPDF = try Data(contentsOf: URL(fileURLWithPath: plain))
        // Image objects in the file, however the PDF writer lays them out (Core Graphics on the Mac, PDFWriter elsewhere).
        func pictures(_ data: Data) -> Int {
            ["/Subtype /Image", "/Subtype/Image"].reduce(0) { count, word in
                var found = 0, rest = data[...]
                while let range = rest.range(of: Data(word.utf8)) { found += 1; rest = rest[range.upperBound...] }
                return count + found
            }
        }
        #expect(pictures(pdf) > pictures(plainPDF), "pictures \(pictures(pdf)) vs schematic \(pictures(plainPDF))")

        // PDF로 저장… writes the preview's bytes as a new file.
        let target = root.appendingPathComponent("교토.pdf")
        let written = try #require(try await call(service, 8, "book.savePDF", ["pdfPath": pdfPath, "to": target.path])["result"] as? [String: Any])
        #expect(written["saved"] as? Bool == true)
        #expect(try Data(contentsOf: target) == pdf)
        // Not over a file that is there.
        let twice = try await call(service, 9, "book.savePDF", ["pdfPath": pdfPath, "to": target.path])
        #expect(twice["error"] != nil)
    }
}
