import Foundation

public struct LocationEstimate: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case recorded, interpolated }
    public let coordinate: GeoCoordinate
    public let kind: Kind
    public let sourceID: UUID
    public let evidencePointIDs: [UUID]
    public let radiusMeters: Double
    public let method: String
    public let assumptions: [String]?
    public var parameters: GeotagInterpolationParameters? = nil
    public var confidence: String { kind == .recorded ? "Reported point" : "Tentative interpolation" }
}

public enum GeotagInterpolator {
    /// Position hypothesis only. This never establishes traveled route geometry.
    public static func estimate(at time: Date, points: [TrackObservation], maximumGap: TimeInterval = 600, maximumSpeed: Double = 70) -> LocationEstimate? {
        let eligible = points.filter { $0.origin != .timelineDerived && $0.origin != .humanPhotoPlace && $0.origin != .reviewedPhotoLocation && $0.origin != .automaticPhotoPlace }.sorted { $0.timestamp < $1.timestamp }
        if let exact = eligible.first(where: { abs($0.timestamp.timeIntervalSince(time)) < 0.001 }) {
            return LocationEstimate(coordinate: exact.coordinate, kind: .recorded, sourceID: exact.sourceID,
                evidencePointIDs: [exact.id], radiusMeters: exact.accuracyMeters ?? 25, method: "reported-point-v1", assumptions: ["Imported coordinates are source reports, not ground-truth camera location."] + (exact.accuracyMeters == nil ? ["Accuracy unavailable; 25 m is an assumed modeling margin."] : ["Source-reported accuracy is not a guaranteed error bound."]))
        }
        guard let parameters = try? GeotagInterpolationParameters(maximumGap:maximumGap,maximumSpeed:maximumSpeed) else { return nil }
        let groups = Dictionary(grouping: eligible) { $0.sourceID.uuidString + "/" + $0.segmentID }
        var candidates: [(TimeInterval, LocationEstimate)] = []
        for group in groups.values {
            guard let before = group.last(where: { $0.timestamp < time }), let after = group.first(where: { $0.timestamp > time }) else { continue }
            let elapsed = after.timestamp.timeIntervalSince(before.timestamp)
            guard elapsed > 0, elapsed <= maximumGap, maximumSpeed > 0,
                  GeoMath.distance(before.coordinate, after.coordinate) / elapsed <= maximumSpeed,
                  let coordinate = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: time.timeIntervalSince(before.timestamp) / elapsed) else { continue }
            // Conservative motion envelope, not a calibrated statistical confidence interval.
            let beforeEnvelope = time.timeIntervalSince(before.timestamp) * maximumSpeed + GeoMath.distance(before.coordinate, coordinate)
            let afterEnvelope = after.timestamp.timeIntervalSince(time) * maximumSpeed + GeoMath.distance(after.coordinate, coordinate)
            let radius = max(before.accuracyMeters ?? 25, after.accuracyMeters ?? 25) + min(beforeEnvelope, afterEnvelope)
            guard radius.isFinite else { continue }
            candidates.append((elapsed, LocationEstimate(coordinate: coordinate, kind: .interpolated, sourceID: before.sourceID,
                evidencePointIDs: [before.id, after.id], radiusMeters: radius, method: "spherical-time-interpolation-v1; conditional envelope, not route evidence", assumptions: ["Assumes speed stays below \(maximumSpeed) m/s and the imported point times/coordinates are valid.", "Reported endpoint accuracy, or an assumed 25 m margin when unavailable; not a calibrated confidence interval."],parameters:parameters)))
        }
        return candidates.sorted { $0.0 == $1.0 ? $0.1.sourceID.uuidString < $1.1.sourceID.uuidString : $0.0 < $1.0 }.first?.1
    }
}
