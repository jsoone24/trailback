import Foundation

public struct BookExportIssue: Identifiable, Sendable {
    public enum Kind: Sendable { case lowResolution, retainedPreview, omitted }
    public let id: UUID
    public let photoID: UUID
    public let filename: String
    public let chapterDay: String
    public let chapterTitle: String
    public let pageNumber: Int
    public let kind: Kind
    public let message: String
    public let recovery: String
    public var summary: String { String(localized: "\(String(describing: chapterDay)) · \(String(describing: filename)) · \(String(describing: pageNumber))쪽: \(String(describing: message)) \(String(describing: recovery))") }
}

public struct BookPhotoAsset: Sendable {
    public let photoID: UUID
    public let originalSHA256: String
    public let jpegSHA256: String
    public let width: Int
    public let height: Int
    public let matchedCatalogDigest: Bool
}

public struct BookExportResult: Sendable {
    public let data: Data
    public let sha256: String
    public let pageCount: Int
    public let issues: [BookExportIssue]
    public var warnings: [String] { issues.map(\.summary) }
    public let assets: [BookPhotoAsset]

    /// Export exactly the reviewed bytes. Never replace an existing destination.
    public func writeNew(to destination: URL) throws {
        guard destination.isFileURL, destination.pathExtension.lowercased() == "pdf",
              AIContentDigest.sha256(data) == sha256 else { throw BookExportError.invalid(String(localized: "새 PDF 파일의 이름과 내용을 확인하세요.")) }
        let access = ScopedAccess(destination)
        defer { withExtendedLifetime(access) {} }
        try ExclusiveFileExport.write(data, to: destination)
    }
}

public extension BookExportResult {
    /// A file name in `folder` that no file has yet: `name.pdf`, then `name 2.pdf`, `name 3.pdf`, …
    /// The save panel offers it so the owner is never led to a name the export will refuse to replace.
    static func freeFileName(_ name: String, in folder: URL?, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> String {
        guard let folder else { return name + ".pdf" }
        for number in 1...999 {
            let candidate = number == 1 ? name + ".pdf" : "\(name) \(number).pdf"
            if !exists(folder.appendingPathComponent(candidate)) { return candidate }
        }
        return name + ".pdf"
    }
}
