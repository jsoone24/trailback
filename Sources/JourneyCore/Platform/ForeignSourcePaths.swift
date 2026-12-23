import Foundation

/// Where a photo folder the library recorded on a Mac may be on this computer. A Mac bookmark opens only on
/// a Mac, so off it a folder is looked for by its recorded path: a drive's folder (`/Volumes/<drive>/…`) on
/// each mounted drive, the one named like the Mac's drive first, and a folder in the Mac user's home
/// (`/Users/<name>/…`) in this user's home. Each under the name as recorded and in composed form (a Mac may
/// record Korean names decomposed). Nothing here is read on a Mac, where the bookmark and path still hold.
enum ForeignSourcePaths {
    /// The folders `originalPath` may be at, best first. `roots`: the mounted drives (`mountRoots`).
    static func candidates(for originalPath: String, home: URL, roots: [URL]) -> [URL] {
        let parts = originalPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var found: [URL] = []
        var seen: [[UInt8]] = []
        func add(_ base: URL, _ rest: ArraySlice<String>) {
            guard !rest.isEmpty else { return }
            for names in [Array(rest), rest.map(\.precomposedStringWithCanonicalMapping)] {
                // By the names' own bytes: a Mac compares (and may store) a decomposed name as its composed
                // form, which is the very difference looked for here.
                let key = Array((base.path + "/" + names.joined(separator: "/")).utf8)
                guard !seen.contains(key) else { continue }
                seen.append(key)
                found.append(names.reduce(base) { $0.appendingPathComponent($1, isDirectory: true) })
            }
        }
        if parts.count >= 3, parts[0] == "Volumes" {
            let drive = parts[1]
            let named = roots.filter { $0.lastPathComponent.precomposedStringWithCanonicalMapping == drive.precomposedStringWithCanonicalMapping }
            for root in named + roots.filter({ !named.contains($0) }) { add(root, parts[2...]) }
        } else if parts.count >= 3, parts[0] == "Users" {
            add(home, parts[2...])
        }
        return found
    }

    /// The drives this computer has mounted: on Windows each drive letter that exists, elsewhere the folders
    /// under /mnt, /media and /run/media (and their per-user folders).
    static var mountRoots: [URL] {
        #if os(Windows)
        return "CDEFGHIJKLMNOPQRSTUVWXYZ".map { URL(fileURLWithPath: "\($0):\\", isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        #else
        let user = ProcessInfo.processInfo.environment["USER"] ?? ""
        let bases = ["/mnt", "/media", "/media/\(user)", "/run/media/\(user)"]
        return bases.flatMap { base -> [URL] in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? []
            return names.sorted().filter { !$0.hasPrefix(".") && $0 != user }.map { URL(fileURLWithPath: base).appendingPathComponent($0, isDirectory: true) }
        }
        #endif
    }
}

/// A name the Mac's folder walk never meets: it skips hidden files, and a Mac hides every name that starts
/// with a dot, such as the `._` files it leaves beside each file on an exFAT drive. Other systems show them.
func isDotHidden(_ url: URL) -> Bool { url.lastPathComponent.hasPrefix(".") }
