import Foundation

/// Durable work, not permission to watch/read a folder. This Mac's consent is stored separately.
public struct PhotoArrivalQueue: Codable, Equatable, Sendable {
    public let id: UUID
    public let sourceID: UUID
    let binding: PhotoArrivalSourceBinding
    public internal(set) var pending: [PhotoArrivalPending] = []
    public internal(set) var catchUp: PhotoArrivalRequest?
    public internal(set) var rootChanged = false

    init(source: SourceRecord, id: UUID = UUID()) {
        self.id = id; sourceID = source.id; binding = PhotoArrivalSourceBinding(source)
    }
}

public struct PhotoArrivalPending: Codable, Equatable, Sendable {
    public let relativePath: String
    public internal(set) var request: PhotoArrivalRequest
}

public struct PhotoArrivalRequest: Codable, Equatable, Sendable {
    public internal(set) var generation: UUID
    public let receivedAt: Date
    public internal(set) var retryAfter: Date
    public internal(set) var attempts: Int

    init(now: Date) {
        generation = UUID(); receivedAt = now; retryAfter = now.addingTimeInterval(15); attempts = 0
    }
    mutating func deferRetry(now: Date) {
        let delay = Self.retryDelay(after: attempts)
        generation = UUID() // Late completion from the failed attempt must not erase this retry.
        attempts = min(attempts + 1, 16)
        retryAfter = now.addingTimeInterval(delay)
    }
    var minimumLocalWait: TimeInterval { attempts == 0 ? 15 : Self.retryDelay(after: attempts - 1) }
    private static func retryDelay(after attempts: Int) -> TimeInterval { min(3600, 15 * pow(2, Double(min(attempts, 8)))) }
    var isValid: Bool {
        receivedAt.timeIntervalSince1970.isFinite && retryAfter.timeIntervalSince1970.isFinite && (0...16).contains(attempts)
    }
}

/// Bookmark refresh is benign; a different source connection must never consume old queued paths.
struct PhotoArrivalSourceBinding: Codable, Equatable, Sendable {
    let originalPath: String
    let libraryRelativePath: String?
    let volumeID: String?
    init(_ source: SourceRecord) {
        originalPath = source.originalPath; libraryRelativePath = source.libraryRelativePath; volumeID = source.volumeID
    }
}
