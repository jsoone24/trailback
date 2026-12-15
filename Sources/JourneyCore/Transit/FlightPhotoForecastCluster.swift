import Foundation

public struct FlightPhotoForecastCluster: Identifiable, Equatable, Sendable {
    public let id: String
    public let coordinate: GeoCoordinate
    public let records: [FlightPhotoForecastRevision]
}

/// Screen-density grouping for forecast annotations only. Does not construct photo
/// moments or turn a forecast center into an actual photo/landmark coordinate.
public enum FlightPhotoForecastClustering {
    /// `counting` is the part of the region that is on screen: the cell is sized for the groups
    /// inside it, while every forecast of the wider region is grouped, so panning keeps the groups.
    public static func groups(_ records: [FlightPhotoForecastRevision], center: GeoCoordinate,
        latitudeSpan: Double, longitudeSpan: Double, width: Double, height: Double, maximumClusters: Int = 120,
        counting: RecallMapWindow? = nil) throws -> [FlightPhotoForecastCluster] {
        guard records.count <= 100_000, Set(records.map(\.photoID)).count == records.count, records.allSatisfy({ $0.correctedTime.timeIntervalSince1970.isFinite }), latitudeSpan.isFinite, longitudeSpan.isFinite,
              (0.000001...180).contains(latitudeSpan), (0.000001...360).contains(longitudeSpan),
              width.isFinite, height.isFinite, width > 0, height > 0, (1...500).contains(maximumClusters) else {
            throw LibraryError.temporal(String(localized: "비행 사진 예상의 지도 표시 범위를 확인하세요."))
        }
        _ = try GeoCoordinate(latitude: center.latitude, longitude: center.longitude)
        let visible = records.filter { value in
            let point = value.forecast.coordinate
            let dx = abs(point.longitude-center.longitude).truncatingRemainder(dividingBy:360)
            return abs(point.latitude-center.latitude) <= latitudeSpan*0.65 && min(dx,360-dx) <= longitudeSpan*0.65
        }
        var cell = pow(2, floor(log2(max(0.000001,max(latitudeSpan*90/height,longitudeSpan*110/width)))))
        func key(_ record: FlightPhotoForecastRevision) -> String {
            let p = record.forecast.coordinate, longitude = p.longitude == 180 ? -180 : p.longitude
            return "\(Int(floor((p.latitude+90)/cell))):\(Int(floor((longitude+180)/cell)))"
        }
        let counted = counting.map { window in visible.filter { window.contains($0.forecast.coordinate) } } ?? visible
        while cell < 1024 {
            try Task.checkCancellation()
            if Set(counted.map(key)).count <= maximumClusters { break }
            cell *= 2
        }
        return Dictionary(grouping:visible, by:key).map { key, values in
            let sorted = values.sorted { $0.correctedTime == $1.correctedTime ? $0.photoID.uuidString < $1.photoID.uuidString : $0.correctedTime < $1.correctedTime }
            return .init(id:"forecast:\(cell):\(key)",coordinate:sorted[0].forecast.coordinate,records:sorted)
        }.sorted { $0.id < $1.id }
    }
}
