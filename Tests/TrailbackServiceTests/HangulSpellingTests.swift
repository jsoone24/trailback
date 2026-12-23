import Foundation
#if !os(Windows)
import Testing
@testable import JourneyCore

@Suite struct HangulSpellingTests {
    /// A name made on a Mac (decomposed Hangul) and the same name composed are one file for the Mac and two names elsewhere:
    /// the path the library recorded finds the file whichever way the file is spelled on disk.
    @Test func aRecordedNameFindsTheFileInTheOtherSpelling() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hangul-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let composed = "한글 여행", decomposed = composed.decomposedStringWithCanonicalMapping
        for (onDisk, recorded) in [(decomposed, composed), (composed, decomposed)] {
            let folder = root.appendingPathComponent(onDisk, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("사진.jpg".decomposedStringWithCanonicalMapping)
            try Data([1]).write(to: file)
            let found = try SafePath.resolve("\(recorded)/\("사진.jpg".precomposedStringWithCanonicalMapping)", under: root)
            #expect(FileManager.default.fileExists(atPath: found.path))
            try FileManager.default.removeItem(at: folder)
        }
    }
}
#endif
