import Foundation

/// Endpoint/time evidence can suggest air travel, but cannot identify an aircraft,
/// actual flight path, exact departure/arrival or boarding.
public struct RecallAirLegCandidate: Identifiable, Sendable {
    public let id: String
    public let start: Date
    public let end: Date
    public let from: AirportPlace
    public let to: AirportPlace
    public let observationIDs: [UUID]
    public let airportSourceDigest: String
    public let minimumDisplacementMeters: Double
    public let assumptions: [String]
    public internal(set) var conflictingSamples: [RecallAirClockConflict] = []

    /// Navigation aid only. Require directional endpoints and a document
    /// interval inside the observation window; ambiguity stays for review.
    public func matchingEvidence(in evidence: [FlightEvidence], tripID: UUID) -> [FlightEvidence] {
        guard conflictingSamples.isEmpty else { return [] }
        return evidence.filter { item in
            let flight = item.annotation
            return item.tripID == tripID && flight.departure >= start && flight.arrival <= end &&
                flight.departure < flight.arrival && GeoMath.distance(flight.from, from.coordinate) <= 5_000 &&
                GeoMath.distance(flight.to, to.coordinate) <= 5_000
        }
    }

    public static func candidates(workspace: TripWorkspace, catalog: AirportCatalog,
        reviews: [TripReviewRevision] = [], partitions: [RecallRoutePartitionRevision] = []) throws -> [Self] {
        try scan(workspace: workspace, catalog: catalog, reviews: reviews, partitions: partitions).legs
    }

    public static func scan(workspace: TripWorkspace, catalog: AirportCatalog,
        reviews: [TripReviewRevision] = [], partitions: [RecallRoutePartitionRevision] = [],
        excludingChangedPhotos: Set<UUID> = []) throws -> (legs: [Self], clockComparisons: [AirportPhotoClockComparison]) {
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis else { return ([], []) }
        var groups = AirportPhotoClockComparison.Builder(members: Set(workspace.revision.trip.photoIDs).subtracting(excludingChangedPhotos))
        let eligible = workspace.observations.filter {
            $0.origin != .timelineDerived && ($0.accuracyMeters ?? 0) <= 200 &&
                $0.timestamp >= workspace.revision.trip.start && $0.timestamp <= workspace.revision.trip.end
        }.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        guard eligible.count <= 100_000 else { throw LibraryError.temporal(String(localized: "항공 이동 후보는100,000개 이하의 위치에서 확인하세요.")) }
        let inputs = Dictionary(reviews.filter { $0.analysisID == analysis.id }.map { ($0.candidateID, $0) },
                                uniquingKeysWith: { _, latest in latest })
        let conflictingMovements = analysis.movements.filter { movement in
            guard let review = inputs[movement.id] else { return false }
            return review.decision == .dismissed || (review.decision == .accepted && ![.unknown, .flight].contains(review.mode))
                || RecallOtherMode.isOther(review)
        }
        let conflictingStages = partitions.filter { $0.analysisID == analysis.id }.flatMap(\.stages)
            .filter { ![.unknown, .flight].contains($0.stage.mode) }.map { Set($0.stage.observationIDs) }

        var result: [Self] = []
        let airports = catalog.flightAirports
        // The airports near each position stand alone: looked up in runs side by side, joined in order.
        // A changed photo's position is never looked up, and a failed lookup is thrown where the loop meets it.
        let run = max(256, eligible.count / (RoutingTuning.workers * 4) + 1)
        let nearAll: [Result<[AirportCatalog.Nearby], any Error>] = try ParallelWork.orderedMap(
            Array(stride(from: 0, to: eligible.count, by: run))) { first in
            eligible[first..<min(first + run, eligible.count)].map { point in
                if let photoID = point.recallPhotoID, excludingChangedPhotos.contains(photoID) { return .success([]) }
                return Result { try catalog.nearby(point.coordinate) }
            }
        }.flatMap { $0 }
        var last: (index: Int, airport: AirportPlace)?
        for (index, after) in eligible.enumerated() {
            try Task.checkCancellation()
            // An invalidated photo is a break in the sequence, not a waypoint and
            // not permission to bridge over it to the next airport.
            if let photoID = after.recallPhotoID, excludingChangedPhotos.contains(photoID) {
                groups.interrupt(); last = nil; continue
            }
            let near = try nearAll[index].get()
            guard !near.isEmpty else { continue }
            guard let first = AirportCatalog.unambiguous(near) else {
                groups.interrupt()
                last = nil // Never skip a possible transfer at an ambiguous airport.
                continue
            }
            groups.append(after, airport: first.airport)
            let prior = last
            last = (index, first.airport)
            guard let prior, prior.airport.id != first.airport.id else { continue }
            let before = eligible[prior.index]
            let elapsed = after.timestamp.timeIntervalSince(before.timestamp)
            let distance = GeoMath.distance(before.coordinate, after.coordinate)
            guard elapsed >= 20 * 60, elapsed <= 36 * 3600, distance / elapsed <= 400 else { continue }
            // A long hop at an aircraft's pace, or a short one the map draws as a flight between two airports
            // (`TaxiHops.isAirportFlight`), named by the airports that rule finds at its ends.
            var ends = (from: prior.airport, to: first.airport)
            if distance < 300_000 || distance / elapsed < 70 {
                guard TaxiHops.isAirportFlight(from: .init(time: before.timestamp, coordinate: before.coordinate),
                                               to: .init(time: after.timestamp, coordinate: after.coordinate), airports: airports),
                      let from = airports.at(before.coordinate), let to = airports.at(after.coordinate) else { continue }
                ends = (from, to)
            }
            let window = eligible[prior.index...index]
            let spansSamples = window.count > 2
            let conflicts: [RecallAirClockConflict]
            if spansSamples {
                guard let compared = intermediateTravel(window, direct: distance) else { continue }
                conflicts = compared
            } else { conflicts = [] }
            let ids = Set(window.map(\.id))
            guard !conflictingMovements.contains(where: {
                $0.start < after.timestamp && before.timestamp < $0.end && !ids.isDisjoint(with: $0.pointIDs)
            }), !conflictingStages.contains(where: { ids.intersection($0).count >= 2 }) else { continue }
            let identity = "air-leg-\(spansSamples ? "window-v2" : "v1"):\(workspace.revision.id):\(analysis.id):\(before.id):\(after.id):\(catalog.sourceDigest)"
            var reasons = [String(localized: "공항 근처 두 위치와 시각으로 찾은 항공 이동 후보입니다. 탑승·항공편·이착륙 시각은 미확인입니다."),
                String(localized: "사진·위치 기록 사이 시간은 비행 시간과 같지 않습니다. 공항 체류·접근 시간도 포함될 수 있습니다."),
                String(localized: "공항 이름과 위치는 현재 OurAirports 공개 자료입니다. 당시 운항 상태를 증명하지 않습니다.")]
            if spansSamples {
                reasons.insert(String(localized: "두 공항 사이의 위치 기록 \(String(describing: window.count - 2))개와 이동 속도를 함께 비교했습니다. 이 지점들을 실제 항적으로 잇지 않습니다."), at: 1)
            }
            var candidate = Self(id: FileDigest.sha256(Data(identity.utf8)), start: before.timestamp, end: after.timestamp,
                from: ends.from, to: ends.to, observationIDs: window.map(\.id),
                airportSourceDigest: catalog.sourceDigest, minimumDisplacementMeters: distance, assumptions: reasons)
            candidate.conflictingSamples = conflicts
            result.append(candidate)
            guard result.count <= 100 else { throw LibraryError.temporal(String(localized: "항공 이동 후보가 많습니다. 여행 기간이나 위치 충돌을 확인하세요.")) }
        }
        return (result, groups.finish())
    }

    /// Compare sparse observations to flag a possible flight, never to produce geometry.
    /// A fast contiguous displacement is required; short GPS jitter or an airport pair alone is not enough.
    private static func intermediateTravel(_ points: ArraySlice<TrackObservation>, direct: Double) -> [RecallAirClockConflict]? {
        var chain = 0.0, fastMetres = 0.0, fastSpans = 0
        var conflicts = [RecallAirClockConflict]()
        var anchor = points[points.startIndex]
        for i in points.indices.dropFirst() {
            let a = points[i - 1], b = points[i]
            let seconds = b.timestamp.timeIntervalSince(a.timestamp)
            let metres = GeoMath.distance(a.coordinate, b.coordinate)
            chain += metres
            if seconds > 45 * 60 && metres < 3_000 { return nil }
            if metres > max(2_000, seconds * 420 + 1_000) {
                // Never use an impossible jump to meet the aviation speed or distance threshold.
                guard conflicts.count < 2, a.origin.isPhotoEvidence, b.origin.isPhotoEvidence else { return nil }
                conflicts.append(.init(earlier: a, later: b,
                    preceding: Array(points[max(points.startIndex, i - 4)..<(i - 1)]),
                    following: Array(points[(i + 1)..<min(points.endIndex, i + 4)])))
                anchor = b
                continue
            }
            let duration = b.timestamp.timeIntervalSince(anchor.timestamp)
            if duration >= 120 {
                let displacement = GeoMath.distance(anchor.coordinate, b.coordinate)
                if displacement >= 30_000 && displacement / duration >= 120 {
                    fastMetres += displacement; fastSpans += 1
                }
                if displacement >= 30_000 || duration >= 600 { anchor = b }
            }
        }
        guard chain <= direct * 1.35, fastSpans > 0 else { return nil }
        // Surface conflicting photo clocks/GPS only if independent continuous spans still
        // explain most of the trip. This is an invitation to review, never a timed flight match.
        if !conflicts.isEmpty && (fastSpans < 2 || fastMetres < direct * 0.60) { return nil }
        return conflicts
    }
}
