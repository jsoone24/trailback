import Foundation
import Testing
import JourneyCore
@testable import TrailbackService

/// A big library of synthetic photos through the service, timed per call. Off by default (it takes minutes):
/// `TRAILBACK_SCALE=20000 swift test --filter ScaleTests` prints each step's seconds.
struct ScaleTests {
    private func call(_ service: TrailbackService, _ id: Int, _ method: String, _ params: [String: Any]? = nil) async throws -> [String: Any] {
        var request: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method]
        if let params { request["params"] = params }
        let data = try #require(await service.handle(try JSONSerialization.data(withJSONObject: request)))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aLargeLibraryStaysQuick() async throws {
        guard let raw = ProcessInfo.processInfo.environment["TRAILBACK_SCALE"], let count = Int(raw), count > 0 else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trailbackd-scale-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("사진 📷", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = ContinuousClock()
        func seconds(_ d: Duration) -> String { String(format: "%.2f s", Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18) }
        func timed<T>(_ label: String, _ body: () async throws -> T) async rethrows -> T {
            let start = clock.now
            let value = try await body()
            print("SCALE \(count) \(label): \(seconds(start.duration(to: clock.now)))")
            return value
        }
        // Eleven days, walking north through Kyoto: `count` photos spread over their daylight hours.
        let days = 11, perDay = max(1, count / days)
        var index = 0
        try await timed("write files") {
            for day in 0..<days {
                for n in 0..<perDay {
                    let minute = (n * 600) / perDay
                    let file = folder.appendingPathComponent(String(format: "IMG_%06d.jpg", index))
                    try PhotoDayTests.jpeg(time: String(format: "2025:11:%02d %02d:%02d:00", 2 + day, 8 + minute / 60, minute % 60), offset: "+09:00",
                                           latitude: 35.0 + Double(day) * 0.05 + Double(n) * 0.00005, longitude: 135.76 + Double(n % 40) * 0.0004).write(to: file)
                    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: file.path)
                    index += 1
                }
            }
        }
        let libraryURL = root.appendingPathComponent("Scale.trailback")
        let library = try LibrarySession.create(at: libraryURL, title: "Scale")
        let report = try await timed("reference folder") { try await library.reference(folder: folder) }
        print("SCALE imported \(report.imported)")
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Journey/Resources")
        let service = TrailbackService(resources: resources)
        _ = try await timed("library.open") { try await call(service, 1, "library.open", ["path": libraryURL.path]) }
        let snapshot = try await library.snapshot()
        let ids = snapshot.photos.map(\.id.uuidString)
        let saved = try await timed("trip.save") { try await call(service, 2, "trip.save", ["title": "규모", "start": "2025-11-02", "end": "2025-11-12",
            "zone": "Asia/Tokyo", "photoIDs": ids, "sourceIDs": [String]()]) }
        let tripID = try #require((saved["result"] as? [String: Any])?["id"] as? String, "\(saved)")
        let opened = try await timed("trip.open") { try await call(service, 3, "trip.open", ["tripID": tripID]) }
        let dayID = try #require(((opened["result"] as? [String: Any])?["days"] as? [[String: Any]])?.first?["id"] as? String)
        _ = try await timed("day.photos") { try await call(service, 4, "day.photos", ["tripID": tripID, "day": dayID]) }
        _ = try await timed("day.itinerary") { try await call(service, 5, "day.itinerary", ["tripID": tripID, "day": dayID]) }
        _ = try await timed("trip.map") { try await call(service, 6, "trip.map", ["tripID": tripID]) }
        _ = try await timed("photos.days") { try await call(service, 7, "photos.days", [:]) }
        let groups = try await timed("map.photoGroups") { try await call(service, 8, "map.photoGroups", ["tripID": tripID,
            "viewport": ["latitude": 35.1, "longitude": 135.77, "latitudeSpan": 0.5, "longitudeSpan": 0.5, "width": 1200, "height": 800]]) }
        #expect(groups["error"] == nil, "\(groups)")
    }
}
