import Foundation

/// Bounded ordered association with published shape vertices. No schedule,
/// boarding, inter-leg connector or train position is synthesized.
enum TransitShapeObservationMatch {
    static func fits(points: [TrackObservation], option: TransitRouteOption, radius: Double, tolerance: Double) throws -> Bool {
        guard !option.legs.isEmpty, option.legs.count <= 8,
              option.legs.allSatisfy({ ($0.geometry?.count ?? 0) >= 2 }), points.count <= 2000 else { return false }
        var positions: [[Int: [Double]]] = []
        for leg in option.legs {
            try Task.checkCancellation()
            guard let geometry = leg.geometry, geometry.count <= 100_000 else { return false }
            let indices = points.indices.filter { points[$0].timestamp >= leg.departure.addingTimeInterval(-tolerance) &&
                points[$0].timestamp <= leg.arrival.addingTimeInterval(tolerance) }
            if indices.isEmpty { positions.append([:]); continue }
            let graph = RoadNetwork(nodes: Dictionary(uniqueKeysWithValues: geometry.enumerated().map {
                (Int64($0.offset + 1), NetworkNode(id: Int64($0.offset + 1), coordinate: $0.element, tags: [:]))
            }), ways: [.init(id: 1, nodeIDs: geometry.indices.map { Int64($0 + 1) }, tags: ["highway": "service", "oneway": "yes"])],
                restrictions: [], warnings: [])
            let snapped = try NetworkSnapper.attach(indices.map { points[$0].coordinate }, to: graph, mode: .driving,
                maximumDistance: radius, candidatesPerPoint: 3)
            positions.append(Dictionary(uniqueKeysWithValues: zip(indices, snapped.snaps).map { index, choices in
                (index, choices.map { Double($0.edgeIndex) + $0.fraction })
            }))
        }
        var previousLeg = 0, previousProgress = -Double.infinity
        for index in points.indices {
            var found = false
            for leg in previousLeg..<positions.count {
                let choices = (positions[leg][index] ?? []).filter { leg != previousLeg || $0 >= previousProgress - 1e-9 }
                if let earliest = choices.min() {
                    previousLeg = leg; previousProgress = earliest; found = true; break
                }
            }
            if !found { return false }
        }
        return true
    }
}
