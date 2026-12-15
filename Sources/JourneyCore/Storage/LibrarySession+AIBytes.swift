import Foundation

extension LibrarySession {
    func retainAIBytes(_ data: Data, limit: Int, kind: String = "aiPhotoBlob") throws -> UUID {
        guard !data.isEmpty, data.count <= limit else { throw AIPhotoError.invalidContext }
        let digest = AIContentDigest.sha256(data)
        if let value = try database.rows("SELECT source_id FROM evidence_raw WHERE sha256=?", [.text(digest)]).first,
           let id = UUID(uuidString: String(decoding: value, as: UTF8.self)) {
            guard try readAIBytes(id: id, digest: digest, limit: limit) == data else { throw AIPhotoError.invalidContext }; return id
        }
        struct Blob: Encodable { let id: UUID; let sha256: String; let bytes: Int }
        let id = UUID()
        try database.insert(Blob(id: id, sha256: digest, bytes: data.count), id: id, kind: kind)
        try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(id.uuidString), .text(digest), .data(data)])
        return id
    }
    func readAIBytes(id: UUID, digest: String, limit: Int) throws -> Data {
        try Self.verifiedAIBytes(aiBytesRow(id: id, digest: digest, limit: limit), digest: digest)
    }
    /// The stored bytes as read, before their digest is checked: the read stays on the library's
    /// connection, the check may run on any thread.
    func aiBytesRow(id: UUID, digest: String, limit: Int) throws -> Data? {
        try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=? AND sha256=? AND length(bytes)<=?", [.text(id.uuidString), .text(digest), .real(Double(limit))]).first
    }
    static func verifiedAIBytes(_ data: Data?, digest: String) throws -> Data {
        guard let data, AIContentDigest.sha256(data) == digest else { throw AIPhotoError.invalidContext }
        return data
    }
}
