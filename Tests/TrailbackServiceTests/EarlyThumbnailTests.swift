import Foundation
import Testing
@testable import JourneyCore
@testable import TrailbackService

@Suite struct EarlyThumbnailTests {
    /// Off the Mac the reading threads write the thumbnails of new photos. Whatever the loop does with a file afterwards
    /// (adds it, defers a young or unfinished one), the Thumbnails folder holds one file for each saved photo and nothing else.
    @Test func thumbnailsMatchTheSavedPhotosOnly() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("early-thumbs-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let old = Date(timeIntervalSinceNow: -3600)
        for n in 0..<20 {
            let file = folder.appendingPathComponent(String(format: "IMG_%03d.jpg", n))
            try PhotoDayTests.jpeg(time: String(format: "2025:11:02 09:%02d:00", n), offset: "+09:00", latitude: 35.0 + Double(n) * 0.001, longitude: 135.76).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        }
        // One file written a moment ago (too young to take) and one cut short (not finished).
        try PhotoDayTests.jpeg(time: "2025:11:02 10:00:00", offset: "+09:00", latitude: 35.1, longitude: 135.76).write(to: folder.appendingPathComponent("young.jpg"))
        let whole = try PhotoDayTests.jpeg(time: "2025:11:02 10:30:00", offset: "+09:00", latitude: 35.2, longitude: 135.76)
        let cut = folder.appendingPathComponent("cut.jpg")
        try whole.prefix(whole.count / 2).write(to: cut)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: cut.path)

        let library = try LibrarySession.create(at: root.appendingPathComponent("Test.trailback"), title: "Test")
        let report = try await library.reference(folder: folder)
        #expect(report.imported == 20)
        let thumbnails = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Test.trailback/Thumbnails").path)
        #expect(thumbnails.count == 20)
        #expect(thumbnails.allSatisfy { $0.hasSuffix(".jpg") && !$0.hasPrefix(".") })
        let snapshot = try await library.snapshot()
        for photo in snapshot.photos {
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Test.trailback/Thumbnails/\(photo.id.uuidString).jpg").path))
        }
    }
}
