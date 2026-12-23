import Foundation
#if os(Linux)
import Glibc

/// Names a Linux file system can hold that are not UTF-8 (an old archive unpacked on ext4). Foundation's folder listing leaves
/// them out without a word, so a scan counts them itself and says how many it could not look at. The Mac's APFS and Windows
/// keep only names that are text, so there it is nothing.
enum UnreadableNames {
    static func count(under root: URL) -> Int {
        var total = 0
        func walk(_ path: String, depth: Int) {
            guard depth < 64, let dir = opendir(path) else { return }
            defer { closedir(dir) }
            while let entry = readdir(dir) {
                let name = withUnsafePointer(to: &entry.pointee.d_name) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(validatingUTF8: $0) }
                }
                guard let name else { total += 1; continue }
                if name.hasPrefix(".") { continue }
                let child = path + "/" + name
                let type = entry.pointee.d_type
                // Some file systems (NFS, a few XFS) do not say what an entry is: ask for it.
                if type == UInt8(DT_DIR) { walk(child, depth: depth + 1) }
                else if type == UInt8(DT_UNKNOWN) {
                    var info = stat()
                    if lstat(child, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR { walk(child, depth: depth + 1) }
                }
            }
        }
        walk(root.path, depth: 0)
        return total
    }
}
#endif
