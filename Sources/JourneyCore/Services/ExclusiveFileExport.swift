import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif

/// Publishes complete bytes where the volume supports exclusive rename; otherwise retains
/// exclusive creation and removes this call's partial file on an ordinary thrown failure.
enum ExclusiveFileExport {
    enum Strategy { case exclusiveRename, directCreate }

    /// Strategy and progress overrides are internal fault-injection seams, never user policy.
    static func write(_ data: Data, to destination: URL, strategy requested: Strategy? = nil,
                      progress: ((Int) throws -> Void)? = nil) throws {
        if try !attempt(data, to: destination, strategy: requested, progress: progress) {
            _ = try attempt(data, to: destination, strategy: .directCreate, progress: progress)
        }
    }

    /// False only when the volume cannot publish by link and no strategy was asked for; nothing is
    /// left behind then, and the caller writes again by exclusive creation.
    private static func attempt(_ data: Data, to destination: URL, strategy requested: Strategy?,
                                progress: ((Int) throws -> Void)?) throws -> Bool {
        try Task.checkCancellation()
        guard destination.isFileURL, !destination.path.utf8.contains(0) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        #if !canImport(Darwin) && !canImport(Glibc)
        // Windows: Foundation's exclusive write (it refuses a name that already exists, and writes
        // through a temporary file it removes on failure). No exclusive rename to choose between.
        _ = requested
        try progress?(0)
        try data.write(to: destination, options: .withoutOverwriting)
        try progress?(data.count)
        return true
        #else
        let parent = destination.deletingLastPathComponent()
        #if canImport(Darwin)
        let supportsRename = try? parent.resourceValues(forKeys: [.volumeSupportsExclusiveRenamingKey]).volumeSupportsExclusiveRenaming
        let strategy = requested ?? (supportsRename == true ? .exclusiveRename : .directCreate)
        #else
        // Linux publishes with a hard link, which fails when the name exists. A volume without hard
        // links (FAT, some network mounts) falls back to exclusive creation below.
        let strategy = requested ?? .exclusiveRename
        #endif
        let parentFD = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parentFD >= 0 else { throw failure(errno, destination: destination) }
        defer { close(parentFD) }
        let name = strategy == .exclusiveRename ? ".journey-export-\(UUID().uuidString).partial" : destination.lastPathComponent
        let descriptor = openat(parentFD, name, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, mode_t(0o600))
        guard descriptor >= 0 else { throw failure(errno, destination: destination) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var identity = stat()
        guard fstat(descriptor, &identity) == 0 else {
            let error = failure(errno, destination: destination)
            try? handle.close()
            // The descriptor was created exclusively by this call; no output bytes were written.
            unlinkat(parentFD, name, 0)
            throw error
        }
        var closed = false, published = false
        defer {
            if !closed { try? handle.close() }
            if !published {
                var current = stat()
                // Never remove a different item that another writer placed at this name.
                if fstatat(parentFD, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                   current.st_dev == identity.st_dev, current.st_ino == identity.st_ino {
                    unlinkat(parentFD, name, 0)
                }
            }
        }
        try progress?(0)
        var written = 0
        while written < data.count {
            try Task.checkCancellation()
            let end = written + min(1024 * 1024, data.count - written)
            try handle.write(contentsOf: data[data.startIndex + written..<data.startIndex + end])
            written = end
            try progress?(written)
        }
        try Task.checkCancellation()
        try handle.synchronize()
        var current = stat()
        guard fstatat(parentFD, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
              current.st_dev == identity.st_dev, current.st_ino == identity.st_ino else {
            throw BookExportError.invalid(String(localized: "저장 중 출력 파일이 바뀌었습니다. 다른 이름으로 다시 저장하세요."))
        }
        try handle.close(); closed = true
        try Task.checkCancellation()
        if strategy == .exclusiveRename {
            #if canImport(Darwin)
            guard renameatx_np(parentFD, name, parentFD, destination.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
                throw failure(errno, destination: destination)
            }
            #else
            guard linkat(parentFD, name, parentFD, destination.lastPathComponent, 0) == 0 else {
                let code = errno
                if requested == nil, code == EPERM || code == EOPNOTSUPP || code == ENOSYS {
                    // The deferred cleanup removes the partial name; write again by exclusive creation.
                    return false
                }
                throw failure(code, destination: destination)
            }
            // The bytes now live under both names; drop the private one. The destination stays.
            unlinkat(parentFD, name, 0)
            #endif
        }
        published = true
        return true
        #endif
    }

    private static func failure(_ code: Int32, destination: URL) -> CocoaError {
        let reason: CocoaError.Code
        switch code {
        case EEXIST: reason = .fileWriteFileExists
        case ENOSPC: reason = .fileWriteOutOfSpace
        case EACCES, EPERM: reason = .fileWriteNoPermission
        case ENOENT: reason = .fileNoSuchFile
        default: reason = .fileWriteUnknown
        }
        return CocoaError(reason, userInfo: [NSFilePathErrorKey: destination.path,
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(code))])
    }
}
