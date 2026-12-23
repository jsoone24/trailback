import Foundation

// These read file times with lstat and st_mtim (POSIX); Windows has neither.
#if !os(Windows)
import Testing
@testable import JourneyCore

@Suite struct FastFingerprintTests {
    /// Foundation's date for a file's modification time, rebuilt from the ticks a Windows file would carry for it:
    /// at least one of the conversions must give the very same `Date`, or the quick read could never switch on.
    @Test func aConversionMatchesFoundationsDate() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fast-fingerprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var matching = Set(FastFingerprint.conversions.indices)
        for n in 0..<30 {
            let file = folder.appendingPathComponent("f\(n).bin")
            try Data([1]).write(to: file)
            // Times on a 100-nanosecond grid, as NTFS keeps them.
            let time = Date(timeIntervalSince1970: 1_700_000_000 + Double(n) * 1234.567_891_2)
            try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: file.path)
            let foundation = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate!
            var info = stat()
            #expect(lstat(file.path, &info) == 0)
            #if canImport(Darwin)
            let mtime = info.st_mtimespec
            #else
            let mtime = info.st_mtim
            #endif
            let ticks = (Int64(mtime.tv_sec) * 10_000_000 + Int64(mtime.tv_nsec) / 100) + FastFingerprint.epochTicks
            matching = matching.filter { FastFingerprint.conversions[$0](ticks) == foundation }
        }
        #expect(!matching.isEmpty)
    }
}

#endif
