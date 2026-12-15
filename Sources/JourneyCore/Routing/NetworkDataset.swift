import Foundation

public struct NetworkDataset: Identifiable, Codable, Equatable, Sendable {
    public enum Origin: String, Codable, CaseIterable, Sendable {
        case openStreetMap = "OpenStreetMap · ODbL", synthetic = "Synthetic fixture", other = "Other / user-provided"
    }
    public let id: UUID
    public let title: String
    public let contentDigest: String
    public let importedAt: Date
    public let origin: Origin
    public let attribution: String
    public let licenseURL: String?
    public let nodeCount: Int
    public let wayCount: Int
    public let warnings: [String]
    public var includesTransportWays: Bool? = nil
    // Derived by the same parser as the in-memory extent. Absent in older archives.
    var coverageExtentV1: NetworkCoverageExtent? = nil
    var roadSubsetCoverageV1: RoadSubsetCoverage? = nil

    var verifiedRoadSubsetMetadata: RoadSubsetCoverage? {
        guard let stamp = roadSubsetCoverageV1, !stamp.sourceDigest.isEmpty, stamp.sourceDigest == contentDigest,
              stamp.extent?.isUsable != false else { return nil }
        return stamp
    }

    public var needsCoveragePreparation: Bool {
        coverageExtentV1?.isUsable != true ||
            (includesTransportWays == true && verifiedRoadSubsetMetadata == nil)
    }
}

/// A known transport-only source is different from unprepared metadata.
struct RoadSubsetCoverage: Codable, Equatable, Sendable {
    enum Result: Codable, Equatable, Sendable {
        case noRoads
        case bounds(NetworkCoverageExtent)
    }

    let sourceDigest: String
    let result: Result
    private enum CodingKeys: String, CodingKey { case sourceDigest, result }

    init(sourceDigest: String, extent: NetworkCoverageExtent?) {
        self.sourceDigest = sourceDigest
        result = extent.map(Result.bounds) ?? .noRoads
    }

    init(from decoder: Decoder) {
        let fields = try? decoder.container(keyedBy: CodingKeys.self)
        if let digest = try? fields?.decode(String.self, forKey: .sourceDigest),
           let result = try? fields?.decode(Result.self, forKey: .result) {
            sourceDigest = digest
            self.result = result
        } else {
            // A malformed optional derivative is never used as a coverage result.
            sourceDigest = ""
            result = .noRoads
        }
    }

    var extent: NetworkCoverageExtent? {
        guard case .bounds(let extent) = result else { return nil }
        return extent
    }
}
