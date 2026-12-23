import Foundation
import Testing
@testable import JourneyCore

#if !os(Windows)

@Suite struct NoFoundationFileSwapTests {
    /// Windows Foundation does not implement `replaceItemAt` (it stops the whole program with `fatalError`, which no `try?` catches),
    /// and its `.atomic` write fails on exFAT drives. Every file written whole or replaced in the core goes through `ReplaceableFile`;
    /// this reads the sources so that a direct call cannot come back unseen.
    @Test func theCoreNeverCallsFoundationsFileSwapDirectly() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let forbidden = ["replaceItemAt(", "replaceItem(at", "trashItem(", "options: .atomic", "options: [.atomic"]
        var found: [String] = []
        for folder in ["JourneyCore", "TrailbackService", "trailbackd", "LinuxImaging"] {
            let root = sources.appendingPathComponent(folder, isDirectory: true)
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" && file.lastPathComponent != "ReplaceableFile.swift" {
                let text = try String(contentsOf: file, encoding: .utf8)
                for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
                    let code = line.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false).first.map(String.init) ?? ""
                    if line.trimmingCharacters(in: .whitespaces).hasPrefix("//") { continue }
                    if forbidden.contains(where: { code.contains($0) || line.contains($0) && !line.contains("//") }) {
                        found.append("\(folder)/\(file.lastPathComponent):\(number + 1)")
                    }
                }
            }
        }
        #expect(found.isEmpty, "Use ReplaceableFile.write / .replace instead: \(found)")
    }

    /// On Windows `stat` has a 32-bit size: it fails with EOVERFLOW for a file over 2 GB, which made a 3 GB place store and a 29 GB
    /// road store look missing. A size that can be large is read with `WindowsFileGuard.fileSize`; `st_size` stays only where the
    /// file is small by construction (a pack chunk), the Linux-only fingerprint, and the lock file's emptiness check.
    @Test func sizesOfBigFilesAreNeverReadThroughStat() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let allowed: Set<String> = ["WindowsFileGuard.swift", "FileFingerprint.swift", "HostedRoadPackClient.swift", "NativePhotoFeatureCache.swift"]
        var found: [String] = []
        for folder in ["JourneyCore", "TrailbackService", "trailbackd", "LinuxImaging"] {
            guard let walker = FileManager.default.enumerator(at: sources.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" && !allowed.contains(file.lastPathComponent) {
                let text = try String(contentsOf: file, encoding: .utf8)
                for (number, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                where line.contains("st_size") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    found.append("\(folder)/\(file.lastPathComponent):\(number + 1)")
                }
            }
        }
        #expect(found.isEmpty, "Read a size with WindowsFileGuard.fileSize(atPath:): \(found)")
    }

    /// Off the Mac, Foundation's `DateFormatter` stops the whole program for about a quarter of the world's time zones. A formatter
    /// that holds a zone is a `ZoneFormatter`; `DateFormatter` stays only where the zone is written out as GMT within the next lines.
    @Test func noFoundationFormatterHoldsAnOwnersTimeZone() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        var found: [String] = []
        for folder in ["JourneyCore", "TrailbackService", "trailbackd", "LinuxImaging"] {
            guard let walker = FileManager.default.enumerator(at: sources.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in walker where file.pathExtension == "swift" && file.lastPathComponent != "ZoneFormatter.swift" {
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                for (number, line) in lines.enumerated() where line.contains("DateFormatter()") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    let made = line.replacingOccurrences(of: "ISO8601DateFormatter()", with: "")
                    guard made.contains("DateFormatter()") else { continue }
                    let next = lines[number..<min(number + 5, lines.count)].joined(separator: "\n")
                    if !(next.contains("timeZone = .gmt") || next.contains("timeZone = TimeZone(secondsFromGMT: 0)")) {
                        found.append("\(folder)/\(file.lastPathComponent):\(number + 1)")
                    }
                }
            }
        }
        #expect(found.isEmpty, "Use ZoneFormatter for a time zone that is not GMT: \(found)")
    }
}
#endif

/// A file over 2 GB (sparse where the file system allows it) has its real size read.
@Suite struct BigFileSizeTests {
    @Test func aFileOverTwoGigabytesHasItsSize() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("big-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: path) }
        #expect(FileManager.default.createFile(atPath: path.path, contents: nil))
        let handle = try FileHandle(forWritingTo: path)
        let size: UInt64 = 3 << 30
        try handle.truncate(atOffset: size)
        try handle.close()
        #expect(WindowsFileGuard.fileSize(atPath: path.path) == Int64(size))
        #expect(WindowsFileGuard.fileSize(atPath: path.path + ".missing") == nil)
    }
}

