import Foundation
import CryptoKit

/// Versioned namespaces belong to the immutable evidence formats using this helper.
enum PhotoEvidenceIdentifier {
    static func make(_ value: String) throws -> UUID {
        var bytes = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 15) | 0x80; bytes[8] = (bytes[8] & 63) | 0x80
        let hex = bytes.map { String(format: "%02x", $0) }
        let text = [hex[0..<4].joined(), hex[4..<6].joined(), hex[6..<8].joined(), hex[8..<10].joined(), hex[10..<16].joined()].joined(separator: "-")
        guard let id = UUID(uuidString: text) else { throw LibraryError.temporal(String(localized: "사진 위치 근거 ID를 만들지 못했습니다.")) }
        return id
    }
}
