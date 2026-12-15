import Foundation

/// A file pasted or dropped into a journal memo. The memo refers to it by id in Markdown
/// (`journey-attachment:<id>`); the bytes are a private copy inside the library, so the
/// original document or photo is never moved, renamed or edited.
public enum JournalAttachment {
    public static let scheme = "journey-attachment"
    /// A memo is not a file store: one pasted item may be a long PDF, not a video.
    public static let maximumBytes = 64 * 1024 * 1024
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "gif", "webp", "bmp"]
    /// Documents people keep with a trip. Anything executable or scriptable is refused.
    public static let documentExtensions: Set<String> = ["pdf", "txt", "md", "markdown", "rtf", "csv", "json", "html", "htm",
        "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "hwp", "hwpx", "gpx", "kml", "ics", "zip"]

    /// The lowercased extension when it may be stored, else nil.
    public static func allowedExtension(_ value: String) -> String? {
        let ext = value.lowercased()
        return imageExtensions.contains(ext) || documentExtensions.contains(ext) ? ext : nil
    }

    /// The id is the stored file name, `<UUID>.<ext>`: stable, unguessable and safe as a path.
    public static func isValidID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 2 && UUID(uuidString: String(parts[0])) != nil && String(parts[0]) == String(parts[0]).uppercased()
            && allowedExtension(String(parts[1])) == String(parts[1])
    }

    public static func isImage(id: String) -> Bool {
        imageExtensions.contains(id.split(separator: ".").last.map { String($0).lowercased() } ?? "")
    }

    /// The attachment id a memo link points to, or nil for any other link.
    public static func id(from url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        let id = url.absoluteString.dropFirst(scheme.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return isValidID(id) ? id : nil
    }

    /// The Markdown that shows an image inline and links any other file by name.
    public static func markdown(id: String, name: String) -> String {
        let label = name.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]").replacingOccurrences(of: "\n", with: " ")
        return "\(isImage(id: id) ? "!" : "")[\(label.isEmpty ? String(localized: "첨부 파일") : label)](\(scheme):\(id))"
    }
}

extension LibrarySession {
    /// Pasted files live beside the database and are copied with it by a backup.
    public nonisolated var journalAttachmentsDirectory: URL { url.appendingPathComponent("Attachments", isDirectory: true) }

    /// Stores pasted bytes (an image from the clipboard, a PDF page) and returns the attachment id.
    /// File work only, so a paste never waits behind route analysis queued on the library actor.
    public nonisolated func storeJournalAttachment(_ data: Data, fileExtension: String) throws -> String {
        guard let ext = JournalAttachment.allowedExtension(fileExtension) else { throw Self.attachmentRefusal(fileExtension) }
        guard !data.isEmpty, data.count <= JournalAttachment.maximumBytes else { throw Self.attachmentTooLarge }
        let id = "\(UUID().uuidString).\(ext)"
        try FileManager.default.createDirectory(at: journalAttachmentsDirectory, withIntermediateDirectories: true)
        try data.write(to: journalAttachmentsDirectory.appendingPathComponent(id), options: .atomic)
        return id
    }

    /// Copies a file the owner pasted or dropped. The original is only read.
    public nonisolated func storeJournalAttachment(copying file: URL) throws -> String {
        guard let ext = JournalAttachment.allowedExtension(file.pathExtension) else { throw Self.attachmentRefusal(file.pathExtension) }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        // A package (an older Pages document, an app) is a folder; it cannot be one memo attachment.
        guard values.isRegularFile == true else { throw JournalError.invalid(String(localized: "\(String(describing: file.lastPathComponent)): 폴더 형태의 파일은 메모에 넣을 수 없습니다.")) }
        guard let size = values.fileSize, size > 0, size <= JournalAttachment.maximumBytes else { throw Self.attachmentTooLarge }
        let id = "\(UUID().uuidString).\(ext)"
        try FileManager.default.createDirectory(at: journalAttachmentsDirectory, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: journalAttachmentsDirectory.appendingPathComponent(id))
        return id
    }

    /// The stored file for an id, when the id is well formed and the file exists.
    public nonisolated func journalAttachmentURL(for id: String) -> URL? {
        guard JournalAttachment.isValidID(id) else { return nil }
        let file = journalAttachmentsDirectory.appendingPathComponent(id)
        return FileManager.default.isReadableFile(atPath: file.path) ? file : nil
    }

    private static func attachmentRefusal(_ ext: String) -> JournalError {
        .invalid(ext.isEmpty ? String(localized: "확장자가 없는 파일은 메모에 넣을 수 없습니다.") : String(localized: "\(String(describing: ext)) 파일은 메모에 넣을 수 없습니다. 사진·PDF·문서 파일을 넣어주세요."))
    }
    private static var attachmentTooLarge: JournalError {
        .invalid(String(localized: "메모에 넣는 파일은 비어 있지 않고 \(String(describing: JournalAttachment.maximumBytes / 1024 / 1024))MB 이하여야 합니다."))
    }
}
