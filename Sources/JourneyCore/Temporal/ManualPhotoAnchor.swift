import Foundation

/// A person's place association. It is never a sensor sample or a traveled-route claim.
public struct ManualPhotoAnchor: Codable, Equatable, Sendable {
    public let placeName: String
    public let coordinate: GeoCoordinate?
    public let radiusMeters: Double?
    public let reason: String
    public let originalSHA256: String?
    public let aiExplanation: AIPhotoPlaceReference?
    public let mapPlace: PhotoMapPlaceReference?
    /// The place was worked out by the app for the owner, who accepted it (`EditSlot.slotCoordinate`
    /// after a time change, say): it reads as an estimate, never as a place the owner picked. Absent
    /// in older archives and for the owner's own places.
    public let estimated: Bool?
    public var isEstimate: Bool { estimated == true }

    public init(placeName: String, coordinate: GeoCoordinate?, radiusMeters: Double?, reason: String, originalSHA256: String?, aiExplanation: AIPhotoPlaceReference? = nil, mapPlace: PhotoMapPlaceReference? = nil,
        estimated: Bool = false) throws {
        let name = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        // A pin alone is enough: the owner fixing where a photo was taken need not name the place.
        guard !name.isEmpty || coordinate != nil, name.utf8.count <= 800, name.rangeOfCharacter(from: .newlines) == nil,
              !note.isEmpty, note.utf8.count <= 4000,
              radiusMeters.map({ $0.isFinite && $0 > 0 && $0 <= 100_000 && coordinate != nil }) ?? true,
              originalSHA256.map({ $0.count == 64 && $0.allSatisfy { $0.isHexDigit && $0.isASCII } }) ?? true else {
            throw LibraryError.temporal(String(localized: "지도 위치나 장소 이름 중 하나와 연결 근거가 필요합니다. 좌표가 있을 때만 0보다 크고 100km 이하인 범위를 지정할 수 있습니다."))
        }
        if let coordinate { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
        guard aiExplanation == nil || originalSHA256 == aiExplanation?.originalSHA256 else { throw AIPhotoError.invalidContext }
        if let mapPlace {
            try mapPlace.validate()
            guard coordinate == (mapPlace.isArea ? nil : mapPlace.coordinate) else {
                throw LibraryError.temporal(String(localized: "구역은 장소 이름으로만 연결합니다. 별도의 정확한 위치를 지정하려면 지도에서 직접 선택하세요."))
            }
        }
        self.placeName = name; self.coordinate = coordinate; self.radiusMeters = radiusMeters; self.reason = note; self.originalSHA256 = originalSHA256
        self.aiExplanation = aiExplanation
        self.mapPlace = mapPlace
        self.estimated = estimated ? true : nil
    }
    private enum CodingKeys: String, CodingKey { case placeName, coordinate, radiusMeters, reason, originalSHA256, aiExplanation, mapPlace, estimated }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(placeName: values.decode(String.self, forKey: .placeName), coordinate: values.decodeIfPresent(GeoCoordinate.self, forKey: .coordinate),
            radiusMeters: values.decodeIfPresent(Double.self, forKey: .radiusMeters), reason: values.decode(String.self, forKey: .reason),
            originalSHA256: values.decodeIfPresent(String.self, forKey: .originalSHA256),
            aiExplanation: values.decodeIfPresent(AIPhotoPlaceReference.self, forKey: .aiExplanation),
            mapPlace: values.decodeIfPresent(PhotoMapPlaceReference.self, forKey: .mapPlace),
            estimated: values.decodeIfPresent(Bool.self, forKey: .estimated) ?? false)
    }
}

extension String {
    /// A place name the owner gave, or nil when the place was only pinned on the map.
    public var nonEmptyName: String? { isEmpty ? nil : self }
}
