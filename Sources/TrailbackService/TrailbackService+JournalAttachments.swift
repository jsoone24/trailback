import Foundation
import JourneyCore

/// 메모에 파일 넣기 (`JournalNotebookCellEditor.store`, `JournalNotebookContentView`): a pasted or dropped file is copied into
/// the library and comes back as the Markdown to put in the memo; a stored one is found again by its id.
struct JournalAttachParams: Decodable {
    struct Blob: Decodable { let base64: String; let ext: String; var name: String? = nil }
    var files: [String]? = nil
    var blobs: [Blob]? = nil
}
struct JournalAttachResult: Encodable, Sendable { let markdown: [String]; let errors: [String] }
struct JournalAttachmentParams: Decodable { let id: String }
struct JournalAttachmentPath: Encodable, Sendable { let id: String; let path: String? }

extension TrailbackService {
    /// Each file is copied (the original is only read), each blob stored as it is; one that is refused (kind, size, a folder) is
    /// named in `errors` and the rest still go in.
    func attachToJournal(_ input: JournalAttachParams) async throws -> JournalAttachResult {
        let session = try openSession()
        var markdown: [String] = [], errors: [String] = []
        for path in input.files ?? [] {
            let url = URL(fileURLWithPath: path)
            do { markdown.append(JournalAttachment.markdown(id: try session.storeJournalAttachment(copying: url), name: url.lastPathComponent)) }
            catch { errors.append(error.localizedDescription) }
        }
        for blob in input.blobs ?? [] {
            guard let data = Data(base64Encoded: blob.base64) else { errors.append(String(localized: "붙여 넣은 파일을 읽지 못했습니다.")); continue }
            let name = blob.name ?? String(localized: "첨부 파일")
            do { markdown.append(JournalAttachment.markdown(id: try session.storeJournalAttachment(data, fileExtension: blob.ext), name: name)) }
            catch { errors.append(error.localizedDescription) }
        }
        return JournalAttachResult(markdown: markdown, errors: errors)
    }

    func journalAttachment(_ id: String) throws -> JournalAttachmentPath {
        JournalAttachmentPath(id: id, path: try openSession().journalAttachmentURL(for: id)?.path)
    }
}
