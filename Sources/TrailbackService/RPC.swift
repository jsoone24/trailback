import Foundation
import JourneyCore

/// The JSON-RPC 2.0 messages `trailbackd` reads and writes, one JSON object per line.
/// See the design note "Trailback 화면 없는 핵심(trailbackd) 설계안".
public enum RPC {
    /// Bumped when a method's params or result change in a way an older screen cannot read.
    public static let protocolVersion = 1

    struct Request: Decodable {
        let jsonrpc: String?
        let id: JSONValue?
        let method: String?
        let params: JSONValue?
        /// Set on the screen's answer to a request this core sent it.
        let result: JSONValue?
        let error: ResponseError?
    }

    struct ResponseError: Decodable {
        let code: Int?
        let message: String?
    }

    /// A request the core sends the screen (`map.snapshot`); its id is "core-N".
    struct Outgoing<Params: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: String
        let method: String
        let params: Params
    }

    struct Success<Result: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let id: JSONValue
        let result: Result
    }

    /// A message with no id, sent by the core on its own (a job's progress and end).
    struct Notification<Params: Encodable>: Encodable {
        let jsonrpc = "2.0"
        let method: String
        let params: Params
    }

    struct Failure: Encodable {
        struct Body: Encodable {
            let code: Int
            let message: String
            /// `kind`, and for an error that is not the service's own: `suggestion`, `technical` and `recovery` as a job's failure carries them.
            let data: [String: String]?
        }
        let jsonrpc = "2.0"
        let id: JSONValue
        let error: Body
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        // A screen's own clock writes times as JavaScript does ("2025-11-02T02:30:00.000Z"): the whole-second form and the
        // one with fractions are both read.
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = ISO8601DateFormatter().date(from: text) { return date }
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 time: \(text)"))
        }
        return decoder
    }
}

/// A failure answered to the screen. `kind` is a stable word the screen can branch on; `message` is for people.
public struct ServiceError: Error, Sendable {
    public let code: Int
    public let kind: String
    public let message: String
    /// What to do next, the error's technical text and the one recovery action (`OwnerErrorText`), when the error came from the core.
    public var suggestion: String? = nil
    public var technical: String? = nil
    public var recovery: String? = nil

    public init(code: Int = -32000, kind: String, message: String) {
        self.code = code; self.kind = kind; self.message = message
    }
    init(_ error: any Error) {
        let text = OwnerErrorText(error)
        self.init(kind: "core", message: text.message)
        suggestion = text.suggestion.isEmpty ? nil : text.suggestion
        technical = text.technical ?? String(describing: error)
        recovery = OwnerErrorWords.recovery(text.recovery)
    }

    static func parse(_ detail: String) -> Self { .init(code: -32700, kind: "parse", message: detail) }
    static func invalidRequest(_ detail: String) -> Self { .init(code: -32600, kind: "invalidRequest", message: detail) }
    static func unknownMethod(_ name: String) -> Self { .init(code: -32601, kind: "unknownMethod", message: "Unknown method: \(name)") }
    static func invalidParams(_ detail: String) -> Self { .init(code: -32602, kind: "invalidParams", message: detail) }
    static let noLibrary = Self(kind: "noLibrary", message: "No library is open. Call library.open first.")
    static func notFound(_ what: String) -> Self { .init(kind: "notFound", message: "\(what) was not found.") }
}
