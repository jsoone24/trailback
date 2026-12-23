import Foundation
import Testing
@testable import JourneyCore

@Suite struct FingerprintTests {
    /// The one-lstat read must give the very values Foundation's resource keys give, or every photo of an
    /// existing library would look changed. Times with a fraction of a second, as real files carry.
    @Test func quickReadMatchesFoundation() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fingerprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for n in 0..<60 {
            let file = folder.appendingPathComponent("f\(n).bin")
            try Data(repeating: UInt8(n), count: n * 37).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.123_456 + Double(n) * 1234.567_89)], ofItemAtPath: file.path)
        }
        for n in 0..<60 {
            let file = folder.appendingPathComponent("f\(n).bin")
            let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let read = try FileFingerprint.read(file)
            #expect(read.bytes == values.fileSize)
            #expect(read.modified == values.contentModificationDate)
        }
    }
}
