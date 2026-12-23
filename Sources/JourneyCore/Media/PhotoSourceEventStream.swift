#if os(macOS)
import Foundation
import CoreServices
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif

/// Advisory filesystem changes, never an acknowledgement that a photo is complete or imported.
public struct PhotoSourceEventBatch: Sendable, Equatable {
    public let sourceID: UUID
    public let relativePaths: [String]
    public let throughEventID: UInt64?
    public let requiresRescan: Bool
    public let rootChanged: Bool
    public let historyDone: Bool
}

/// One source-scoped native stream. The caller must retain/retry work and separately enforce this Mac's opt-in.
public final class PhotoSourceEventStream: @unchecked Sendable {
    public let sourceID: UUID
    public let rootURL: URL
    private let lifecycle = NSLock()
    private var stream: FSEventStreamRef?
    private var access: ScopedAccess?
    private let context: Context

    private final class Context: @unchecked Sendable {
        let sourceID: UUID
        let rootPath: String
        let libraryPath: String
        private let lock = NSLock()
        private var handler: (@Sendable (PhotoSourceEventBatch) -> Void)?
        init(sourceID: UUID, rootPath: String, libraryPath: String, handler: @escaping @Sendable (PhotoSourceEventBatch) -> Void) {
            self.sourceID = sourceID; self.rootPath = rootPath; self.libraryPath = libraryPath; self.handler = handler
        }
        func deactivate() { lock.withLock { handler = nil } }
        func deliver(_ batch: PhotoSourceEventBatch) {
            guard !batch.relativePaths.isEmpty || batch.requiresRescan || batch.rootChanged || batch.historyDone else { return }
            let receiver = lock.withLock { handler }
            receiver?(batch)
        }
    }

    init(sourceID: UUID, access: ScopedAccess, libraryURL: URL, sinceEventID: UInt64?, handler: @escaping @Sendable (PhotoSourceEventBatch) -> Void) throws {
        self.sourceID = sourceID
        rootURL = access.url.standardizedFileURL.resolvingSymlinksInPath()
        self.access = access
        // Foundation presents /private/var as /var; FSEvents reports physical paths.
        let nativeRoot = try PhotoSourceEventStream.nativePath(rootURL)
        let nativeLibrary = try PhotoSourceEventStream.nativePath(libraryURL)
        context = Context(sourceID: sourceID, rootPath: nativeRoot, libraryPath: nativeLibrary, handler: handler)
        var bridge = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(context).toOpaque(), retain: { raw in
            guard let raw else { return nil }
            return UnsafeRawPointer(Unmanaged<Context>.fromOpaque(raw).retain().toOpaque())
        }, release: { raw in
            if let raw { Unmanaged<Context>.fromOpaque(raw).release() }
        }, copyDescription: nil)
        guard let created = FSEventStreamCreate(nil, { _, raw, count, paths, flags, ids in
            guard let raw else { return }
            let context = Unmanaged<Context>.fromOpaque(raw).takeUnretainedValue()
            let list = paths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            let capped = min(count, 2048)
            let batch = PhotoSourceEventStream.decode(sourceID: context.sourceID, rootPath: context.rootPath,
                paths: (0..<capped).map { String(cString: list[$0]) }, flags: (0..<capped).map { flags[$0] },
                ids: (0..<capped).map { ids[$0] }, libraryPath: context.libraryPath, truncated: count > capped)
            context.deliver(batch)
        }, &bridge, [nativeRoot] as CFArray, sinceEventID ?? FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)) else {
            throw LibraryError.unavailable(String(localized: "사진 폴더 변경 알림을 만들지 못했습니다."))
        }
        FSEventStreamSetDispatchQueue(created, DispatchQueue(label: "journey.photo-source.\(sourceID.uuidString)"))
        guard FSEventStreamStart(created) else {
            context.deactivate(); FSEventStreamInvalidate(created); FSEventStreamRelease(created)
            throw LibraryError.unavailable(String(localized: "사진 폴더 변경 알림을 시작하지 못했습니다."))
        }
        stream = created
    }

    private static func nativePath(_ url: URL) throws -> String {
        guard let path = url.withUnsafeFileSystemRepresentation({ path -> String? in
            guard let path, let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return String(cString: resolved)
        }) else { throw LibraryError.unavailable(String(localized: "사진 폴더의 실제 경로를 확인하지 못했습니다.")) }
        return path
    }

    /// Idempotent; queued consumer tasks still need their own library/policy generation check.
    public func stop() {
        let owned: (FSEventStreamRef?, ScopedAccess?) = lifecycle.withLock {
            let owned = (stream, access); stream = nil; access = nil; return owned
        }
        context.deactivate()
        if let stream = owned.0 { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
        withExtendedLifetime(owned.1) {}
    }
    deinit { stop() }

    static func decode(sourceID: UUID, rootPath: String, paths: [String], flags: [UInt32], ids: [UInt64], libraryPath: String? = nil, truncated: Bool = false) -> PhotoSourceEventBatch {
        let count = min(paths.count, flags.count, ids.count)
        let prefix = rootPath == "/" ? "/" : rootPath + "/"
        var requiresRescan = truncated || paths.count != count || flags.count != count || ids.count != count
        var rootChanged = false, historyDone = false, eligible = Set<String>()
        let uncertainty = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagEventIdsWrapped)
        let roots = UInt32(kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount)
        let directoryChanges = UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemInodeMetaMod | kFSEventStreamEventFlagItemFinderInfoMod | kFSEventStreamEventFlagItemXattrMod)
        for index in 0..<count {
            let path = paths[index], flag = flags[index]
            requiresRescan = requiresRescan || flag & uncertainty != 0
            historyDone = historyDone || flag & UInt32(kFSEventStreamEventFlagHistoryDone) != 0
            if flag & roots != 0, path == rootPath || path.hasPrefix(prefix) || path == "/" || rootPath.hasPrefix(path + "/") {
                rootChanged = true; requiresRescan = true
            }
            if path == rootPath, flag & UInt32(kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0 {
                rootChanged = true; requiresRescan = true
            }
            if let libraryPath, path == libraryPath || path.hasPrefix(libraryPath + "/") { continue }
            guard path.hasPrefix(prefix) else { continue }
            let relative = String(path.dropFirst(prefix.count))
            let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
            guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { requiresRescan = true; continue }
            guard !parts.contains(where: { $0.hasPrefix(".") || AppIdentity.isLibraryName($0) }) else { continue }
            guard flag & UInt32(kFSEventStreamEventFlagItemIsSymlink) == 0 else { continue }
            if flag & UInt32(kFSEventStreamEventFlagItemIsDir) != 0 {
                requiresRescan = requiresRescan || flag & directoryChanges != 0
                continue
            }
            if eligible.count < 512 { eligible.insert(relative) }
            else if !eligible.contains(relative) { requiresRescan = true }
        }
        let through = truncated ? nil : ids.prefix(count).filter { $0 > 0 }.max()
        return PhotoSourceEventBatch(sourceID: sourceID, relativePaths: eligible.sorted(), throughEventID: through,
            requiresRescan: requiresRescan, rootChanged: rootChanged, historyDone: historyDone)
    }
}

extension LibrarySession {
    /// `approvedRoot` must come from this Mac's consent record, not just the portable library's source metadata.
    public func watchPhotoSource(sourceID: UUID, approvedRoot: URL, sinceEventID: UInt64? = nil,
        handler: @escaping @Sendable (PhotoSourceEventBatch) -> Void) throws -> PhotoSourceEventStream {
        guard let source = try database.source(id: sourceID), let access = try resolve(source) else {
            throw LibraryError.unavailable(String(localized: "등록된 사진 폴더"))
        }
        guard access.url.standardizedFileURL.resolvingSymlinksInPath() == approvedRoot.standardizedFileURL.resolvingSymlinksInPath() else {
            throw LibraryError.unsafePath(String(localized: "이 Mac에서 자동 추가에 동의한 폴더와 현재 연결된 폴더가 다릅니다."))
        }
        let root = access.url.standardizedFileURL.resolvingSymlinksInPath(), archive = url.standardizedFileURL.resolvingSymlinksInPath()
        guard root != archive, !root.path.hasPrefix(archive.path + "/") else {
            throw LibraryError.unsafePath(String(localized: "보관함 내부는 사진 원본 폴더로 자동 확인할 수 없습니다."))
        }
        return try PhotoSourceEventStream(sourceID: sourceID, access: access, libraryURL: url, sinceEventID: sinceEventID, handler: handler)
    }
}
#endif
