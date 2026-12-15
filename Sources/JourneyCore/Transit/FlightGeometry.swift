import Foundation

public struct FlightGeometrySegment: Codable, Sendable {
    public let geometry: [GeoCoordinate]
    public let observationIDs: [UUID]
    public let state: TravelEvidenceState
}
public struct FlightTrackGap: Codable, Sendable {
    public let fromObservationID: UUID
    public let toObservationID: UUID
    public let start: Date
    public let end: Date
    public let reason: String
}
public struct FlightGeometry: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case greatCircleFallback, recordedTrackSamples }
    public let kind: Kind
    public let segments: [FlightGeometrySegment]
    public let gaps: [FlightTrackGap]
    public let observationIDs: [UUID]
    public let notes: [String]
}

public enum FlightGeometryBuilder {
    /// Endpoint-only alternative. Does not supply flight identity, timetable or historical track evidence.
    public static func greatCircle(from: GeoCoordinate, to: GeoCoordinate, samples: Int = 129) throws -> FlightGeometry {
        guard (2...1025).contains(samples) else { throw LibraryError.temporal("Use 2–1,025 points for a bounded great-circle fallback.") }
        let points = (0..<samples).compactMap { GeoMath.interpolate(from, to, fraction: Double($0) / Double(samples - 1)) }
        let known = points.count == samples && GeoMath.distance(from, to) > 1
        return FlightGeometry(kind: .greatCircleFallback,
            segments: known ? [FlightGeometrySegment(geometry: points, observationIDs: [], state: .inferred)] : [], gaps: [], observationIDs: [],
            notes: [known ? "Great-circle endpoint fallback, not an actual flown track or airway corridor." : "Coincident or nearly antipodal endpoints do not define a unique useful fallback; geometry remains unknown.",
                "No flight number, aircraft, operational route, departure time or altitude is inferred."])
    }

    /// Sample polylines preserve measured/reported points; between-sample positions and flight identity remain unverified.
    public static func fromTrack(_ points: [TrackObservation], maximumGap: TimeInterval = 120, maximumSpeed: Double = 400, maximumAccuracy: Double = 200) throws -> FlightGeometry {
        guard (2...100_000).contains(points.count), maximumGap.isFinite, (1...86_400).contains(maximumGap), maximumSpeed.isFinite, maximumSpeed > 0, maximumSpeed <= 1000,
              maximumAccuracy.isFinite, (0...10_000).contains(maximumAccuracy), points.allSatisfy({ $0.timestamp.timeIntervalSince1970.isFinite }) else {
            throw LibraryError.temporal("Choose 2–100,000 timed samples and finite, positive flight-track gap/speed bounds.")
        }
        struct Key: Hashable { let source: UUID; let segment: String }
        let groups = Dictionary(grouping: points) { Key(source: $0.sourceID, segment: $0.segmentID) }
        let keys = groups.keys.sorted { ($0.source.uuidString, $0.segment) < ($1.source.uuidString, $1.segment) }
        var segments: [FlightGeometrySegment] = [], gaps: [FlightTrackGap] = []
        func eligible(_ point: TrackObservation) -> Bool {
            point.origin.isTrackEvidence && (point.accuracyMeters.map { $0.isFinite && $0 >= 0 && $0 <= maximumAccuracy } ?? true)
        }
        func append(_ chain: [TrackObservation]) {
            if chain.count >= 2 { segments.append(FlightGeometrySegment(geometry: chain.map(\.coordinate), observationIDs: chain.map(\.id), state: .observed)) }
        }
        for key in keys {
            let ordered = (groups[key] ?? []).sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
            var chain: [TrackObservation] = ordered.first.map { eligible($0) ? [$0] : [] } ?? []
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                try Task.checkCancellation()
                let elapsed = b.timestamp.timeIntervalSince(a.timestamp)
                let reason: String?
                if !eligible(a) || !eligible(b) { reason = "Derived or out-of-profile accuracy sample; no recorded flight-track connection is asserted." }
                else if elapsed <= 0 { reason = "Non-increasing sample time; no connecting geometry." }
                else if elapsed > maximumGap { reason = "Sample gap exceeds the declared \(Int(maximumGap)) s limit." }
                else if GeoMath.distance(a.coordinate, b.coordinate) / elapsed > maximumSpeed { reason = "Sample displacement exceeds the declared \(Int(maximumSpeed)) m/s profile." }
                else { reason = nil }
                if let reason {
                    append(chain); chain = eligible(b) ? [b] : []
                    gaps.append(FlightTrackGap(fromObservationID: a.id, toObservationID: b.id, start: a.timestamp, end: b.timestamp, reason: reason))
                } else { chain.append(b) }
            }
            append(chain)
        }
        return FlightGeometry(kind: .recordedTrackSamples, segments: segments, gaps: gaps, observationIDs: points.map(\.id),
            notes: ["Geometry retains recorded/reported sample coordinates. Lines within a sample polyline do not prove every between-sample position.",
                "Flight association/identity must come from separate reviewed evidence; location samples alone do not establish an aircraft or flight number.",
                "Sources and original segment boundaries never merge. Gaps, implausible displacements and derived samples never get fabricated bridges.",
                "Declared profile: gap ≤\(Int(maximumGap)) s, displacement speed ≤\(Int(maximumSpeed)) m/s, reported accuracy ≤\(Int(maximumAccuracy)) m when present. Missing accuracy remains unknown."])
    }
}
