import Foundation
import JourneyCore

/// 도로 후보 (`RoadFileMapSelection`, `RememberedRoadMaps`, `RoadFileEvidenceView`): the road files the owner kept in the
/// library, the choice of file and mode remembered for a trip, and the legs each choice draws, with the location records
/// the line was worked out from. Nothing is written to a route: a candidate is shown, never taken in.
struct RoadDatasetValue: Encodable, Sendable {
    let id: UUID, title: String, digest: String, origin: String, attribution: String, nodeCount: Int, wayCount: Int, warnings: [String]
}
struct RoadChoiceValue: Codable, Hashable, Sendable { let dataset: UUID; let digest: String; let mode: String }
struct RoadChoicesParams: Decodable { let tripID: UUID }
struct RoadSetChoicesParams: Decodable { let tripID: UUID; let choices: [RoadChoiceValue] }
struct RoadLegsParams: Decodable { let tripID: UUID; var day: String? = nil; var through: Date? = nil }
struct RoadAnchorValue: Encodable, Sendable {
    let id: UUID, time: Date, localTime: String, meters: Double, vertex: Int?, photoID: UUID?
}
struct RoadLegValue: Encodable, Sendable {
    let id: String, source: String, mode: String, partial: Bool, meters: Double, start: Date, end: Date
    let geometry: [[Double]], anchors: [RoadAnchorValue]
}
struct RoadLegsResult: Encodable, Sendable {
    let legs: [RoadLegValue]
    /// "도로 후보 …" label of the modes shown, the sources joined, and what could not be restored.
    let modeLabel: String, source: String, notice: String?
}

extension TrailbackService {
    func roadDatasets() async throws -> [RoadDatasetValue] {
        try await openSession().networkDatasets().map {
            RoadDatasetValue(id: $0.id, title: $0.title, digest: $0.contentDigest, origin: $0.origin.rawValue, attribution: $0.attribution,
                             nodeCount: $0.nodeCount, wayCount: $0.wayCount, warnings: $0.warnings)
        }
    }

    private func roadChoicesKey(_ tripID: UUID) async throws -> String {
        "Journey.recall.retainedRoadChoices.v1." + (try await openSession().manifest.id.uuidString) + "." + tripID.uuidString
    }
    func roadChoices(_ tripID: UUID) async throws -> [RoadChoiceValue] {
        guard let data = UserDefaults.standard.data(forKey: try await roadChoicesKey(tripID)) else { return [] }
        return (try? JSONDecoder().decode([RoadChoiceValue].self, from: data)) ?? []
    }
    func setRoadChoices(_ input: RoadSetChoicesParams) async throws -> [RoadChoiceValue] {
        for choice in input.choices where RoadMode(rawValue: choice.mode) == nil { throw ServiceError.invalidParams("Unknown road mode \(choice.mode)") }
        var seen = Set<RoadChoiceValue>()
        let unique = input.choices.filter { seen.insert($0).inserted }
        let key = try await roadChoicesKey(input.tripID)
        if unique.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(unique) { UserDefaults.standard.set(data, forKey: key) }
        return unique
    }

    /// The legs of every remembered choice, as the map draws them (`RememberedRoadMaps.restore`), cut to `day` and to
    /// `through` (playback) the way `RoadFileMapSelection.Leg.visible` does.
    func roadLegs(_ input: RoadLegsParams) async throws -> RoadLegsResult {
        let session = try openSession()
        let trip = try await loadTrip(input.tripID, reloading: false)
        guard let analysis = trip.workspace.analysis else { return RoadLegsResult(legs: [], modeLabel: "", source: "", notice: nil) }
        let picks = try await roadChoices(input.tripID)
        guard !picks.isEmpty else { return RoadLegsResult(legs: [], modeLabel: "", source: "", notice: nil) }
        let catalog = try await session.networkDatasets()
        let available = picks.filter { pick in catalog.contains { $0.id == pick.dataset && $0.contentDigest == pick.digest } }
        guard !available.isEmpty else {
            return RoadLegsResult(legs: [], modeLabel: "", source: "",
                                  notice: String(localized: "기억한 지도·수단 \(String(describing: picks.count))개에 맞는 자료가 보관함에 없습니다."))
        }
        let reader = try await session.roadComparisonReader()
        let context = try await reader.prepare(tripID: input.tripID)
        var legs: [Leg] = [], restored = 0
        for pick in available {
            guard let mode = RoadMode(rawValue: pick.mode) else { continue }
            do {
                let preview = try await reader.compare(.retained(pick.dataset), context: context, analysisID: analysis.id, mode: mode)
                guard preview.sourceDigest == pick.digest else { continue }
                let found = Self.legs(of: preview, movements: analysis.movements, mode: mode)
                if !found.isEmpty { restored += 1; legs += found }
            } catch is CancellationError { throw CancellationError() }
            catch { continue }   // Other sources may still be usable. Verify the whole context before publishing.
        }
        try await reader.verify(context)
        var seen = Set<String>()
        legs = legs.filter { seen.insert($0.id).inserted }.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        let scope = RecallMapDayScope(days: trip.days, included: input.day.map { [$0] })
        let shown = input.day == nil && input.through == nil ? legs : legs.flatMap { $0.visible(in: scope, through: input.through) }
        let home = trip.workspace.revision.trip.timeZoneID
        func zone(_ date: Date) -> String { trip.days.first { $0.interval.contains(date) }?.timeZoneID(fallback: home) ?? home }
        let values = shown.map { leg in
            RoadLegValue(id: leg.id, source: leg.source, mode: leg.mode.rawValue, partial: leg.partial, meters: leg.meters, start: leg.start, end: leg.end,
                         geometry: leg.geometry.map { [$0.latitude, $0.longitude] },
                         anchors: leg.anchors.map { RoadAnchorValue(id: $0.id, time: $0.point.timestamp,
                             localTime: RecallWords.time($0.point.timestamp, zoneID: zone($0.point.timestamp), showsSeconds: true),
                             meters: $0.meters, vertex: $0.vertex, photoID: $0.point.recallPhotoID) })
        }
        let unavailable = picks.count - restored
        return RoadLegsResult(
            legs: values,
            modeLabel: RoadMode.allCases.filter { mode in shown.contains { $0.mode == mode } }.map { Self.modeWord($0) }.joined(separator: "·"),
            source: Set(shown.map(\.source)).sorted().joined(separator: ", "),
            notice: unavailable > 0 ? String(localized: "기억한 지도·수단 중 \(String(describing: unavailable))개에서 현재 표시할 경로가 없습니다.") : nil)
    }

    static func modeWord(_ mode: RoadMode) -> String {
        switch mode { case .walking: String(localized: "걷기"); case .cycling: String(localized: "자전거"); case .driving: String(localized: "차량") }
    }

    struct Leg {
        let id, source: String
        let start, end: Date
        let mode: RoadMode
        let partial: Bool
        let meters: Double
        let geometry: [GeoCoordinate]
        let anchors: [RoadPortionAttachment]

        /// Never place an entire overnight route on one of its days or draw beyond playback. Only the recorded waypoint
        /// matches can cut a line (`RoadFileMapSelection.Leg.visible`).
        func visible(in scope: RecallMapDayScope, through cursor: Date?) -> [Leg] {
            func covers(_ a: Date, _ b: Date) -> Bool { scope.covers(start: a, end: b) && (cursor.map { b <= $0 } ?? true) }
            if covers(start, end) { return [self] }
            guard anchors.count >= 2, scope.overlaps(start: start, end: end), cursor.map({ $0 > start }) ?? true else { return [] }
            var ranges: [ClosedRange<Int>] = []
            for i in 1..<anchors.count {
                let a = anchors[i - 1], b = anchors[i]
                guard a.point.timestamp < b.point.timestamp, covers(a.point.timestamp, b.point.timestamp),
                      let lo = a.vertex, let hi = b.vertex, lo < hi, geometry.indices.contains(lo), geometry.indices.contains(hi) else { continue }
                if let last = ranges.last, last.upperBound == i - 1 { ranges[ranges.count - 1] = last.lowerBound...i }
                else { ranges.append((i - 1)...i) }
            }
            return ranges.compactMap { range in
                let proof = Array(anchors[range])
                guard let first = proof.first, let last = proof.last, let lo = first.vertex, let hi = last.vertex else { return nil }
                let path = Array(geometry[lo...hi])
                return Leg(id: id + ":" + first.id.uuidString + ":" + last.id.uuidString, source: source, start: first.point.timestamp,
                           end: last.point.timestamp, mode: mode, partial: true,
                           meters: zip(path, path.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) }, geometry: path, anchors: proof)
            }
        }
    }

    /// One leg for each movement with a whole candidate, else one for each portion the times support (`RoadFileMapSelection.init(preview:)`).
    static func legs(of preview: RecallRoadSourcePreview, movements: [MovementCandidate], mode: RoadMode) -> [Leg] {
        movements.sorted { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }.flatMap { movement -> [Leg] in
            func leg(_ id: String, _ start: Date, _ end: Date, _ path: [GeoCoordinate], _ meters: Double, partial: Bool, portion: UUID? = nil) -> Leg {
                Leg(id: preview.sourceDigest + ":" + mode.rawValue + ":" + id, source: preview.sourceName, start: start, end: end, mode: mode,
                    partial: partial, meters: meters, geometry: path, anchors: preview.attachments(movement: movement.id, mode: mode, portion: portion))
            }
            if case let .candidate(meters, _) = preview.modeResults[movement.id]?[mode],
               let path = preview.candidateGeometry[movement.id]?[mode], path.count >= 2 {
                return [leg(movement.id.uuidString, movement.start, movement.end, path, meters, partial: false)]
            }
            return (preview.timeSupportedPortions[movement.id]?[mode] ?? []).map { part in
                leg(movement.id.uuidString + part.firstPointID.uuidString, part.start, part.end, part.geometry, part.meters, partial: true, portion: part.firstPointID)
            }
        }
    }
}
