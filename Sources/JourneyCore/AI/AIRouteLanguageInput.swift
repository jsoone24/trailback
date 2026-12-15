import Foundation

public struct AIRouteLanguageContext: Codable, Equatable, Sendable {
    public struct Point: Codable, Equatable, Sendable {
        public let id: UUID
        public let index: Int
        public let time: Date
        public let coordinate: GeoCoordinate
        public let label: String?
        public let localTime: String
    }
    public let version: String
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let analysisID: UUID
    public let analysisSignature: String
    public let movementID: UUID
    public let fullInputDigest: String
    public let originalPointCount: Int
    public let points: [Point]
    public let currentStages: [RecallRouteStageBoundary]
    public let instruction: String
    public let sourceDigests: [String: String]
    public let timeZoneID: String
    public var partitionRevisionID: UUID? = nil
    func canonicalData() throws -> Data { let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(self) }
}

public struct AIRouteLanguageInput: Sendable {
    public let context: AIRouteLanguageContext
    public let fingerprint: String
    init(context: AIRouteLanguageContext) throws {
        let data = try context.canonicalData()
        guard data.count <= 32 * 1024 else { throw LibraryError.temporal(String(localized: "경로 설명과 전환 기준의 분량을 줄여주세요.")) }
        self.context = context; fingerprint = FileDigest.sha256(data)
    }
}

public struct AIRouteLanguageSuggestion: Codable, Equatable, Sendable {
    public let stages: [RecallRouteStageBoundary]
    public let explanation: String
    public let questions: [String]
    public let limitations: [String]
}
