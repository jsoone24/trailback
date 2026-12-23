import Foundation

// These read file times with lstat and st_mtim (POSIX); Windows has neither.
#if !os(Windows)
import Testing
@testable import JourneyCore

@Suite struct BatchFingerprintTests {
    /// A folder listing stands in for the Windows one: each file's size and time as ticks from lstat. The fingerprints the
    /// batch gives must be the very ones the one-at-a-time read gives, folder by folder, with files the listing does not
    /// name (and a link) going the one-at-a-time way.
    @Test func aListingGivesTheSameFingerprintsAsOneByOne() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("batch-fp-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var paths: [String] = []
        for folder in ["a", "b/c"] {
            let url = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for n in 0..<30 {
                let file = url.appendingPathComponent("IMG_\(n).JPG")
                try Data(repeating: 7, count: 10 + n).write(to: file)
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000.123_456 + Double(n) * 91.234_567_8)], ofItemAtPath: file.path)
                paths.append("\(folder)/IMG_\(n).JPG")
            }
        }
        paths.append("a/missing.JPG")
        let lister: BatchFingerprint.Lister = { folder in
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
            var table: [String: BatchFingerprint.Entry] = [:]
            for name in names {
                var info = stat()
                guard lstat(folder.appendingPathComponent(name).path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { continue }
                #if canImport(Darwin)
                let mtime = info.st_mtimespec
                #else
                let mtime = info.st_mtim
                #endif
                let ticks = Int64(mtime.tv_sec) * 10_000_000 + Int64(mtime.tv_nsec) / 100 + FastFingerprint.epochTicks
                table[name] = BatchFingerprint.Entry(bytes: Int(info.st_size), ticks: ticks, attributes: 0)
            }
            return table
        }
        // The conversion Foundation's date matches on this platform.
        let convert = FastFingerprint.conversions[2]
        let single: (String) -> FileFingerprint? = { try? FileFingerprint.read(root.appendingPathComponent($0)) }
        let batch = BatchFingerprint.fingerprints(of: paths, resolve: { root.appendingPathComponent($0) }, single: single, convert: convert, lister: lister)
        #expect(batch.count == paths.count)
        for (path, fingerprint) in zip(paths, batch) {
            #expect(fingerprint == single(path), "\(path)")
        }
        #expect(batch.last! == nil)
    }

    @Test func theLinesOfAListingAreRead() {
        let table = BatchFingerprint.parse("a b.jpg\t12\t133000000000000000\t32\nfolder\t0\t133000000000000001\t16\nbad line\n")
        #expect(table["a b.jpg"]?.bytes == 12)
        #expect(table["a b.jpg"]?.ticks == 133_000_000_000_000_000)
        #expect(table["folder"]?.attributes == 16)
        #expect(table.count == 2)
    }
}

#endif
