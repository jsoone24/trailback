import Foundation

/// A same-model sequence of embedded photo records between the airports of a reviewed time window or a conflicting photo pair.
/// Never identifies an individual device or passenger and never supplies route geometry.
public struct AirportCameraPassage: Identifiable, Sendable {
    public struct Sample: Identifiable, Sendable {
        public let id: UUID
        public let time: Date
        public let coordinate: GeoCoordinate
        public let clock: String
    }
    public let otherAirports: [AirportPlace]
    public let model: String
    public let samples: [Sample]
    public let unlocated: [AirportUnlocatedPhoto]
    public var id: UUID { samples[0].id }
    public var longestGap: TimeInterval {
        zip(samples, samples.dropFirst()).map { $1.time.timeIntervalSince($0.time) }.max() ?? 0
    }

    public static func find(for comparison: AirportPhotoClockComparison, moments: [TripPhotoMoment],
                            metadata: [UUID: PhotoMetadata], excluding: Set<UUID>, catalog: AirportCatalog) throws -> [Self] {
        guard let conflict = comparison.compare(firstPhotoID: nil, secondPhotoID: nil), conflict.conflictsWithDistance else { return [] }
        let padding: TimeInterval = 36 * 3600
        return try find(from: comparison.first.airport, to: comparison.second.airport,
            interval: conflict.first.time.addingTimeInterval(-padding)...conflict.second.time.addingTimeInterval(padding),
            conflictEdges: (conflict.first.time, conflict.second.time), moments: moments,
            metadata: metadata, excluding: excluding, catalog: catalog)
    }

    /// A flight candidate already has dated, directional endpoints. Never expand its window
    /// to find a more convenient departure or arrival from a different visit.
    public static func find(for candidate: RecallAirLegCandidate, moments: [TripPhotoMoment],
                            metadata: [UUID: PhotoMetadata], excluding: Set<UUID>, catalog: AirportCatalog) throws -> [Self] {
        let duration = candidate.end.timeIntervalSince(candidate.start)
        guard candidate.airportSourceDigest == catalog.sourceDigest, candidate.conflictingSamples.isEmpty,
              Set(candidate.observationIDs).count >= 2, candidate.from.id != candidate.to.id,
              (1200...129600).contains(duration) else { return [] }
        return try find(from: candidate.from, to: candidate.to, interval: candidate.start...candidate.end,
            conflictEdges: nil, moments: moments, metadata: metadata, excluding: excluding, catalog: catalog)
    }

    private static func find(from: AirportPlace, to: AirportPlace, interval: ClosedRange<Date>,
        conflictEdges: (Date, Date)?, moments: [TripPhotoMoment], metadata: [UUID: PhotoMetadata],
        excluding: Set<UUID>, catalog: AirportCatalog) throws -> [Self] {
        let separation = GeoMath.distance(from.coordinate, to.coordinate)
        var models: [String: [Sample]] = [:]
        var missing: [String: [AirportUnlocatedPhoto.Target]] = [:]
        for p in moments {
            try Task.checkCancellation()
            guard let t = p.time, interval.contains(t),
                  !excluding.contains(p.id), p.clockRevisionID == nil, p.locationRevisionID == nil, p.manualAnchor == nil,
                  let m = metadata[p.id], let name = m.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
                  let wall = m.capturedAt, let offset = m.timezoneOffset, (try? CameraClock.resolve(m).original) == t else { continue }
            if p.locationBasis == .unknown, p.coordinate == nil, m.latitude == nil, m.longitude == nil {
                missing[name, default: []].append(.init(id: p.id, time: t, clock: wall + " " + offset))
                continue
            }
            guard p.locationBasis == .embedded, let c = p.coordinate, c.latitude == m.latitude, c.longitude == m.longitude,
                  (m.horizontalPositioningErrorMeters.map { (0...200).contains($0) } ?? true) else { continue }
            models[name, default: []].append(.init(id: p.id, time: t, coordinate: c, clock: wall + " " + offset))
        }
        var results: [Self] = []
        for (model, unsorted) in models {
            let ordered = unsorted.sorted { ($0.time, $0.id.uuidString) < ($1.time, $1.id.uuidString) }
            var start: Int?
            for (i, sample) in ordered.enumerated() {
                try Task.checkCancellation()
                if GeoMath.distance(sample.coordinate, from.coordinate) <= 5_000 { start = i; continue }
                guard GeoMath.distance(sample.coordinate, to.coordinate) <= 5_000, let a = start else { continue }
                start = nil
                let window = ordered[a...i], duration = sample.time.timeIntervalSince(ordered[a].time)
                guard (1200...129600).contains(duration), (70...400).contains(separation / duration) else { continue }
                if let (first, second) = conflictEdges {
                    guard min(abs(sample.time.timeIntervalSince(second)), abs(ordered[a].time.timeIntervalSince(first))) <= 3 * 3600 else { continue }
                }
                let nearby: [AirportPlace]
                if window.count == 2, conflictEdges == nil {
                    // A sparse candidate can show its two photos, but no evidence about the interior.
                    nearby = []
                } else {
                    guard let places = try intermediateAirports(window, from: from, to: to, catalog: catalog) else { continue }
                    nearby = places
                }
                let unlocated = try AirportUnlocatedPhoto.comparisons(targets: missing[model] ?? [], ordered: ordered, passage: window)
                results.append(.init(otherAirports: nearby, model: model, samples: Array(window), unlocated: unlocated))
            }
        }
        return results.sorted { ($0.samples[0].time, $0.id.uuidString) < ($1.samples[0].time, $1.id.uuidString) }
    }

    private static func intermediateAirports(_ samples: ArraySlice<Sample>, from: AirportPlace, to: AirportPlace, catalog: AirportCatalog) throws -> [AirportPlace]? {
        let direct = GeoMath.distance(from.coordinate, to.coordinate)
        var total = 0.0, interior = false
        for (a, b) in zip(samples, samples.dropFirst()) {
            let d = GeoMath.distance(a.coordinate, b.coordinate), dt = b.time.timeIntervalSince(a.time)
            guard d <= 150 + 420 * dt else { return nil }
            total += d
        }
        guard total <= direct * 1.35 else { return nil }
        var places: [AirportPlace] = [], seen = Set<String>()
        for p in samples {
            try Task.checkCancellation()
            let near = try catalog.nearby(p.coordinate)
            for hit in near where hit.airport.id != from.id && hit.airport.id != to.id && seen.insert(hit.airport.id).inserted {
                places.append(hit.airport)
            }
            let nearestEnd = min(GeoMath.distance(p.coordinate, from.coordinate), GeoMath.distance(p.coordinate, to.coordinate))
            if nearestEnd >= 20_000 { interior = true }
        }
        return interior ? places : nil
    }
}
