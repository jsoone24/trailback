#if os(macOS)
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif

/// Store only in this Mac's app preferences, never inside a portable Journey library.
public struct PhotoSourceWatchApproval: Codable, Equatable, Sendable {
    public let sourceID: UUID
    public let libraryKey: String
    private let bookmark: Data
    private let identity: Identity

    private struct Identity: Codable, Equatable, Sendable {
        let volume: String?
        let device: UInt32?
        let inode: UInt64
        let birthSeconds: Int64
        let birthNanoseconds: Int64
    }

    public static func namespace(libraryID: UUID, libraryURL: URL) -> String {
        let path = libraryURL.standardizedFileURL.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping
        return FileDigest.sha256(Data("journey.photo-watch.v1\n\(libraryID.uuidString)\n\(path)".utf8))
    }

    /// Call only for the folder explicitly selected to enable automatic additions on this Mac.
    public static func approve(libraryID: UUID, libraryURL: URL, sourceID: UUID, root: URL) throws -> Self {
        guard libraryURL.isFileURL, root.isFileURL else { throw LibraryError.unsafePath(String(localized: "이 Mac에서 선택한 보관함과 사진 폴더가 필요합니다.")) }
        let canonical = root.standardizedFileURL.resolvingSymlinksInPath()
        let archive = libraryURL.standardizedFileURL.resolvingSymlinksInPath()
        guard !SafePath.isSameOrInside(canonical, of: archive) else {
            throw LibraryError.unsafePath(String(localized: "보관함 내부는 자동 추가할 사진 폴더로 선택할 수 없습니다."))
        }
        let scope = ScopedAccess(canonical)
        defer { withExtendedLifetime(scope) {} }
        return Self(sourceID: sourceID, libraryKey: namespace(libraryID: libraryID, libraryURL: libraryURL),
            bookmark: try ScopedAccess.bookmark(canonical, readOnly: true), identity: try identify(canonical))
    }

    /// No original-path fallback: a copied library or replaced folder must obtain fresh approval.
    public func access(libraryID: UUID, libraryURL: URL, sourceID: UUID) throws -> PhotoSourceWatchAccess {
        guard libraryURL.isFileURL, self.sourceID == sourceID, libraryKey == Self.namespace(libraryID: libraryID, libraryURL: libraryURL) else {
            throw LibraryError.sourceRelink(String(localized: "이 Mac에서 현재 보관함과 사진 폴더의 자동 추가를 다시 허용하세요."))
        }
        let resolved = try ScopedAccess.resolve(bookmark).url
        let scope = ScopedAccess(resolved)
        guard try Self.identify(resolved) == identity else {
            throw LibraryError.sourceRelink(String(localized: "자동 추가를 허용한 원래 폴더와 현재 폴더가 다릅니다. 폴더를 확인한 뒤 다시 켜세요."))
        }
        let expected = identity
        return PhotoSourceWatchAccess(scope) {
            guard try Self.identify(resolved) == expected else {
                throw LibraryError.sourceRelink(String(localized: "자동 추가를 허용한 폴더가 바뀌었습니다. 원래 폴더를 다시 연결하거나 새 폴더를 직접 허용하세요."))
            }
        }
    }

    private static func identify(_ url: URL) throws -> Identity {
        var metadata = stat()
        let result = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            return lstat(path, &metadata)
        }
        guard result == 0, metadata.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
              FileManager.default.isReadableFile(atPath: url.path) else { throw LibraryError.unavailable(String(localized: "자동 추가할 사진 폴더")) }
        let volume = ScopedAccess.volumeID(url)
        return Identity(volume: volume, device: volume == nil ? UInt32(bitPattern: metadata.st_dev) : nil,
            inode: UInt64(metadata.st_ino), birthSeconds: Int64(metadata.st_birthtimespec.tv_sec), birthNanoseconds: Int64(metadata.st_birthtimespec.tv_nsec))
    }
}
#endif
