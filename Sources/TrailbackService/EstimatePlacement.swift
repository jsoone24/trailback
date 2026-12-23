import Foundation
import JourneyCore

/// Where the map stands a photo the app placed between two readings: on the line the map draws between them, else on the walking
/// path found between them (`RecallTripMapView.placedEstimates`). The readings a drawn road moved (`moved`) count where they stand.
/// The stretch of flight links (`standingEstimates`) is not worked out here.
enum EstimatePlacement {
    /// The lines a photo may stand on (`RecallTripMapView.estimateLines`): the map's routes not under a train ride, each cut
    /// into its drawn parts, and the train rides.
    static func lines(layers: [RecallMapLayer], rail: [RecallRailLine]) -> [RecallEstimateOnLine.Line] {
        let rail = rail.filter { $0.end > $0.start && $0.geometry.count >= 2 }
        let riding = rail.map { DateInterval(start: $0.start, end: $0.end) }
        return routeLines(layers, riding: riding) + rail.map { RecallEstimateOnLine.Line(start: $0.start, end: $0.end, geometry: $0.geometry) }
    }

    static func routeLines(_ layers: [RecallMapLayer], riding: [DateInterval], width: Int = RoutingTuning.workers, minimum: Int = 32) -> [RecallEstimateOnLine.Line] {
        let routes = RecallMapDayLayers.flatMapInRuns(layers, minimum: minimum, width: width) { layer -> [RecallMapLayer] in
            layer.kind != .sampleTrace && !layer.isUnreviewedFlightHop && layer.end > layer.start &&
                !(layer.kind == .unreviewedHypothesis && RecallMapDayLayers.coveredByRail(layer.start, layer.end, in: riding)) ? [layer] : []
        }
        let owned = Dictionary(grouping: routes.filter { $0.ownerRouteID != nil }) { $0.ownerRouteID! }
        return RecallMapDayLayers.flatMapInRuns(routes.filter { $0.ownerRouteID == nil }, minimum: minimum, width: width) {
                RecallEstimateOnLine.Line.parts($0.mapLineParts, start: $0.start, end: $0.end)
            }
            + RecallMapDayLayers.flatMapInRuns(Array(owned.values), minimum: 8, width: width) { legs -> [RecallEstimateOnLine.Line] in
                let ordered = RecallOwnerRouteCoverage.ownerLegsInOrder(legs)
                guard let first = ordered.first else { return [] }
                return RecallEstimateOnLine.Line.parts(ordered.flatMap(\.mapLineParts), start: first.start, end: ordered.map(\.end).max() ?? first.end)
            }
    }

    /// The estimates as the map stands them, for the photos the app placed between two readings.
    static func placed(session: LibrarySession, moments: [TripPhotoMoment], records: [UUID: PhotoMetadata], trusted: Set<UUID>, held: Set<UUID>,
                       modes: PhotoFixFusion.FlightModes, lines: [RecallEstimateOnLine.Line], water: [DateInterval], moved: [UUID: GeoCoordinate]) async -> [UUID: GeoCoordinate] {
        let placements = PhotoFixFusion.anchoredPlacements(moments, trusted: trusted, unreachable: held, modes: modes) { records[$0] }
        guard !placements.isEmpty else { return [:] }
        let pairs = RecallEstimateOnLine.walkPairs(placements, moved: moved, along: lines, water: water)
        var walks: [RecallEstimateOnLine.Line] = [], misfits: [RecallEstimateOnLine.WalkPair: [Bool]] = [:]
        if !pairs.isEmpty {
            // No area is fetched: a pair no stored area holds keeps its straight estimate.
            let wanted = Array(pairs.prefix(RecallEstimateOnLine.mostWalkPairs))
            var found: [RecallEstimateOnLine.WalkPair: RecallEstimateOnLine.WalkSearch] = [:]
            for start in stride(from: 0, to: wanted.count, by: 32) {
                guard let run = try? await session.estimateWalks(Array(wanted[start..<min(start + 32, wanted.count)])) else { break }
                found.merge(run) { _, new in new }
            }
            for pair in wanted {
                guard let search = found[pair] else { continue }
                if let path = search.path, let line = RecallEstimateOnLine.walkLine(pair, path: path) { walks.append(line) }
                else if let misfit = RecallEstimateOnLine.misfit(pair, search: search) { misfits[pair] = misfit }
            }
        }
        guard !moved.isEmpty || !lines.isEmpty || !walks.isEmpty || !misfits.isEmpty else { return [:] }
        return RecallEstimateOnLine.placing(placements, moved: moved, along: lines, walks: walks, misfits: misfits)
    }
}
