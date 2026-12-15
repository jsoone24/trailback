import Foundation

/// Read-only evidence, never a clock, position estimate, or route waypoint.
/// Group by recorded model name (not device identity) on the trip's corrected time axis.
public struct CameraModelGPSComparison: Sendable {
    public struct Sample: Identifiable, Sendable {
        public let id: UUID
        public let seconds: TimeInterval
        public let distanceMeters: Double?
    }
    public let model: String
    public let samples: [Sample]
    public var bracketsAgree: Bool {
        samples.contains { $0.seconds < 0 } && samples.contains { $0.seconds > 0 } &&
        samples.allSatisfy { ($0.distanceMeters ?? .infinity) <= 150 }
    }

    public static func compare(target: UUID, moments: [TripPhotoMoment],
        metadata: (UUID) -> PhotoMetadata?) -> Self? {
        guard let targetMetadata = metadata(target),
              let model = modelName(targetMetadata), let coordinate = gps(targetMetadata),
              let time = moments.first(where: { $0.id == target })?.time else { return nil }
        var closestBefore: TimeInterval?, closestAfter: TimeInterval?
        var before = [Sample](), after = [Sample](), simultaneous = [Sample]()
        for moment in moments where moment.id != target {
            guard let stamp = moment.time else { continue }
            let offset = stamp.timeIntervalSince(time)
            guard abs(offset) <= 300, let info = metadata(moment.id), modelName(info) == model else { continue }
            if offset < 0, let closestBefore, offset < closestBefore { continue }
            if offset > 0, let closestAfter, offset > closestAfter { continue }
            let sample = Sample(id: moment.id, seconds: offset, distanceMeters: gps(info).map { GeoMath.distance(coordinate, $0) })
            if offset < 0 {
                if offset != closestBefore { closestBefore = offset; before.removeAll(keepingCapacity: true) }
                before.append(sample)
            } else if offset > 0 {
                if offset != closestAfter { closestAfter = offset; after.removeAll(keepingCapacity: true) }
                after.append(sample)
            } else { simultaneous.append(sample) }
        }
        func ordered(_ samples: [Sample]) -> [Sample] { samples.sorted { $0.id.uuidString < $1.id.uuidString } }
        return Self(model: model, samples: ordered(before) + ordered(simultaneous) + ordered(after))
    }
    private static func modelName(_ metadata: PhotoMetadata) -> String? {
        let text = metadata.camera?.trimmingCharacters(in: .whitespacesAndNewlines)
        return text?.isEmpty == false ? text : nil
    }
    private static func gps(_ metadata: PhotoMetadata) -> GeoCoordinate? {
        guard let lat = metadata.latitude, let lon = metadata.longitude else { return nil }
        return try? GeoCoordinate(latitude: lat, longitude: lon)
    }
}
