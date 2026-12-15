import Foundation

public enum SafePath {
    public static func resolve(_ relativePath: String, under root: URL) throws -> URL {
        let components = relativePath.split(separator: "/", omittingEmptySubsequences: false)
        guard !relativePath.isEmpty, !relativePath.hasPrefix("/"), !relativePath.contains("\0"),
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw LibraryError.unsafePath(relativePath)
        }
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var ancestor = base
        for component in components {
            ancestor.appendPathComponent(String(component))
            if (try? ancestor.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                throw LibraryError.unsafePath(relativePath)
            }
        }
        let candidate = ancestor.standardizedFileURL.resolvingSymlinksInPath()
        guard candidate.path.hasPrefix(base.path + "/") else { throw LibraryError.unsafePath(relativePath) }
        return candidate
    }

    static func relativeLocation(of target: URL, from base: URL) -> String {
        let lhs = base.standardizedFileURL.pathComponents
        let rhs = target.standardizedFileURL.pathComponents
        var common = 0
        while common < min(lhs.count, rhs.count), lhs[common] == rhs[common] { common += 1 }
        return (Array(repeating: "..", count: lhs.count - common) + rhs.dropFirst(common)).joined(separator: "/")
    }
}
