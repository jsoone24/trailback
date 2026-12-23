import Foundation
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

#if !canImport(Darwin)
/// What a Mac keeps in a bookmark, off the Mac: where a folder was, which volume it was on, its id on that volume and
/// its path from that volume's root. A drive letter or mount point that changes, or a folder moved inside its volume,
/// still finds the folder; only a folder that cannot be found goes to "다시 연결".
struct SourceLocator: Codable, Equatable, Sendable {
    var path: String
    var volume: String?
    var fileID: String?
    var relative: String?

    /// The first byte tells this from the older payload, which was the bare path.
    func encoded() -> Data { (try? JSONEncoder().encode(self)) ?? Data(path.utf8) }

    static func decode(_ data: Data) -> SourceLocator? {
        guard data.first == UInt8(ascii: "{") else { return nil }
        return try? JSONDecoder().decode(SourceLocator.self, from: data)
    }

    /// Capture who `url` is now.
    static func capture(_ url: URL, volumes: VolumeInfo = .system) -> SourceLocator {
        let path = url.standardizedFileURL.path
        guard let identity = volumes.identity(path) else { return SourceLocator(path: path) }
        return SourceLocator(path: path, volume: identity.volume, fileID: identity.fileID,
                             relative: PlatformVolumes.relative(path, under: identity.root))
    }

    /// Where the folder is now, and whether that differs from the stored path (the caller then renews the payload).
    func resolve(volumes: VolumeInfo = .system, isFolder: (String) -> Bool = PlatformVolumes.isFolder) -> (path: String, stale: Bool) {
        guard let volume else { return (path, false) }
        if let now = volumes.identity(path), now.volume == volume, isFolder(path) {
            // A path that is still the same folder. Where files have ids, the id must agree too.
            if !PlatformVolumes.idsAreStable || fileID == nil || now.fileID == fileID { return (path, false) }
        }
        for mount in volumes.mounted() where mount.volume == volume {
            if PlatformVolumes.idsAreStable, let fileID, let found = volumes.pathByID(mount.root, fileID), isFolder(found) {
                return (found, found != path)
            }
            if let relative {
                let found = PlatformVolumes.join(mount.root, relative)
                if isFolder(found) { return (found, found != path) }
            }
        }
        // Linux: a folder moved inside its volume is looked for near where it was, by inode.
        if !PlatformVolumes.idsAreStable, let fileID, let found = PlatformVolumes.nearby(path, fileID: fileID, volume: volume, volumes: volumes) {
            return (found, true)
        }
        return (path, false)
    }
}

/// The three questions asked of the system, so that a test can answer them.
struct VolumeInfo: Sendable {
    var identity: @Sendable (String) -> (volume: String, fileID: String, root: String)?
    var mounted: @Sendable () -> [(volume: String, root: String)]
    var pathByID: @Sendable (_ root: String, _ fileID: String) -> String?
    static let system = VolumeInfo(identity: PlatformVolumes.identity, mounted: PlatformVolumes.mounted, pathByID: PlatformVolumes.pathByID)
}

enum PlatformVolumes {
    /// Windows can open a folder by its id; Linux inode numbers do not survive a remount on every file system.
    static var idsAreStable: Bool {
        #if os(Windows)
        true
        #else
        false
        #endif
    }

    static func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    static func relative(_ path: String, under root: String) -> String? {
        let base = root.hasSuffix("/") || root.hasSuffix("\\") ? String(root.dropLast()) : root
        guard path.count >= base.count, path.lowercased().hasPrefix(base.lowercased()) else { return nil }
        let rest = path.dropFirst(base.count)
        guard rest.isEmpty || rest.first == "/" || rest.first == "\\" else { return nil }
        return String(rest.drop(while: { $0 == "/" || $0 == "\\" }))
    }

    static func join(_ root: String, _ relative: String) -> String {
        let base = root.hasSuffix("/") || root.hasSuffix("\\") ? String(root.dropLast()) : root
        #if os(Windows)
        return relative.isEmpty ? root : base + "\\" + relative.replacingOccurrences(of: "/", with: "\\")
        #else
        return relative.isEmpty ? (base.isEmpty ? "/" : base) : base + "/" + relative
        #endif
    }

    /// The folder with this inode one level above its old parent and three below, at most 3000 entries read.
    static func nearby(_ path: String, fileID: String, volume: String, volumes: VolumeInfo) -> String? {
        var top = URL(fileURLWithPath: path).deletingLastPathComponent()
        while !isFolder(top.path), top.path != "/" { top = top.deletingLastPathComponent() }
        if top.path != "/" { top = top.deletingLastPathComponent() }
        var budget = 3000
        func search(_ folder: URL, depth: Int) -> String? {
            guard depth <= 3, budget > 0,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
            for name in names where !name.hasPrefix(".") {
                budget -= 1
                let child = folder.appendingPathComponent(name)
                guard isFolder(child.path) else { continue }
                if let now = volumes.identity(child.path), now.volume == volume, now.fileID == fileID { return child.path }
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(top, depth: 1)
    }

    // MARK: Linux

    struct MountEntry: Equatable, Sendable {
        var device: String   // "major:minor"
        var root: String
        var mountPoint: String
        var fsType: String
        var source: String
    }

    /// Lines of /proc/self/mountinfo: `id parent maj:min root mountpoint options [optional…] - fstype source superoptions`.
    static func parseMountInfo(_ text: String) -> [MountEntry] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard fields.count >= 10, let dash = fields.firstIndex(of: "-"), dash + 2 < fields.count, dash >= 6 else { return nil }
            return MountEntry(device: fields[2], root: unescape(fields[3]), mountPoint: unescape(fields[4]),
                              fsType: fields[dash + 1], source: unescape(fields[dash + 2]))
        }
    }

    /// The kernel writes space, tab, newline and backslash as \040 \011 \012 \134.
    static func unescape(_ text: String) -> String {
        guard text.contains("\\") else { return text }
        var bytes: [UInt8] = []
        let input = Array(text.utf8)
        var index = 0
        while index < input.count {
            if input[index] == UInt8(ascii: "\\"), index + 3 < input.count + 0,
               let value = UInt8(String(decoding: input[(index + 1)...(index + 3)], as: UTF8.self), radix: 8) {
                bytes.append(value); index += 4
            } else { bytes.append(input[index]); index += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Mounts that hold a drive of their own, the deepest mount point first.
    static func volumeID(of entry: MountEntry, uuids: [String: String]) -> String {
        if let uuid = uuids[entry.source] { return "uuid:" + uuid }
        return "src:" + entry.source
    }

    #if os(Linux)
    /// device node → file-system uuid, from /dev/disk/by-uuid.
    static func diskUUIDs() -> [String: String] {
        let folder = "/dev/disk/by-uuid"
        var result: [String: String] = [:]
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: folder + "/" + name) {
                let resolved = URL(fileURLWithPath: target, relativeTo: URL(fileURLWithPath: folder)).standardizedFileURL.path
                result[resolved] = name
            }
        }
        return result
    }

    static func mountEntries() -> [MountEntry] {
        guard let text = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8) else { return [] }
        return parseMountInfo(text)
    }

    static func identity(_ path: String) -> (volume: String, fileID: String, root: String)? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let device = "\(major(info.st_dev)):\(minor(info.st_dev))"
        let entries = mountEntries().filter { $0.device == device }
        // Deepest mount point that holds the path.
        guard let entry = entries.filter({ relative(path, under: $0.mountPoint) != nil })
            .max(by: { $0.mountPoint.count < $1.mountPoint.count }) else { return nil }
        return (volumeID(of: entry, uuids: diskUUIDs()), String(info.st_ino, radix: 16), entry.mountPoint)
    }

    static func mounted() -> [(volume: String, root: String)] {
        let uuids = diskUUIDs()
        return mountEntries().filter { $0.root == "/" }.map { (volumeID(of: $0, uuids: uuids), $0.mountPoint) }
    }

    static func pathByID(_ root: String, _ fileID: String) -> String? { nil }

    private static func major(_ device: dev_t) -> UInt32 { UInt32(truncatingIfNeeded: ((device >> 8) & 0xfff) | ((device >> 32) & ~0xfff)) }
    private static func minor(_ device: dev_t) -> UInt32 { UInt32(truncatingIfNeeded: (device & 0xff) | ((device >> 12) & ~0xff)) }
    #elseif os(Windows) && canImport(CVolumeID)
    static func identity(_ path: String) -> (volume: String, fileID: String, root: String)? {
        var volume = [CChar](repeating: 0, count: 128), file = [CChar](repeating: 0, count: 64), root = [CChar](repeating: 0, count: 1024)
        guard cvolumeid_identity(path, &volume, volume.count, &file, file.count, &root, root.count) == 0 else { return nil }
        return (String(cString: volume), String(cString: file), String(cString: root))
    }

    static func mounted() -> [(volume: String, root: String)] {
        var buffer = [CChar](repeating: 0, count: 8192)
        let length = cvolumeid_mounts(&buffer, buffer.count)
        guard length > 0 else { return [] }
        return String(cString: buffer).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1).map(String.init)
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
    }

    static func pathByID(_ root: String, _ fileID: String) -> String? {
        var out = [CChar](repeating: 0, count: 4096)
        return cvolumeid_path_by_id(root, fileID, &out, out.count) == 0 ? String(cString: out) : nil
    }
    #else
    static func identity(_ path: String) -> (volume: String, fileID: String, root: String)? { nil }
    static func mounted() -> [(volume: String, root: String)] { [] }
    static func pathByID(_ root: String, _ fileID: String) -> String? { nil }
    #endif
}
#endif
