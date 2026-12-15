import Foundation

/// Public centerlines for reference and user-directed drawing. They are not input to an automatic route solver.
public struct AirfieldReference: Sendable {
    public struct Line: Identifiable, Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable { case runway, taxiway, taxilane }
        public let id: Int64
        public let kind: Kind
        public let coordinates: [GeoCoordinate]
    }

    public let airport: String
    public let lines: [Line]

    public init(data: Data) throws {
        struct Asset: Decodable { let version: Int; let airport: String; let lines: [Line] }
        guard data.count <= 3_000_000 else { throw Self.invalidAsset }
        let asset = try JSONDecoder().decode(Asset.self, from: data)
        guard asset.version == 1, asset.airport.utf8.count == 3,
              asset.airport.utf8.allSatisfy({ (65...90).contains($0) }),
              !asset.lines.isEmpty, asset.lines.count <= 4_000,
              Set(asset.lines.map(\.id)).count == asset.lines.count,
              asset.lines.reduce(0, { $0 + $1.coordinates.count }) <= 40_000 else { throw Self.invalidAsset }
        for line in asset.lines {
            guard line.id > 0, line.coordinates.count >= 2, line.coordinates.first != line.coordinates.last else {
                throw Self.invalidAsset
            }
            for point in line.coordinates {
                _ = try GeoCoordinate(latitude: point.latitude, longitude: point.longitude)
            }
        }
        airport = asset.airport
        lines = asset.lines
    }

    /// Keep drawing fast by projecting only the nearest public centerlines around
    /// the recorded anchors. Never connect separate ways or snap the user's line.
    public func nearbyLines(anchors: [GeoCoordinate], radiusMeters: Double = 1_500, limit: Int = 160) throws -> [Line] {
        guard !anchors.isEmpty, anchors.count <= 3, (0...3_000).contains(radiusMeters), (1...300).contains(limit) else { return [] }
        var ranked: [(Line, Double)] = []
        for line in lines {
            try Task.checkCancellation()
            var distance = Double.infinity
            for (first, last) in zip(line.coordinates, line.coordinates.dropFirst()) {
                for anchor in anchors {
                    if let projection = GeoMath.project(anchor, onto: first, to: last) {
                        distance = min(distance, projection.distanceMeters)
                    }
                }
            }
            if distance <= radiusMeters { ranked.append((line, distance)) }
        }
        ranked.sort { ($0.1, $0.0.id) < ($1.1, $1.0.id) }
        return ranked.prefix(limit).map(\.0)
    }

    private static var invalidAsset: LibraryError { .temporal(String(localized: "공항 참고선 자료의 내용을 확인할 수 없습니다.")) }
}
