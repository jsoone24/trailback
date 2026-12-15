import Foundation

public struct GeotagProposal: Sendable {
    public let photoID: UUID
    public let correctedTime: Date
    public let clockRevisionID: UUID?
    public let estimate: LocationEstimate
}

public struct PhotoLocationRevision: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let photoID: UUID
    public let estimate: LocationEstimate?
    public let correctedTime: Date?
    public let clockRevisionID: UUID?
    public let createdAt: Date
    public let reason: String
    public let supersedesID: UUID?
    public let manualAnchor: ManualPhotoAnchor?
    public let placeAssociationOnly: Bool?

    public var isNameOnlyAssociation: Bool { placeAssociationOnly == true && manualAnchor != nil && manualAnchor?.coordinate == nil }

    public init(id: UUID, photoID: UUID, estimate: LocationEstimate?, correctedTime: Date?, clockRevisionID: UUID?,
        createdAt: Date, reason: String, supersedesID: UUID?, manualAnchor: ManualPhotoAnchor? = nil,
        placeAssociationOnly: Bool? = nil) {
        self.id = id; self.photoID = photoID; self.estimate = estimate; self.correctedTime = correctedTime
        self.clockRevisionID = clockRevisionID; self.createdAt = createdAt; self.reason = reason
        self.supersedesID = supersedesID; self.manualAnchor = manualAnchor
        self.placeAssociationOnly = placeAssociationOnly
    }

    private enum CodingKeys: String, CodingKey {
        case id, photoID, estimate, correctedTime, clockRevisionID, createdAt, reason, supersedesID, manualAnchor, placeAssociationOnly
    }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy:CodingKeys.self)
        self.init(id:try values.decode(UUID.self,forKey:.id),photoID:try values.decode(UUID.self,forKey:.photoID),
            estimate:try values.decodeIfPresent(LocationEstimate.self,forKey:.estimate),correctedTime:try values.decodeIfPresent(Date.self,forKey:.correctedTime),
            clockRevisionID:try values.decodeIfPresent(UUID.self,forKey:.clockRevisionID),createdAt:try values.decode(Date.self,forKey:.createdAt),
            reason:try values.decode(String.self,forKey:.reason),supersedesID:try values.decodeIfPresent(UUID.self,forKey:.supersedesID),
            manualAnchor:try values.decodeIfPresent(ManualPhotoAnchor.self,forKey:.manualAnchor),
            placeAssociationOnly:try values.decodeIfPresent(Bool.self,forKey:.placeAssociationOnly))
        guard manualAnchor?.aiExplanation == nil || manualAnchor?.aiExplanation?.photoID == photoID else { throw AIPhotoError.invalidContext }
    }
}
