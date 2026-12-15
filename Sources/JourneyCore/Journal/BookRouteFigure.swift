import Foundation

/// The lines of a book chapter's route figure, drawn by the app map's own rules and in its three
/// line styles: a solid line for what was recorded or the owner confirmed (a route saved to the
/// day), short dashes for an automatic inference (photo order, a flight as an arc), and a faint
/// dotted line where the way is unknown.
enum BookRouteFigure {
    enum Stroke: Equatable {
        case confirmed, inferred, unknown
        /// The app map's three styles, scaled for the printed figure: solid, short dashes, dots.
        var dash: [CGFloat] {
            switch self {
            case .confirmed: []
            case .inferred: [4, 4]
            case .unknown: [1, 6]
            }
        }
        var gray: CGFloat { self == .unknown ? 0.6 : 0.25 }
        var width: CGFloat { self == .unknown ? 1 : self == .confirmed ? 1.7 : 1.5 }
    }
    struct Line: Equatable { let stroke: Stroke; let points: [GeoCoordinate] }

    static let osmCredit = "© OpenStreetMap contributors, ODbL"

    static func needsOSMCredit(_ attributions: [String]) -> Bool {
        attributions.contains { $0.localizedCaseInsensitiveContains("OpenStreetMap") }
    }

    /// What the location records show for one day, read once when the book is prepared: the
    /// recorded track as the app's map draws it, the raw records that may shape the line between two
    /// photos, and the flights the owner saved.
    struct Recorded: Sendable {
        struct Trace: Sendable { let start: Date, end: Date; let geometry: [GeoCoordinate] }
        /// A line the trip map keeps for the day besides the recorded track: a route matched to
        /// roads or a railway on this Mac (an inference) or one the owner reviewed (confirmed).
        struct Stored: Sendable {
            let start: Date, end: Date
            let parts: [[GeoCoordinate]]
            let confirmed: Bool
            let attribution: String
            /// A leg of an owner-drawn route that no road joined: one faint unknown connection.
            var unknown = false
            /// A train ride's line and stations, or a bus ride's line, as the trip's itinerary names it.
            var title: String? = nil
            /// A line the trip map keeps, as the figure draws it: reviewed lines confirmed, a drawn
            /// route's unjoined leg unknown, anything else inferred.
            static func layer(_ layer: RecallMapLayer) -> Stored {
                Stored(start: layer.start, end: layer.end, parts: layer.mapLineParts,
                    confirmed: layer.kind == .reviewedHypothesis && !layer.isUnconfirmedLink, attribution: layer.attribution,
                    unknown: layer.isUnconfirmedLink)
            }
        }
        var traces: [Trace] = []
        var stored: [Stored] = []
        var samples: [RecallConnectorBuilder.TrackSample] = []
        var flights: [DateInterval] = []
        /// Hops the owner saved as a train or ferry ride; without a line of that mode they stay unknown.
        var unconfirmed: [DateInterval] = []
        /// Hops the owner saved as a walk, drive, cycle or 기타 move; without a line of their own they are
        /// drawn straight, as on the trip map.
        var ground: [DateInterval] = []
        /// False on a trip the owner says had no flight.
        var infersFlights = true
        /// The trip's airports, so a short flight and a flight's ground leg are drawn as on the trip map.
        var airports: FlightAirports? = nil
        /// Photos the trip map stands on the road it draws instead of where they were recorded, by
        /// photo: the book's dots stand where the app's map shows them.
        var adjustments: [UUID: RoadPositionAdjustment] = [:]
    }

    /// The routes a day's figure draws: the ones linked to its record, or every route of the day
    /// when the record links none explicitly (a book draft or an older record), as the journal does.
    static func routes(of revision: JournalRevision) -> [JournalRouteSource] {
        let all = revision.sources.routes ?? []
        guard let linked = revision.routeIDs.map(Set.init) else { return all }
        return all.filter { linked.contains($0.id) }
    }

    /// `routes` are the routes saved to the day, `photos` the day's photos and `recorded` its
    /// location records. The recorded track and the saved routes are drawn as confirmed; the time
    /// they do not cover is joined the way the app's map joins it, with no review: photos (and the
    /// records between them) in time order as an inference, a jump no ground transport could make
    /// or a saved flight as an arc, anything else as an unknown connection, and a short join where a
    /// drawn line starts or ends away from the photo taken there.
    static func lines(routes: [JournalRouteSource], photos: [TripPhotoMoment], recorded: Recorded = .init()) -> [Line] {
        var covers: [RecallConnectorBuilder.Cover] = []
        var drawn: [Line] = []
        for trace in recorded.traces where trace.geometry.count > 1 {
            drawn.append(Line(stroke: .confirmed, points: thinned(trace.geometry)))
            covers.append(.init(start: trace.start, end: max(trace.start, trace.end), first: trace.geometry[0], last: trace.geometry[trace.geometry.count - 1]))
        }
        let traced = covers.count
        for route in routes {
            // The parts of a route the owner drew follow one another over the route's one span: they stand
            // for it together, joined to the photos only where the whole route starts and ends.
            var whole: (first: GeoCoordinate, last: GeoCoordinate)?
            for part in route.parts {
                guard let line = line(part) else { continue }
                drawn.append(line)
                if route.ownerRouteID != nil, part.interval == nil {
                    whole = (whole?.first ?? line.points[0], line.points[line.points.count - 1]); continue
                }
                let start = part.interval?.start ?? route.start, end = part.interval?.end ?? route.end
                covers.append(.init(start: start, end: max(start, end), first: line.points[0], last: line.points[line.points.count - 1]))
            }
            if let whole { covers.append(.init(start: route.start, end: max(route.start, route.end), first: whole.first, last: whole.last)) }
        }
        // The trip map's own stored lines, unless a route saved to the day already draws that time.
        let saved = covers.count
        for line in recorded.stored where line.end >= line.start {
            let parts = line.parts.filter { $0.count > 1 }
            guard let first = parts.first?.first, let last = parts.last?.last,
                  !covers[traced..<saved].contains(where: { $0.start < line.end && $0.end > line.start }) else { continue }
            drawn += parts.map { part in
                line.unknown ? Line(stroke: .unknown, points: [part[0], part[part.count - 1]])
                    : Line(stroke: line.confirmed ? .confirmed : .inferred, points: thinned(part))
            }
            // Lines kept for one and the same span (the legs of a drawn route) stand for it together.
            if covers.count > saved, let previous = covers.last, previous.start == line.start, previous.end == line.end {
                covers[covers.count - 1] = .init(start: line.start, end: line.end, first: previous.first, last: last)
            } else {
                covers.append(.init(start: line.start, end: line.end, first: first, last: last))
            }
        }
        let located = photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland else { return nil }
            return .init(time: time, coordinate: coordinate, pinned: photo.locationBasis == .humanAnchor)
        }
        let points = located + RecallConnectorBuilder.trackWaypoints(photos: located, track: recorded.samples)
        let connectors = RecallConnectorBuilder.connectors(points: points, flights: recorded.flights, unconfirmed: recorded.unconfirmed, ground: recorded.ground, covers: covers, infersFlights: recorded.infersFlights, airports: recorded.airports,
            // Each day's map is already made beside the others' (`BookSnapshot.plans`): its lines are drawn in turn.
            width: 1).flatMap { connector -> [Line] in
            switch connector.kind {
            case .photoOrder: return connector.parts.filter { $0.count > 1 }.map { Line(stroke: .inferred, points: thinned($0)) }
            case .unknown: return connector.parts.filter { $0.count > 1 }.map { Line(stroke: .unknown, points: $0) }
            case .flight:
                guard connector.waypoints.count == 2, let first = connector.waypoints.first, let last = connector.waypoints.last else {
                    return connector.parts.filter { $0.count > 1 }.map { Line(stroke: .inferred, points: thinned($0)) }
                }
                return [Line(stroke: .inferred, points: arc(from: first.coordinate, to: last.coordinate))]
            }
        }
        return drawn + connectors
    }

    /// A dense recorded line keeps its shape on a 200 pt figure with far fewer points; the first and
    /// last stay, so it still meets the photos and lines around it.
    static func thinned(_ points: [GeoCoordinate], limit: Int = 1500) -> [GeoCoordinate] {
        guard points.count > limit, limit >= 2 else { return points }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<limit).map { points[Int((Double($0) * step).rounded())] }
    }

    /// A part of a route saved to the day. The owner chose it, so it is drawn as confirmed, except
    /// a part whose way stayed unknown: that is one straight unknown connection.
    private static func line(_ part: JournalRoutePart) -> Line? {
        guard let geometry = part.geometry, geometry.count > 1, let first = geometry.first, let last = geometry.last else { return nil }
        switch part.state {
        case .unknown: return Line(stroke: .unknown, points: [first, last])
        case .observed, .inferred:
            return Line(stroke: .confirmed, points: part.mode == "flight" && geometry.count == 2 ? arc(from: first, to: last) : geometry)
        }
    }

    /// A flight's line between two points, so it never reads as a road: the great circle the trip map
    /// draws where it bends visibly, and otherwise a shallow arc. Either way it bends toward the nearer
    /// pole, the way an airliner flies, whichever way the flight goes. Longitude takes the short way round.
    static func arc(from start: GeoCoordinate, to end: GeoCoordinate, samples: Int = 24) -> [GeoCoordinate] {
        let circle = RecallConnectorBuilder.path(start, end)
        if circle.count > 2, abs(circle[circle.count / 2].latitude - (start.latitude + end.latitude) / 2) >= 1 { return circle }
        var dx = end.longitude - start.longitude
        if dx > 180 { dx -= 360 } else if dx < -180 { dx += 360 }
        let dy = end.latitude - start.latitude
        // The side square to the travel whose northward part points to the nearer pole.
        let poleward = (start.latitude + end.latitude) >= 0 ? 1.0 : -1.0
        let side = dx * poleward >= 0 ? 1.0 : -1.0
        let controlX = dx / 2 - side * dy * 0.18, controlY = dy / 2 + side * dx * 0.18
        return (0...samples).compactMap { step in
            let t = Double(step) / Double(samples)
            let x = 2 * (1 - t) * t * controlX + t * t * dx, y = 2 * (1 - t) * t * controlY + t * t * dy
            var longitude = start.longitude + x
            if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
            return try? GeoCoordinate(latitude: min(90, max(-90, start.latitude + y)), longitude: longitude)
        }
    }
}
