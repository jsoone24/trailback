import MapKit
import JourneyCore

/// A file trial has no authority to fill the gaps between observations.
/// Each eligible movement owns a separate polyline, even at adjacent times.
struct RoadFileMapSelection {
    struct Leg: Identifiable {
        let id, source: String
        let start, end: Date
        let mode: RoadMode
        let selection: RoadPortionSelection?
        let partial: Bool
        let meters: Double
        let geometry: [GeoCoordinate]
        let anchors: [RoadPortionAttachment]
        let points: [CLLocationCoordinate2D]

        // Never place an entire overnight route on one of its days or draw
        // beyond playback. Only the recorded waypoint matches can cut a line.
        func visible(in scope: RecallMapDayScope, through cursor: Date?) -> [Self] {
            func covers(_ a: Date, _ b: Date) -> Bool {
                scope.covers(start: a, end: b) && (cursor.map { b <= $0 } ?? true)
            }
            if covers(start, end) { return [self] }
            guard anchors.count >= 2, scope.overlaps(start: start, end: end),
                  cursor.map({ $0 > start }) ?? true else { return [] }
            var ranges: [ClosedRange<Int>] = []
            for i in 1..<anchors.count {
                let a = anchors[i-1], b = anchors[i]
                guard a.point.timestamp < b.point.timestamp, covers(a.point.timestamp, b.point.timestamp),
                      let lo = a.vertex, let hi = b.vertex, lo < hi,
                      geometry.indices.contains(lo), geometry.indices.contains(hi) else { continue }
                if let last = ranges.last, last.upperBound == i-1 {
                    ranges[ranges.count-1] = last.lowerBound...i
                } else { ranges.append((i-1)...i) }
            }
            return ranges.compactMap { range in
                let proof = Array(anchors[range])
                guard let first = proof.first, let last = proof.last, let lo = first.vertex, let hi = last.vertex else { return nil }
                let path = Array(geometry[lo...hi])
                let coords = path.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                return Self(id: id + ":" + first.id.uuidString + ":" + last.id.uuidString, source: source, start: first.point.timestamp,
                            end: last.point.timestamp, mode: mode, selection: nil, partial: true,
                            meters: zip(path, path.dropFirst()).reduce(0) { $0 + GeoMath.distance($1.0, $1.1) },
                            geometry: path, anchors: proof, points: coords)
            }
        }
    }
    let revision, analysis: UUID
    var retainedChoices: [RetainedRoadChoice] = []
    var file: URL?
    var day: TripRecallDay?
    var generation: UInt64?
    var modeLabel: String { Self.modeLabel(for: legs) }
    static func modeLabel(for legs: [Leg]) -> String {
        RoadMode.allCases.filter { mode in legs.contains { $0.mode == mode } }.map { JournalRouteText.mode($0.rawValue) }.joined(separator: "·")
    }
    let source: String
    let legs: [Leg]
    var geometry: [GeoCoordinate] { legs.flatMap(\.geometry) } // camera bounds only

    func visible(in days: RecallMapDayScope, through: Date?, changedPhotos: Set<UUID> = []) -> [Leg] {
        legs.flatMap { leg -> [Leg] in
            if !changedPhotos.isEmpty && leg.anchors.contains(where: { $0.point.recallPhotoID.map(changedPhotos.contains) == true }) { return [] }
            return leg.visible(in: days, through: through)
        }
    }

    init?(combining selections: [Self], generation: UInt64) {
        guard let first = selections.first, selections.allSatisfy({ $0.revision == first.revision && $0.analysis == first.analysis }) else { return nil }
        var seen = Set<String>()
        legs = selections.flatMap(\.legs).filter { seen.insert($0.id).inserted }.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        guard !legs.isEmpty else { return nil }
        var choices = Set<RetainedRoadChoice>()
        retainedChoices = selections.flatMap(\.retainedChoices).filter { choices.insert($0).inserted }
        revision = first.revision; analysis = first.analysis; self.generation = generation
        source = Set(legs.map(\.source)).sorted().joined(separator: ", ")
    }

    init?(preview: RecallRoadSourcePreview, movement: MovementCandidate, mode: RoadMode, revision: UUID) {
        self.init(preview: preview, movements: [movement], mode: mode, revision: revision)
    }

    init?(preview: RecallRoadSourcePreview, movements: [MovementCandidate], mode: RoadMode, revision: UUID) {
        self.init(preview: preview, movements: movements, modes: Dictionary(uniqueKeysWithValues: movements.map { ($0.id,mode) }), revision: revision)
    }

    init?(preview: RecallRoadSourcePreview, movements: [MovementCandidate], modes: [UUID: RoadMode], revision: UUID) {
        let legs: [Leg] = movements.sorted { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }.flatMap { movement -> [Leg] in
            guard let mode = modes[movement.id] else { return [] }
            func leg(_ id: String, _ start: Date, _ end: Date, _ path: [GeoCoordinate], _ meters: Double, partial: Bool, selection: RoadPortionSelection? = nil) -> Leg {
                let coords = path.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                return Leg(id: preview.sourceDigest + ":" + mode.rawValue + ":" + id, source: preview.sourceName, start: start, end: end, mode: mode, selection: selection, partial: partial, meters: meters, geometry: path,
                           anchors: preview.attachments(movement: movement.id, mode: mode, portion: selection?.portion.firstPointID),
                           points: coords)
            }
            if case let .candidate(meters, _) = preview.modeResults[movement.id]?[mode],
               let path = preview.candidateGeometry[movement.id]?[mode], path.count >= 2 {
                return [leg(movement.id.uuidString, movement.start, movement.end, path, meters, partial: false)]
            }
            return (preview.timeSupportedPortions[movement.id]?[mode] ?? []).map { part in
                leg(movement.id.uuidString + part.firstPointID.uuidString, part.start, part.end, part.geometry, part.meters, partial: true, selection: RoadPortionSelection(preview: preview, movementID: movement.id, mode: mode, firstPointID: part.firstPointID))
            }
        }
        guard !legs.isEmpty else { return nil }
        self.legs = legs; self.revision = revision; analysis = preview.analysisID
        source = preview.sourceName
    }
}
