import Foundation

extension LibrarySession {
    public func knowledgeImports() throws -> [KnowledgeImport] { try database.entities("knowledgeImport", as: KnowledgeImport.self) }

    /// Parse and retain an explicitly selected file. Does not fetch pages or inspect browser profiles.
    @discardableResult public func importKnowledgeFile(at url: URL) throws -> KnowledgeImport {
        let access = ScopedAccess(url); defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(url)
        guard before.bytes <= KnowledgeLinkImport.maximumBytes else { throw KnowledgeError.invalid(String(localized: "가져올 파일은 4MiB 이하여야 합니다.")) }
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount: min(65536, KnowledgeLinkImport.maximumBytes + 1 - data.count)), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= KnowledgeLinkImport.maximumBytes else { throw KnowledgeError.invalid(String(localized: "가져올 파일은 4MiB 이하여야 합니다.")) }
            try Task.checkCancellation()
        }
        guard data.count == before.bytes, try FileFingerprint.read(url) == before else { throw KnowledgeError.invalid(String(localized: "파일을 읽는 중 내용이 바뀌었습니다. 내보내기가 끝난 후 다시 가져오세요.")) }
        let format: KnowledgeImportFormat
        switch url.pathExtension.lowercased() {
        case "html", "htm": format = .netscapeHTML
        case "txt", "tsv": format = .urlList
        default: throw KnowledgeError.invalid(String(localized: "북마크 HTML 또는 링크 목록 TXT/TSV 파일을 선택하세요."))
        }
        return try importKnowledgeLinks(data: data, filename: url.lastPathComponent, format: format)
    }

    @discardableResult public func importKnowledgeLinks(data: Data, filename: String, format: KnowledgeImportFormat) throws -> KnowledgeImport {
        guard !filename.isEmpty, filename.utf8.count <= 1024 else { throw KnowledgeError.invalid(String(localized: "가져온 파일 이름을 확인하세요.")) }
        let parsed = try KnowledgeLinkImport.parse(data, format: format), digest = FileDigest.sha256(data)
        return try knowledgeTransaction {
            if let prior = try knowledgeImports().first(where: { $0.contentDigest == digest && $0.format == format }) {
                guard try knowledgeImportRaw(importID: prior.id) == data else { throw KnowledgeError.invalid(String(localized: "보관된 원본 파일이 일치하지 않습니다.")) }; return prior
            }
            let rawID: UUID
            if let value = try database.rows("SELECT source_id FROM evidence_raw WHERE sha256=?", [.text(digest)]).first,
               let existing = UUID(uuidString: String(decoding: value, as: UTF8.self)) {
                guard let raw = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=? AND length(bytes)<=?", [.text(existing.uuidString), .real(Double(KnowledgeLinkImport.maximumBytes))]).first,
                      raw == data else { throw KnowledgeError.invalid(String(localized: "보관된 원본 파일의 해시가 일치하지 않습니다.")) }
                rawID = existing
            } else {
                struct Blob: Encodable { let id: UUID; let sha256: String; let bytes: Int }
                rawID = UUID()
                try database.insert(Blob(id: rawID, sha256: digest, bytes: data.count), id: rawID, kind: "knowledgeBlob")
                try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(rawID.uuidString), .text(digest), .data(data)])
            }
            var ids: [UUID] = []
            for value in parsed.entries {
                try Task.checkCancellation()
                let capture = KnowledgeCapture(id: UUID(), originalTitle: value.title, originalText: "", sourceURL: value.url, capturedAt: Date())
                try database.insert(capture, id: capture.id, kind: "knowledgeCapture")
                _ = try persistKnowledge(itemID: capture.id, previous: nil, title: value.title, notes: "", classification: .researched,
                    tripID: nil, day: nil, place: "", coordinate: nil, archived: false, reason: "사용자가 선택한 파일에서 가져옴")
                ids.append(capture.id)
            }
            let result = KnowledgeImport(id: UUID(), rawSourceID: rawID, filename: filename, format: format, contentDigest: digest, byteCount: data.count,
                itemIDs: ids, duplicateCount: parsed.duplicates, createdAt: Date())
            try database.insert(result, id: result.id, kind: "knowledgeImport"); return result
        }
    }

    public func knowledgeImportRaw(importID: UUID) throws -> Data {
        guard let record = try knowledgeImports().first(where: { $0.id == importID }),
              let data = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=? AND sha256=? AND length(bytes)<=?", [.text(record.rawSourceID.uuidString), .text(record.contentDigest), .real(Double(KnowledgeLinkImport.maximumBytes))]).first,
              data.count == record.byteCount, FileDigest.sha256(data) == record.contentDigest else { throw KnowledgeError.invalid(String(localized: "가져온 원본 파일을 검증할 수 없습니다.")) }
        return data
    }
    public func exportKnowledgeImport(importID: UUID, to folder: URL) throws -> URL {
        guard let record = try knowledgeImports().first(where: { $0.id == importID }) else { throw KnowledgeError.invalid(String(localized: "가져온 파일 기록이 없습니다.")) }
        let data = try knowledgeImportRaw(importID: importID), access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let url = try SafePath.resolve("Knowledge-\(record.id.uuidString).\(record.format == .netscapeHTML ? "html" : "txt")", under: folder)
        try ExclusiveFileExport.write(data, to: url); return url
    }
}
