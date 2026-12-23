import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
#if os(Windows)
import WinSDK
#endif

/// Actor-confined disposable cache. One nonblocking library lock bounds app-created entries
/// across jobs/configurations. Full, corrupt or unavailable storage permits uncached computation.
final class NativePhotoFeatureCache {
    static let maximumEntries = 8192
    static let maximumBytes = 128 * 1024 * 1024
    private struct Record: Codable {
        let version: Int
        let previewSHA256: String
        let configurationSHA256: String
        let featureSHA256: String
        let archive: Data
    }
    private let configuration: NativePhotoSimilarityConfiguration
    private let root: URL
    private let maximumEntries: Int
    private let maximumBytes: Int
    private var lockDescriptor: Int32 = -1
    #if os(Windows)
    private var lockHandle: HANDLE?
    #endif
    private var canPersist = false
    private var entries = 0
    private var bytes = 0

    /// Smaller authored limits exercise admission; production uses the fixed library-wide limits.
    init(configuration: NativePhotoSimilarityConfiguration, libraryURL: URL,
         maximumEntries: Int = NativePhotoFeatureCache.maximumEntries, maximumBytes: Int = NativePhotoFeatureCache.maximumBytes) {
        self.configuration = configuration
        self.maximumEntries = min(max(0,maximumEntries),Self.maximumEntries)
        self.maximumBytes = min(max(0,maximumBytes),Self.maximumBytes)
        root = libraryURL.appendingPathComponent("PhotoSimilarityCache",isDirectory:true)
        guard !Task.isCancelled,PhotoSimilarityReference.validDigest(configuration.fingerprint) else { return }
        if !FileManager.default.fileExists(atPath:root.path) {
            try? FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        }
        guard Self.validDirectory(root) else { return }
        #if os(Windows)
        // The lock file is opened with no sharing and kept open: a second process (or library session) cannot open it, which holds
        // the cache to one writer as flock does elsewhere. A sharing violation or any other failure leaves the cache memory-only.
        let lockPath = WindowsFileGuard.mended(root.appendingPathComponent(".capacity.lock").path).replacingOccurrences(of: "/", with: "\\")
        let handle = lockPath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL) | DWORD(FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return }
        var size = LARGE_INTEGER()
        guard GetFileType(handle) == DWORD(FILE_TYPE_DISK), GetFileSizeEx(handle, &size), size.QuadPart == 0 else { _ = CloseHandle(handle); return }
        lockHandle = handle
        guard let usage = capacityUsage() else { return }
        entries = usage.entries;bytes = usage.bytes;canPersist = true
        #else
        let lockURL = root.appendingPathComponent(".capacity.lock")
        let fd = systemOpen(lockURL.path, O_CREAT|O_RDWR|O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        var status = stat()
        guard fstat(fd,&status) == 0, (status.st_mode & S_IFMT) == S_IFREG,status.st_nlink == 1,status.st_size == 0,
              flock(fd,LOCK_EX|LOCK_NB) == 0 else { systemClose(fd);return }
        lockDescriptor = fd
        guard let usage = capacityUsage() else { return }
        entries = usage.entries;bytes = usage.bytes;canPersist = true
        #endif
    }
    deinit {
        if lockDescriptor >= 0 { systemClose(lockDescriptor) }
        #if os(Windows)
        if let lockHandle { _ = CloseHandle(lockHandle) }
        #endif
    }

    func feature(jpeg: Data) throws -> (value:NativePhotoFeaturePrint,cached:Bool,persisted:Bool) {
        try Task.checkCancellation()
        guard !jpeg.isEmpty,jpeg.count <= 2_097_152 else { throw AIPhotoError.invalidImage }
        let digest = AIContentDigest.sha256(jpeg)
        let version = root.appendingPathComponent("v1",isDirectory:true)
        let folder = version.appendingPathComponent(configuration.fingerprint,isDirectory:true)
        let path = folder.appendingPathComponent(digest+".json", isDirectory: false)
        if Self.validDirectory(root),Self.validDirectory(version),Self.validDirectory(folder),
           let data = Self.boundedRead(path),let record = try? JSONDecoder().decode(Record.self,from:data),
           record.version == 1,record.previewSHA256 == digest,record.configurationSHA256 == configuration.fingerprint,
           AIContentDigest.sha256(record.archive) == record.featureSHA256,
           let print = try? NativePhotoFeaturePrint(archivedFeature:record.archive) {
            try Task.checkCancellation();return (print,true,true)
        }
        let print = try NativePhotoFeaturePrint(cachedJPEG:jpeg),archive = try print.archive()
        let record = Record(version:1,previewSHA256:digest,configurationSHA256:configuration.fingerprint,featureSHA256:AIContentDigest.sha256(archive),archive:archive)
        let encoder = JSONEncoder();encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(record)
        try Task.checkCancellation()
        var persisted = false
        let missingDirectories = [version,folder].filter { !FileManager.default.fileExists(atPath:$0.path) }
        if canPersist,data.count <= 131_072,entries + missingDirectories.count + 1 <= maximumEntries,
           data.count <= maximumBytes - bytes,Self.validDirectory(root),!FileManager.default.fileExists(atPath:path.path) {
            do {
                for directory in [version,folder] {
                    if !FileManager.default.fileExists(atPath:directory.path) {
                        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);entries += 1
                    }
                    guard Self.validDirectory(directory) else { throw CocoaError(.fileWriteNoPermission) }
                }
                // Existing files/symlinks are never replaced. Any partial disposable cache is
                // rejected on read. Stop persisting after failure; the next session recounts it.
                try data.write(to:path,options:.withoutOverwriting)
                entries += 1;bytes += data.count;persisted = true
            } catch { canPersist = false }
        }
        try Task.checkCancellation();return (print,false,persisted)
    }
    private final class EnumerationStatus: @unchecked Sendable {
        private let lock = NSLock()
        private var failed = false
        func markFailure() { lock.lock();failed = true;lock.unlock() }
        var didFail: Bool { lock.lock();defer { lock.unlock() };return failed }
    }
    private func capacityUsage() -> (entries:Int,bytes:Int)? {
        let status = EnumerationStatus()
        guard let enumerator = FileManager.default.enumerator(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey],options:[],errorHandler:{ _,_ in status.markFailure();return false }) else { return nil }
        var count = 0,total = 0
        for case let url as URL in enumerator {
            if Task.isCancelled { return nil }
            if url.lastPathComponent == ".capacity.lock",enumerator.level == 1 { continue }
            count += 1
            guard count <= maximumEntries,enumerator.level <= 3,
                  let values = try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey,.fileSizeKey]),values.isSymbolicLink != true else { enumerator.skipDescendants();return nil }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true,let size = values.fileSize,size >= 0,size <= maximumBytes - total else { return nil }
            total += size
        }
        return status.didFail ? nil : (count,total)
    }
    private static func validDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
    private static func boundedRead(_ url: URL) -> Data? {
        guard let values = try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),values.isRegularFile == true,values.isSymbolicLink != true,
              let size = values.fileSize,(1...131_072).contains(size),let file = try? WindowsFileGuard.readingHandle(url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount:131_073),data.count == size else { return nil }
        return data
    }
}
