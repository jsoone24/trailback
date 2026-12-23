import Foundation
#if canImport(CVolumeID)
import CVolumeID
#endif

/// A folder's photos looked at with one listing of the folder instead of one call per file. On Windows the listing returns
/// each file's size and time with its name, and a library of thousands of originals is read in a few calls instead of
/// thousands (a call per file costs 0.2 to 0.3 ms there, with the virus check beside it). The date comes from the same
/// calibrated conversion as `FastFingerprint`, so it equals Foundation's value to the last bit; a file the listing does not
/// answer for (another spelling of the name, a link, a cloud placeholder, a folder that does not resolve) is read one at a time.
enum BatchFingerprint {
    struct Entry: Sendable { let bytes: Int; let ticks: Int64; let attributes: UInt32 }
    typealias Lister = @Sendable (URL) -> [String: Entry]?

    /// Attribute bits that send a file to the one-at-a-time read: folder, reparse point (link), offline, recall on open or on data access.
    static let slowAttributes: UInt32 = 0x10 | 0x400 | 0x1000 | 0x40000 | 0x400000

    /// Fingerprints of `paths` (relative to the source folder), in order. `resolve` is the safe path of one (nil when unsafe or
    /// missing), `single` the one-at-a-time read, `convert` the calibrated tick conversion.
    static func fingerprints(of paths: [String], resolve: (String) -> URL?, single: (String) -> FileFingerprint?,
                             convert: @Sendable (Int64) -> Date, lister: Lister) -> [FileFingerprint?] {
        // The folders, by the relative folder of each file; one resolved path stands for the folder (links on the way
        // to it are refused there, as for each file before).
        var listings: [String: [String: Entry]?] = [:]
        var result: [FileFingerprint?] = []
        result.reserveCapacity(paths.count)
        var singles = 0, unlisted = 0, slow = 0, listingMilliseconds = 0
        let began = Date()
        defer {
            // TRAILBACK_SNAPSHOT_TRACE=1: how many files went to the one-at-a-time read, and why.
            if ProcessInfo.processInfo.environment["TRAILBACK_SNAPSHOT_TRACE"] != nil {
                FileHandle.standardError.write(Data("fingerprints batch: \(paths.count) files, \(listings.count) folders, \(singles) one at a time (\(unlisted) not in their folder's listing, \(slow) with slow attributes), listing \(listingMilliseconds) ms of \(Int(Date().timeIntervalSince(began) * 1000)) ms\n".utf8))
            }
        }
        for path in paths {
            let split = path.lastIndex(of: "/")
            let folderKey = split.map { String(path[..<$0]) } ?? ""
            let name = split.map { String(path[path.index(after: $0)...]) } ?? path
            if listings[folderKey] == nil {
                let listingBegan = Date()
                defer { listingMilliseconds += Int(Date().timeIntervalSince(listingBegan) * 1000) }
                if let file = resolve(path), let listed = lister(file.deletingLastPathComponent()) {
                    // Windows names are not case-sensitive; the key is the lower-cased name.
                    listings[folderKey] = .some(Dictionary(listed.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first }))
                } else {
                    listings[folderKey] = .some(nil)
                }
            }
            if let table = listings[folderKey] ?? nil, let entry = table[name.lowercased()], entry.attributes & slowAttributes == 0, entry.bytes >= 0 {
                result.append(FileFingerprint(bytes: entry.bytes, modified: convert(entry.ticks)))
            } else {
                singles += 1
                if let table = listings[folderKey] ?? nil, let entry = table[name.lowercased()] { if entry.attributes & slowAttributes != 0 { slow += 1 } } else { unlisted += 1 }
                result.append(single(path))
            }
        }
        return result
    }

    /// Parses the lines `cvolumeid_list_dir` writes.
    static func parse(_ text: String) -> [String: Entry] {
        var table: [String: Entry] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count == 4, let bytes = Int(parts[1]), let ticks = Int64(parts[2]), let attributes = UInt32(parts[3]) else { continue }
            table[String(parts[0])] = Entry(bytes: bytes, ticks: ticks, attributes: attributes)
        }
        return table
    }

    #if os(Windows) && canImport(CVolumeID)
    static let windowsLister: Lister = { folder in
        var out: UnsafeMutablePointer<CChar>?
        var length = 0
        guard cvolumeid_list_dir(WindowsFileGuard.mended(folder.path), &out, &length) == 0, let out else { return nil }
        defer { cvolumeid_free(out) }
        return parse(String(cString: out))
    }
    #endif
}
