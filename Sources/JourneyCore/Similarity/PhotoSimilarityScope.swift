import Foundation

public struct PhotoSimilarityScope: Codable, Equatable, Sendable {
    public static let maximumReferences = 20_000
    public static let maximumBytes = 32 * 1024 * 1024
    public let configuration: NativePhotoSimilarityConfiguration
    public let target: PhotoSimilarityReference
    public let references: [PhotoSimilarityReference]
    public let unavailablePhotoIDs: [UUID]
    public let uninformativePhotoIDs: [UUID]
    public let timeZoneID: String
    public var referenceCount: Int { references.count + unavailablePhotoIDs.count + uninformativePhotoIDs.count }
    func canonicalData() throws -> Data {
        guard TimeZone(identifier:timeZoneID) != nil, referenceCount <= Self.maximumReferences,
              Set(references.map(\.id)+unavailablePhotoIDs+uninformativePhotoIDs).count == referenceCount,
              !(references.map(\.id)+unavailablePhotoIDs+uninformativePhotoIDs).contains(target.id) else { throw AIPhotoError.invalidContext }
        try target.validate()
        for value in references { try value.validate() }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumBytes else { throw AIPhotoError.invalidContext }
        return data
    }
}
