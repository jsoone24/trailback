import Foundation

public struct GeoCoordinate: Codable, Hashable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public init(latitude: Double, longitude: Double) throws {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw LibraryError.temporal(String(localized: "위도는 −90~90도, 경도는 −180~180도 사이의 수로 입력하세요."))
        }
        self.latitude = latitude
        self.longitude = longitude
    }

    /// A manual coordinate is a pair: a blank or invalid field is not zero.
    public init?(latitudeText: String, longitudeText: String) {
        func decimal(_ value: String) -> Double? {
            Double(value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard let latitude = decimal(latitudeText), let longitude = decimal(longitudeText),
              let value = try? Self(latitude: latitude, longitude: longitude) else { return nil }
        self = value
    }
}
