import Foundation
#if os(Linux)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

/// Tells the folder watcher that something under a photo folder may have changed, so it need not walk 20,000 files
/// every few seconds (the Mac gets this from FSEvents). On Linux it is inotify: one watch per folder, read without
/// blocking whenever asked. It only says "something happened"; the watcher's own scan finds out what.
/// Windows uses ReadDirectoryChangesW the same way. Everywhere else, and when the system will not give enough watches, `make` answers nil and the watcher keeps polling.
final class FolderEventSignal: @unchecked Sendable {
    #if os(Linux)
    private let descriptor: Int32
    private let rootPath: String
    private var watched: [Int32: String] = [:]
    private var changed = true
    private var degraded = false
    private let lock = NSLock()
    private static let mask = UInt32(IN_CREATE | IN_DELETE | IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_FROM | IN_MOVED_TO | IN_ATTRIB
                                     | IN_DELETE_SELF | IN_MOVE_SELF | IN_ONLYDIR)

    private init(descriptor: Int32, rootPath: String) { self.descriptor = descriptor; self.rootPath = rootPath }
    deinit { close(descriptor) }

    /// Watches the folder and every folder under it (hidden ones too: a file moved out of one is a change).
    static func make(root: URL) -> FolderEventSignal? {
        // Network and bridged filesystems (NFS, SMB, FUSE, 9p such as WSL's /mnt/c) send no reliable events: keep polling.
        if isForeignFilesystem(root.path) { return nil }
        let fd = inotify_init1(Int32(IN_NONBLOCK | IN_CLOEXEC))
        guard fd >= 0 else { return nil }
        let signal = FolderEventSignal(descriptor: fd, rootPath: root.path)
        guard signal.addTree(root.path) else { return nil }
        return signal
    }

    /// The filesystem under `path` (symbolic links resolved), from the longest matching mount point in /proc/self/mountinfo.
    private static func isForeignFilesystem(_ path: String) -> Bool {
        guard let text = try? String(contentsOfFile: "/proc/self/mountinfo", encoding: .utf8) else { return false }
        let real = path.withCString { raw -> String in
            guard let resolved = realpath(raw, nil) else { return path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        var best = (length: -1, type: "")
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ")
            guard parts.count > 5, let dash = parts.firstIndex(of: "-"), dash + 1 < parts.count else { continue }
            let mount = unescapeMountField(String(parts[4]))
            let inside = mount == "/" || real == mount || real.hasPrefix(mount + "/")
            if inside, mount.count > best.length { best = (mount.count, String(parts[dash + 1])) }
        }
        let type = best.type
        // fuseblk (ntfs-3g, exFAT drives) is a local disk and reports changes; fuse.sshfs, fuse.rclone and the like do not.
        return type.hasPrefix("nfs") || type == "cifs" || type == "smb3" || type == "smbfs" || type.hasPrefix("fuse.") || type == "fuse" || type == "9p" || type == "drvfs"
    }

    /// mountinfo writes space, tab, newline and backslash as \040, \011, \012 and \134.
    private static func unescapeMountField(_ field: String) -> String {
        guard field.contains("\\") else { return field }
        var bytes: [UInt8] = []
        let source = Array(field.utf8)
        var index = 0
        while index < source.count {
            if source[index] == 0x5C, index + 3 < source.count,
               let value = UInt8(String(decoding: source[(index + 1)...(index + 3)], as: UTF8.self), radix: 8) {
                bytes.append(value); index += 4
            } else { bytes.append(source[index]); index += 1 }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// True when anything may have changed since the last call (always true the first time and after an overflow or
    /// when a folder could not be watched, so the watcher then falls back to looking itself).
    func takeChanged() -> Bool {
        lock.lock(); defer { lock.unlock() }
        drain()
        let result = changed || degraded
        changed = false
        return result
    }

    private func addTree(_ path: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return add(path)
    }

    private func add(_ path: String) -> Bool {
        let watch = inotify_add_watch(descriptor, path, Self.mask)
        if watch < 0 {
            // A folder that vanished meanwhile is a change, not a failure; running out of watches is.
            if errno == ENOSPC || errno == ENOMEM { degraded = true; return false }
            changed = true
            return true
        }
        watched[watch] = path
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: path) else { return true }
        for name in entries {
            let child = path + "/" + name
            var info = stat()
            if lstat(child, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, !add(child) { return false }
        }
        return true
    }

    private func drain() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(descriptor, &buffer, buffer.count)
            if count <= 0 { return }
            var offset = 0
            while offset + MemoryLayout<inotify_event>.size <= count {
                let event = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: inotify_event.self) }
                let length = Int(event.len)
                changed = true
                if event.mask & UInt32(IN_Q_OVERFLOW) != 0 {
                    // Events were lost: the folders created meanwhile are unwatched. Re-add the whole tree (already
                    // watched folders keep their watch) and report a change so the watcher walks once.
                    degraded = false
                    if !add(rootPath) { degraded = true }
                    offset += MemoryLayout<inotify_event>.size + length
                    continue
                }
                if event.mask & UInt32(IN_IGNORED) != 0 { watched[event.wd] = nil }
                else if event.mask & UInt32(IN_ISDIR) != 0, event.mask & UInt32(IN_CREATE | IN_MOVED_TO) != 0, let parent = watched[event.wd], length > 0 {
                    let start = offset + MemoryLayout<inotify_event>.size
                    let bytes = buffer[start..<min(start + length, count)].prefix { $0 != 0 }
                    if !add(parent + "/" + String(decoding: bytes, as: UTF8.self)) { degraded = true }
                }
                offset += MemoryLayout<inotify_event>.size + length
            }
        }
    }
    #elseif os(Windows)
    /// ReadDirectoryChangesW (overlapped) on the folder and everything under it. One thread waits for either a change or the
    /// stop event, raises a flag, and owns the handle and both events: it is the only place they are closed, so a late stop()
    /// never touches a closed handle and a read can never block past a stop.
    private final class Watch: @unchecked Sendable {
        let handle: HANDLE
        private let stopEvent: HANDLE
        private let lock = NSLock()
        private var changed = true
        private var degraded = false
        init?(handle: HANDLE) {
            guard let stop = CreateEventW(nil, true, false, nil) else { return nil }
            self.handle = handle; self.stopEvent = stop
        }
        func raise(degraded broken: Bool = false) { lock.lock(); changed = true; if broken { degraded = true }; lock.unlock() }
        func take() -> Bool { lock.lock(); defer { lock.unlock() }; let result = changed || degraded; changed = false; return result }
        func stop() { _ = SetEvent(stopEvent) }
        func run() {
            guard let ioEvent = CreateEventW(nil, true, false, nil) else { raise(degraded: true); _ = CloseHandle(handle); _ = CloseHandle(stopEvent); return }
            defer { _ = CloseHandle(ioEvent); _ = CloseHandle(handle); _ = CloseHandle(stopEvent) }
            let filter = DWORD(FILE_NOTIFY_CHANGE_FILE_NAME | FILE_NOTIFY_CHANGE_DIR_NAME | FILE_NOTIFY_CHANGE_ATTRIBUTES
                               | FILE_NOTIFY_CHANGE_SIZE | FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_CREATION)
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                if WaitForSingleObject(stopEvent, 0) == DWORD(WAIT_OBJECT_0) { return }
                var overlapped = OVERLAPPED()
                overlapped.hEvent = ioEvent
                _ = ResetEvent(ioEvent)
                let started = buffer.withUnsafeMutableBytes { raw in
                    ReadDirectoryChangesW(handle, raw.baseAddress, DWORD(raw.count), true, filter, nil, &overlapped, nil)
                }
                // The folder is gone or the share cannot tell: the watcher goes back to looking itself.
                if !started { raise(degraded: true); return }
                var waits: [HANDLE?] = [ioEvent, stopEvent]
                let woken = waits.withUnsafeMutableBufferPointer { WaitForMultipleObjects(2, $0.baseAddress, false, INFINITE) }
                var returned: DWORD = 0
                if woken != DWORD(WAIT_OBJECT_0) {
                    // Stop (or a failed wait): cancel the read and wait until the system is done with the buffer.
                    _ = CancelIoEx(handle, &overlapped)
                    _ = GetOverlappedResult(handle, &overlapped, &returned, true)
                    if woken != DWORD(WAIT_OBJECT_0) + 1 { raise(degraded: true) }
                    return
                }
                if !GetOverlappedResult(handle, &overlapped, &returned, false) { raise(degraded: true); return }
                raise()   // zero bytes returned means the buffer overflowed: also a change
            }
        }
    }
    private let watch: Watch
    private init(watch: Watch) { self.watch = watch }
    deinit { watch.stop() }

    static func make(root: URL) -> FolderEventSignal? {
        let path = root.path.replacingOccurrences(of: "/", with: "\\")
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(FILE_LIST_DIRECTORY), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                        DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return nil }
        guard let watch = Watch(handle: handle) else { _ = CloseHandle(handle); return nil }
        let thread = Thread { watch.run() }
        thread.stackSize = 256 * 1024
        thread.start()
        return FolderEventSignal(watch: watch)
    }

    func takeChanged() -> Bool { watch.take() }
    #else
    static func make(root: URL) -> FolderEventSignal? { nil }
    func takeChanged() -> Bool { true }
    #endif
}
