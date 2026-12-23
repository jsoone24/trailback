import Foundation

/// Whether a library may use the log (WAL) journal mode during an import. The log mode keeps a shared-memory file beside the
/// database, which a network share or a folder a sync service watches does not serve safely, so those libraries keep the
/// default journal. Used off the Mac only; the Mac import never switches the mode.
enum ImportLogMode {
    static func allowed(forLibrary url: URL) -> Bool {
        let path = url.path
        if path.hasPrefix("\\\\") || path.hasPrefix("//") { return false }
        let synced = ["onedrive", "dropbox", "mobile documents", "icloud", "google drive", "googledrive", "pcloud", "nextcloud", "owncloud", "box sync"]
        let lowered = path.lowercased()
        if synced.contains(where: { lowered.contains($0) }) { return false }
        #if os(Linux)
        // The file system of the longest mount point holding the library, from /proc/mounts.
        if let mounts = try? String(contentsOfFile: "/proc/mounts", encoding: .utf8) {
            var best = (length: -1, type: "")
            for line in mounts.split(separator: "\n") {
                let fields = line.split(separator: " ")
                guard fields.count >= 3 else { continue }
                let point = String(fields[1]).replacingOccurrences(of: "\\040", with: " ")
                let holds = point == "/" || path == point || path.hasPrefix(point + "/")
                if holds, point.count > best.length { best = (point.count, String(fields[2])) }
            }
            // nfs, smb/cifs, fuse (sshfs and cloud mounts), 9p (WSL's view of Windows drives)
            let remote = ["nfs", "nfs4", "cifs", "smb3", "smbfs", "9p", "afs", "ceph"]
            if remote.contains(best.type) || best.type.hasPrefix("fuse") { return false }
        }
        #endif
        return true
    }
}
