import Foundation
#if os(Windows)
import ucrt
#endif
#if os(Windows) && canImport(CVolumeID)
import CVolumeID
#endif

/// Files a Windows folder can hold that import must not touch. Only Windows asks; elsewhere nothing is skipped.
enum WindowsFileGuard {
    enum Skip: Equatable {
        /// A OneDrive-style placeholder: reading it would download it.
        case cloudPlaceholder
        /// A name Windows cannot open: a device name (`CON.jpg`) or one ending in a dot or space.
        case unopenableName
    }

    private static let deviceNames: Set<String> = {
        var names: Set<String> = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"]
        for n in 1...9 { names.insert("COM\(n)"); names.insert("LPT\(n)") }
        return names
    }()

    /// The name rules themselves, written without Windows calls so they can be tested anywhere.
    static func isUnopenableName(_ name: String) -> Bool {
        guard let last = name.last else { return false }
        if last == "." || last == " " { return true }
        let stem = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? name
        return deviceNames.contains(stem.trimmingCharacters(in: .whitespaces).uppercased())
    }

    static func skip(_ url: URL) -> Skip? {
        #if os(Windows)
        if isUnopenableName(url.lastPathComponent) { return .unopenableName }
        #if canImport(CVolumeID)
        if cvolumeid_is_cloud_placeholder(url.path.replacingOccurrences(of: "/", with: "\\")) == 1 { return .cloudPlaceholder }
        #endif
        #endif
        return nil
    }

    /// Size, time and kind read with the long-path form, which a network share answers where Foundation's resource values do not.
    /// nil off Windows or when the file is not found.
    static func info(_ path: String) -> (bytes: Int, modified: Date, isDirectory: Bool)? {
        #if os(Windows) && canImport(CVolumeID)
        var size: Int64 = 0, time: Int64 = 0, directory: Int32 = 0
        guard cvolumeid_file_info(path, &size, &time, &directory) == 0 else { return nil }
        return (Int(size), Date(timeIntervalSince1970: TimeInterval(time)), directory != 0)
        #else
        return nil
        #endif
    }

    /// A file's size in bytes, or nil when it is not there. On Windows `stat` has a 32-bit size and fails with EOVERFLOW for a file over
    /// 2 GB (a place store is 3 GB, a road store 29 GB), so the size is read with 64 bits there.
    static func fileSize(atPath path: String) -> Int64? {
        #if os(Windows)
        return info(mended(path)).map { Int64($0.bytes) }
        #else
        var info = stat()
        return stat(path, &info) == 0 ? Int64(info.st_size) : nil
        #endif
    }

    /// A path as the system wants it, mended where Foundation's URL round trip bent it on Windows: a drive path (`X:/…`) read as
    /// relative and put after the working folder, a share (`//host/share/…`) that lost its first slash, a drive path with a
    /// slash before the letter. Paths that were not bent come back as they are, and so does everything off Windows.
    static func mended(_ path: String) -> String {
        #if os(Windows)
        return mendedWindowsPath(path)
        #else
        return path
        #endif
    }

    /// The rules of `mended`, without the platform test, so that they can be tried anywhere.
    static func mendedWindowsPath(_ path: String) -> String {
        var text = path.replacingOccurrences(of: "\\", with: "/")
        // A drive letter in the middle of a path can only come from a relative `X:/…` that got a folder put in front of it.
        let characters = Array(text)
        var start: Int?
        var index = 1
        while index + 2 < characters.count {
            if characters[index - 1] == "/", characters[index].isLetter, characters[index + 1] == ":", characters[index + 2] == "/" { start = index }
            index += 1
        }
        if let start { text = String(characters[start...]) }
        let scalars = Array(text)
        if scalars.count > 3, scalars[0] == "/", scalars[2] == ":" { text.removeFirst() }
        else if text.hasPrefix("/"), !text.hasPrefix("//"), !(scalars.count > 2 && scalars[2] == ":") { text = "/" + text }
        return text
    }

    /// `FileHandle(forReadingFrom:)`, except that on Windows the file is opened by the core's own call on the mended path, so a
    /// drive root or a share (which a URL round trip bends) opens too.
    static func readingHandle(_ url: URL) throws -> FileHandle {
        #if os(Windows)
        let descriptor = systemOpen(mended(url.path), O_RDONLY)
        guard descriptor >= 0 else { return try FileHandle(forReadingFrom: url) }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        #else
        return try FileHandle(forReadingFrom: url)
        #endif
    }

    /// Whether a file can be read at this URL. Foundation's answer first; on Windows, where its path for a share or a drive root
    /// can be bent, the file's own attributes decide when it says no.
    static func isReadableFile(_ url: URL) -> Bool {
        if FileManager.default.isReadableFile(atPath: url.path) { return true }
        #if os(Windows)
        if let info = info(mended(url.path)), !info.isDirectory { return true }
        #endif
        return false
    }

    static func fileExists(_ url: URL) -> Bool {
        if FileManager.default.fileExists(atPath: url.path) { return true }
        #if os(Windows)
        return info(mended(url.path)) != nil
        #else
        return false
        #endif
    }

    /// The line a folder walk's error becomes. Windows lists a name ending in a dot or space but cannot look it up ("not found"),
    /// so on Windows that answer reads as an unopenable name, which is skipped rather than counted as a failure.
    static func walkIssue(_ url: URL, _ error: any Error) -> String {
        #if os(Windows)
        let nsError = error as NSError
        let notFound = (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileReadNoSuchFileError || nsError.code == NSFileNoSuchFileError))
            || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOENT))
        if notFound { return "\(url.lastPathComponent): " + unopenableText }
        #endif
        return "\(url.lastPathComponent): \(OwnerErrorText(error).message)"
    }

    static let unopenableText = String(localized: "Windows에서 열 수 없는 이름이라 건너뛰었습니다.")

    static func isUnopenableIssue(_ line: String) -> Bool { line.hasSuffix(unopenableText) }
}
