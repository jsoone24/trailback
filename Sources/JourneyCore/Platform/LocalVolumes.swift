import Foundation
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

#if !canImport(Darwin)
/// The roots of the local drives a person connects, as the Mac's `mountedVolumeURLs` gives them under /Volumes: the startup
/// drive and network shares are never in the list. Only mount tables and drive types are read; no drive is opened or listed.
enum LocalVolumes {
    static func roots() -> [URL] {
        #if os(Windows) && canImport(CVolumeID)
        var buffer = [CChar](repeating: 0, count: 512)
        let length = cvolumeid_local_drives(&buffer, buffer.count)
        guard length > 0 else { return [] }
        return String(cString: buffer).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        #elseif os(Linux)
        guard let mounts = try? String(contentsOfFile: "/proc/mounts", encoding: .utf8) else { return [] }
        let remote = ["nfs", "nfs4", "cifs", "smb3", "smbfs", "afs", "ceph"]
        var found = Set<String>()
        for line in mounts.split(separator: "\n") {
            let fields = line.split(separator: " ")
            guard fields.count >= 3 else { continue }
            let point = String(fields[1]).replacingOccurrences(of: "\\040", with: " "), type = String(fields[2])
            guard ["/mnt/", "/media/", "/run/media/"].contains(where: { point.hasPrefix($0) }) else { continue }
            if remote.contains(type) || type.hasPrefix("fuse.") && type != "fuse.exfat" && type != "fuse.ntfs" && type != "fuse.ntfs-3g" { continue }
            // WSL shows a Windows drive as a 9p mount at /mnt/<letter>; any other 9p mount is a share.
            if type == "9p", !(point.count == 6 && point.hasPrefix("/mnt/")) { continue }
            found.insert(point)
        }
        return found.sorted().map { URL(fileURLWithPath: $0, isDirectory: true) }
        #else
        return []
        #endif
    }
}
#endif
