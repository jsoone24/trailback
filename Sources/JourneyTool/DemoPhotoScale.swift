import Foundation
import JourneyCore

/// Procedural, uniquely timestamped JPEGs. No personal folder or external media is read.
enum DemoPhotoScale {
    static func make(at root: URL) async throws {
        guard !FileManager.default.fileExists(atPath: root.path) else { throw JourneyTool.ToolError.existingDestination }
        let photos = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let start = calendar.date(from: DateComponents(year: 2025, month: 1, day: 1))!
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let creationStart = ContinuousClock.now
        for day in 0..<365 {
            for item in 0..<7 {
                let date = calendar.date(byAdding: .day, value: day, to: start)!.addingTimeInterval(Double(9 * 3600 + item * 60))
                let name = String(format: "Synthetic-%03d-%02d.jpg", day + 1, item + 1)
                try autoreleasepool {
                    try JourneyTool.makePhoto(at: photos.appendingPathComponent(name), index: item % 4, capture: formatter.string(from: date))
                }
            }
        }
        print("Created 2555 procedural JPEGs across 365 dates in \(creationStart.duration(to: .now))")
        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "Synthetic 365 Days · 2555 Photos")
        let importStart = ContinuousClock.now
        let report = try await library.reference(folder: photos, minimumAge: 0)
        let snapshot = try await library.snapshot()
        let days = Set(snapshot.photos.compactMap(\.metadata.dayKey))
        guard snapshot.photos.count == 2555, days.count == 365,
              Set(snapshot.photos.compactMap(\.contentDigest)).count == 2555 else { throw JourneyTool.ToolError.image }
        print(report.summary)
        print("Import + snapshot: \(importStart.duration(to: .now)); \(days.count) dates; all hashes distinct")
        print(library.url.path)
    }
}
