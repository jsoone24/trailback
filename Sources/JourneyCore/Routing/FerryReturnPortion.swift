import Foundation

public struct FerryReturnPortion: Identifiable, Sendable {
    public var id: UUID { first.id }
    public let first: TrackObservation
    public let middle: TrackObservation
    public let last: TrackObservation
    public let wayID: Int64
}

extension FerryAnchorPreview {
    public func canCompareReturn(_ path: TransportNetworkPath) -> Bool {
        guard let id = path.wayIDs.first, path.wayIDs.allSatisfy({ $0 == id }), !path.weakObservationFit,
              path.feasibleUnderProfile, !conflictsWithPublishedDuration(path) else { return false }
        return references[id]?.spansEnds(from: departure.coordinate, to: arrival.coordinate) == true
    }

    /// Suggest observation IDs for a *partial* return, not new coordinates or a
    /// boarding. The caller must route the reverse anchors and validate the line.
    public func findReturnPortions(path: TransportNetworkPath, observations: [TrackObservation],
                                   day: TripRecallDay) throws -> [FerryReturnPortion] {
        guard canCompareReturn(path), let way = path.wayIDs.first, let destination = path.geometry.last,
              let origin = path.geometry.first, path.geometry.count >= 2 else { return [] }
        let points = observations.filter {
            $0.timestamp > arrival.timestamp && day.contains($0.timestamp) &&
            ($0.origin == .photoGPS || $0.origin == .recordedTrack || $0.origin == .reportedLocation) &&
            ($0.accuracyMeters ?? 0) <= 100
        }
        let edges = Array(zip(path.geometry.reversed(), path.geometry.reversed().dropFirst()))
        guard points.count <= 8000, points.isEmpty || edges.count <= 500_000 / points.count else {
            throw LibraryError.temporal(String(localized: "항로와 기록이 많습니다. 첫 위치와 마지막 위치를 직접 선택하세요."))
        }
        let lengths = edges.map { GeoMath.distance($0.0, $0.1) }
        let times = Dictionary(grouping: points, by: \.timestamp)
        struct Fix { let point: TrackObservation; let progress: Double; let offset: Double }
        var start: TrackObservation?, firstInterior: Fix?, lastInterior: Fix?
        var result = [FerryReturnPortion]()
        func finish() {
            if let start, let firstInterior, let lastInterior, lastInterior.progress - firstInterior.progress >= 100,
               lastInterior.progress >= 300 {
                result.append(.init(first: start, middle: firstInterior.point, last: lastInterior.point, wayID: way))
            }
            start = nil; firstInterior = nil; lastInterior = nil
        }
        for time in times.keys.sorted() {
            try Task.checkCancellation()
            if let start, time.timeIntervalSince(start.timestamp) > FerryAnchorDiscovery.maximumElapsedSeconds { finish() }
            var dock: TrackObservation?, interior = [Fix](), offLine = false
            for pt in times[time, default: []] {
                // A fix at the original departure cannot demonstrate motion on
                // the water. Preserve it in the independent evidence comparison.
                if GeoMath.distance(pt.coordinate, origin) <= 100 { continue }
                if GeoMath.distance(pt.coordinate, destination) <= 100 {
                    if dock == nil || pt.id.uuidString < dock!.id.uuidString { dock = pt }
                    continue
                }
                var length = 0.0, best: Fix?
                var nearby = [Fix]()
                for (i,edge) in edges.enumerated() {
                    if let projection = GeoMath.project(pt.coordinate, onto: edge.0, to: edge.1), projection.isUnique, projection.distanceMeters <= 100 {
                        let fix = Fix(point: pt, progress: length + projection.fraction * lengths[i], offset: projection.distanceMeters)
                        nearby.append(fix)
                        if best == nil || fix.offset < best!.offset { best = fix }
                    }
                    length += lengths[i]
                }
                if let best {
                    let alternative = nearby.contains { $0.offset <= best.offset + 15 && abs($0.progress - best.progress) > 100 }
                    if !alternative { interior.append(best) } else { offLine = true }
                } else { offLine = true }
            }
            if offLine || (dock != nil && !interior.isEmpty) { finish(); continue }
            if let dock { finish(); start = dock; continue }
            guard let start, let fix = interior.min(by: { ($0.offset,$0.point.id.uuidString) < ($1.offset,$1.point.id.uuidString) }) else { continue }
            guard interior.allSatisfy({ abs($0.progress - fix.progress) <= 100 }) else { finish(); continue }
            let priorTime = lastInterior?.point.timestamp ?? start.timestamp
            if time.timeIntervalSince(priorTime) > 20 * 60 { finish(); continue }
            if let lastInterior, fix.progress < lastInterior.progress - 75 { finish(); continue }
            let delta = fix.progress - (lastInterior?.progress ?? 0)
            if delta > time.timeIntervalSince(priorTime) * 25 + 100 { finish(); continue }
            if firstInterior == nil { firstInterior = fix }
            if lastInterior.map({ fix.progress > $0.progress }) ?? true { lastInterior = fix }
        }
        finish()
        return result
    }

    /// Keep only an independently recalculated path on the requested way that
    /// also runs near the intervening fix. Never display an unrelated first hit.
    public func matchingReturn(_ portion: FerryReturnPortion) throws -> Self? {
        guard departure.id == portion.first.id, arrival.id == portion.last.id,
              departure.timestamp < portion.middle.timestamp && portion.middle.timestamp < arrival.timestamp else { return nil }
        let selected = try paths.filter { p in
            guard p.feasibleUnderProfile, !p.weakObservationFit, !p.wayIDs.isEmpty,
                  p.wayIDs.allSatisfy({ $0 == portion.wayID }), onlyPartOfMappedWay(p) else { return false }
            let middle = try compareIntermediate([portion.middle], path: p)
            return middle.close == 1
        }
        guard !selected.isEmpty else { return nil }
        return Self(tripRevisionID: tripRevisionID, analysisID: analysisID, departure: departure, arrival: arrival,
                    interveningObservationCount: interveningObservationCount, source: source, paths: selected,
                    failure: nil, references: references)
    }
}
