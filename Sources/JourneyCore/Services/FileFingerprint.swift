import Foundation

public struct FileFingerprint: Codable, Equatable, Sendable {
    public let bytes: Int
    public let modified: Date

    /// Reads the file's current size and time. Foundation keeps resource values on the URL and clears
    /// them only when a run loop turns, which the import loop and its workers never do, so a second
    /// read on the same URL would return the first one and miss a change made in between.
    static func read(_ url: URL) throws -> Self {
        #if os(Windows) && canImport(CVolumeID)
        // One GetFileAttributesEx instead of Foundation's several handle opens and lookups per key. The date conversion is
        // checked against Foundation's own for the first files (see `FastFingerprint`), so no photo looks changed.
        if !FastFingerprint.isOff, let quick = FastFingerprint.stat(url) {
            if let convert = FastFingerprint.calibrated() {
                return Self(bytes: quick.bytes, modified: convert(quick.ticks))
            }
            let slow = try readResourceValues(url)
            FastFingerprint.calibrate(ticks: quick.ticks, foundation: slow.modified)
            return slow
        }
        #elseif os(Linux)
        // One lstat answers all four resource values; corelibs makes several calls per URL, which was most of a library
        // snapshot's time with thousands of originals. The date is built the way corelibs builds contentModificationDate:
        // whole seconds from the reference date, then the nanoseconds (the other order differs in the last bit for most files).
        var info = stat()
        if lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG {
            let modified = Date(timeIntervalSinceReferenceDate: TimeInterval(Int64(info.st_mtim.tv_sec) - 978_307_200) + TimeInterval(info.st_mtim.tv_nsec) / 1_000_000_000)
            return Self(bytes: Int(info.st_size), modified: modified)
        }
        #endif
        return try readResourceValues(url)
    }

    private static func readResourceValues(_ url: URL) throws -> Self {
        var url = url
        url.removeAllCachedResourceValues()
        let values: URLResourceValues?
        #if os(Windows)
        values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
        #else
        values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey])
        #endif
        if let values, values.isRegularFile == true, values.isSymbolicLink != true,
           let bytes = values.fileSize, let modified = values.contentModificationDate {
            return Self(bytes: bytes, modified: modified)
        }
        // A network share on Windows can answer no resource values; the file's own attributes do.
        if values?.isSymbolicLink != true, let info = WindowsFileGuard.info(WindowsFileGuard.mended(url.path)), !info.isDirectory {
            return Self(bytes: info.bytes, modified: info.modified)
        }
        LibrarySession.traceScan("fingerprint fallback failed for \(url.path): values \(String(describing: values?.isRegularFile)) size \(String(describing: values?.fileSize))")
        var path = WindowsFileGuard.mended(url.path)
        #if os(Windows)
        if path.hasPrefix("//") { path = path.replacingOccurrences(of: "/", with: "\\") }
        #endif
        guard values?.isSymbolicLink != true,
              let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue,
              let time = attributes[.modificationDate] as? Date else {
            throw LibraryError.unavailable(url.path)
        }
        let (bytes, modified) = (size, time)
        return Self(bytes: bytes, modified: modified)
    }
}
