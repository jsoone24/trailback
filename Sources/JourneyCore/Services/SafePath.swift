import Foundation
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

public enum SafePath {
    public static func resolve(_ relativePath: String, under root: URL) throws -> URL {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LibraryError.unsafePath(relativePath)
        }
        #if os(Windows)
        // Built from the backslash spelling: a `X:/…` or `//host/share/…` path made into a URL and back loses its front
        // (`X:` is read as a scheme, the first slash of a share is dropped), and the file is then looked for in the wrong place.
        var native = root.standardizedFileURL.path.replacingOccurrences(of: "/", with: "\\")
        while native.count > 3, native.hasSuffix("\\") { native.removeLast() }
        for component in components {
            let before = native
            native += native.hasSuffix("\\") ? String(component) : "\\" + String(component)
            #if canImport(CVolumeID)
            // There and no link: one look instead of three.
            let attributes = cvolumeid_file_attributes(native)
            if attributes >= 0, attributes & 0x400 == 0 { continue }
            #endif
            native = otherSpelling(of: String(component), after: before, current: native, exists: { FileManager.default.fileExists(atPath: $0) }, separator: "\\")
            if isLink(native) {
                throw LibraryError.unsafePath(relativePath)
            }
        }
        return URL(fileURLWithPath: native, isDirectory: false)
        #else
        let base = resolvedRoot(root)
        // Path strings and lstat, like Windows: NSURL resource values per component grew slower with every scan in one Mac process.
        var native = base.path
        for component in components {
            let before = native
            native += native.hasSuffix("/") ? String(component) : "/" + String(component)
            var info = stat()
            var found = lstat(native, &info) == 0
            #if !canImport(Darwin)
            // The name as written is looked at once; only a name that is not there tries the other Hangul spelling.
            if !found {
                native = otherSpelling(of: String(component), after: before, current: native, exists: { lstat($0, &info) == 0 }, separator: "/")
                found = lstat(native, &info) == 0
            }
            #endif
            if found, (info.st_mode & S_IFMT) == S_IFLNK {
                throw LibraryError.unsafePath(relativePath)
            }
        }
        let ancestor = URL(fileURLWithPath: native, isDirectory: false)
        // Each component was just looked at and none is a link, and `base` is resolved: what is left to resolve is already
        // the answer (resolving it again looked at every folder above the file once more, for every photo of a scan).
        let candidate = ancestor.standardizedFileURL
        guard candidate.path.hasPrefix(prefix(of: base)) else { throw LibraryError.unsafePath(relativePath) }
        return candidate
        #endif
    }

    #if !canImport(Darwin)
    /// A name made on a Mac keeps Hangul in its decomposed form (NFD) and a name typed elsewhere in the composed form (NFC): the
    /// Mac's file system reads both as one name, Windows and Linux do not. When the name as recorded is not there and the other
    /// spelling is, that one is meant. Looked for only when the recorded name is missing, so a present file costs nothing more.
    private static func otherSpelling(of component: String, after parent: String, current: String, exists: (String) -> Bool, separator: String) -> String {
        if exists(current) { return current }
        let joiner = parent.hasSuffix(separator) ? parent : parent + separator
        for other in [component.precomposedStringWithCanonicalMapping, component.decomposedStringWithCanonicalMapping] where !other.unicodeScalars.elementsEqual(component.unicodeScalars) {
            if exists(joiner + other) { return joiner + other }
        }
        return current
    }
    #endif

    #if os(Windows)
    /// Whether a path is a link. One attribute read does not open the file (Foundation's resource values do, and every open is
    /// scanned by Defender); only a path with the reparse-point bit set is looked at the long way.
    private static func isLink(_ native: String) -> Bool {
        #if canImport(CVolumeID)
        let attributes = cvolumeid_file_attributes(native)
        if attributes >= 0, attributes & 0x400 == 0 { return false }
        #endif
        return (try? URL(fileURLWithPath: native).resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
    }
    #endif

    /// The root with its links followed, remembered for a few seconds: a scan asks about thousands of files under one root,
    /// and following the links of every folder above it each time is most of the work of a stat-bound file system (Windows).
    private static let rootCache = RootCache()
    private final class RootCache: @unchecked Sendable {
        private let lock = NSLock()
        private var key: String?, value: URL?, at = Date.distantPast
        func get(_ root: URL) -> URL {
            let path = root.path
            lock.lock()
            if key == path, let value, Date().timeIntervalSince(at) < 3 { lock.unlock(); return value }
            lock.unlock()
            let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
            lock.lock(); key = path; value = resolved; at = Date(); lock.unlock()
            return resolved
        }
    }
    private static func resolvedRoot(_ root: URL) -> URL { rootCache.get(root) }

    /// Whether `child` is `parent` or lies inside it. Windows names its files without regard to case, so there `C:\Photos` and
    /// `c:\photos` are one folder; elsewhere the spelling must match, as before.
    public static func isSameOrInside(_ child: URL, of parent: URL) -> Bool {
        var lhs = child.path, rhs = parent.path
        #if os(Windows)
        lhs = lhs.lowercased(); rhs = rhs.lowercased()
        #endif
        while rhs.count > 1, rhs.hasSuffix("/") { rhs.removeLast() }
        return lhs == rhs || lhs.hasPrefix(rhs.hasSuffix("/") ? rhs : rhs + "/")
    }

    /// A folder's path as the front of the paths below it: `/a/b/`, and for a drive root (`X:/`) just that, not `X://`.
    public static func prefix(of folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// The part of `file`'s path below `root`, or nil when it lies elsewhere. On Windows the drive letter's case and a leading
    /// slash (`/X:/`) do not tell folders apart; elsewhere the paths must match as written.
    static func relative(of file: URL, under root: URL) -> String? {
        let front = prefix(of: root)
        let path = file.standardizedFileURL.path
        if path.hasPrefix(front) { return String(path.dropFirst(front.count)) }
        #if os(Windows)
        // Spellings of one place: `X:/` and `X://`, `/X:/`, a different case of the drive letter, backslashes.
        func plain(_ text: String) -> String {
            var text = text.replacingOccurrences(of: "\\", with: "/")
            if text.hasPrefix("/"), text.dropFirst().dropFirst().first == ":" { text.removeFirst() }
            let head = text.hasPrefix("//") ? "//" : ""
            var rest = String(text.dropFirst(head.count))
            while rest.contains("//") { rest = rest.replacingOccurrences(of: "//", with: "/") }
            return head + rest
        }
        var fronts = [plain(front), plain(root.path), plain(root.standardizedFileURL.path)]
        fronts = fronts.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        for text in [plain(path), plain(file.path)] {
            for front in fronts where text.lowercased().hasPrefix(front.lowercased()) { return String(text.dropFirst(front.count)) }
        }
        #endif
        return nil
    }

    static func relativeLocation(of target: URL, from base: URL) -> String {
        let lhs = base.standardizedFileURL.pathComponents
        let rhs = target.standardizedFileURL.pathComponents
        var common = 0
        while common < min(lhs.count, rhs.count), lhs[common] == rhs[common] { common += 1 }
        return (Array(repeating: "..", count: lhs.count - common) + rhs.dropFirst(common)).joined(separator: "/")
    }
}
