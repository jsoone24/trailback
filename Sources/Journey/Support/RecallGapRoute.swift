import Foundation
import JourneyCore

/// 경로 in a gap of the day's itinerary: a route the owner draws by hand from the photo before the gap to
/// the one after it. A drawing always runs between two photos of one day that the map shows, so the
/// button stands only where both are there.
enum RecallGapRoute {
    /// One of the day's photos in the order the itinerary shows them, with the row it is in. `usable`: a
    /// route can start or end at it. It has a time inside the day and a place the map shows, and it is not
    /// set aside as impossible.
    struct Photo: Equatable {
        let id: UUID
        let time: Date
        let usable: Bool
        var row = 0
    }
    /// The two photos a gap's route runs between, the time between them and the rows they are in.
    struct Ends: Equatable {
        let start: UUID
        let end: UUID
        let span: DateInterval
        var rows: ClosedRange<Int> = 0...0
    }

    /// The ends of every gap of a day, worked out once for all of them, so no gap searches the trip.
    struct Table {
        private let photos: [Photo]
        private let position: [UUID: Int]
        /// For each place `i` in the day (before photo `i`), the last usable photo before it.
        private let previous: [Int?]
        /// For each photo `i`, the first usable photo from it on.
        private let next: [Int?]

        init(_ photos: [Photo] = []) {
            self.photos = photos
            position = Dictionary(photos.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
            var previous: [Int?] = [nil], last: Int?
            for (index, photo) in photos.enumerated() {
                if photo.usable { last = index }
                previous.append(last)
            }
            var next = [Int?](repeating: nil, count: photos.count + 1), first: Int?
            for index in photos.indices.reversed() {
                if photos[index].usable { first = index }
                next[index] = first
            }
            self.previous = previous
            self.next = next
        }

        /// The gap in front of photo `anchor`: the last usable photo before it and the first usable one
        /// from it on. The start is never a later photo, as a move's start can be (`ArchiveStore.hopEnds`):
        /// a route drawn here starts where the owner was before the gap. Nil at the day's end (no
        /// anchor), where no usable photo stands on one side, or where both were taken in the same second.
        func ends(before anchor: UUID?) -> Ends? {
            guard let anchor, let at = position[anchor], let before = previous[at], let after = next[at] else { return nil }
            let start = photos[before], end = photos[after]
            guard start.time < end.time else { return nil }
            return Ends(start: start.id, end: end.id, span: DateInterval(start: start.time, end: end.time), rows: start.row...end.row)
        }
    }

    /// The line a gap's 경로 opens in place of a new drawing, by where the day's lines stand (`before`, by the
    /// row each stands in front of): the first standing in front of a row after the one the route starts in,
    /// up to the one it ends in, so the route would run along it; else `inside`, the move whose block the gap
    /// is in. A line that only reaches into the gap's time, standing in front of an earlier row, is not it.
    static func line<Line>(before: [Int: [Line]], ends: Ends, inside: Line?) -> Line? {
        let rows = ends.rows.lowerBound + 1..<ends.rows.upperBound + 1
        return rows.lazy.compactMap { before[$0]?.first }.first ?? inside
    }

    /// What a gap's 경로 does, by the line it finds (`line`).
    enum Action: Equatable {
        /// Opens the route the owner drew there again.
        case editDrawn
        /// Draws over the whole time of a ride or a run the owner joined.
        case drawRun
        /// Draws the line's own move.
        case drawMove
        /// Draws a new route from the photo before the gap to the one after it.
        case drawFree
    }
    /// The line a gap's 경로 found, as the action reads it.
    enum Found: Equatable {
        /// A route the owner drew where the app found no move.
        case drawn
        /// A line standing for several moves: on the ground, or flights (`RecallMoveRun.isGround`).
        case run(ground: Bool)
        /// A line of one move, which a drawing can stand over when `stageable`.
        case move(stageable: Bool)
    }
    /// The action of 경로 in a gap by the line it found (nil: none). A line of flights draws nothing of its
    /// own (its row offers no 경로 그리기), so a gap on it offers no 경로 either: a route drawn there would stand
    /// over the flights.
    static func action(_ found: Found?) -> Action? {
        switch found {
        case .drawn?: .editDrawn
        case .run(ground: true)?: .drawRun
        case .run(ground: false)?: nil
        case .move(stageable: true)?: .drawMove
        case .move(stageable: false)?, nil: .drawFree
        }
    }
}

/// A route the owner drew, as the itinerary reads it: its time, the mode its legs agree on (unknown when
/// they do not, or for a leg no road joined), the least certain of its legs' lines and how far it runs.
/// Worked out once each time the map's lines change (`ArchiveStore.ownerRouteLines`), never per drawing.
struct RecallDrawnRoute: Equatable {
    let routeID: UUID
    let span: DateInterval
    let mode: TravelMode
    let look: RecallHopLook
    let meters: Double

    /// The routes the map's lines draw, one per route, earliest first, each over its legs' whole time.
    static func lines(_ layers: [RecallMapLayer]) -> [RecallDrawnRoute] {
        var legs: [UUID: [RecallMapLayer]] = [:]
        for layer in layers { if let id = layer.ownerRouteID { legs[id, default: []].append(layer) } }
        return legs.compactMap { id, legs -> RecallDrawnRoute? in
            guard let start = legs.map(\.start).min(), let end = legs.map(\.end).max() else { return nil }
            // As `ArchiveStore.drawnHop` reads a leg: one no road joined is unconfirmed and says no mode.
            let read = legs.map { leg -> (mode: TravelMode, look: RecallHopLook) in
                leg.isUnconfirmedLink ? (.unknown, .unknown) : (leg.travelMode ?? .unknown, leg.kind == .unreviewedHypothesis ? .inferred : .observed)
            }
            let mode = read.allSatisfy { $0.mode == read[0].mode } ? read[0].mode : .unknown
            let meters = legs.reduce(0.0) { total, leg in
                total + zip(leg.geometry, leg.geometry.dropFirst()).reduce(0.0) { $0 + GeoMath.distance($1.0, $1.1) }
            }
            return RecallDrawnRoute(routeID: id, span: DateInterval(start: start, end: max(start, end)), mode: mode,
                                    look: RecallItineraryLook.weakest(read.map(\.look)) ?? .unknown, meters: meters)
        }
        .sorted { ($0.span.start, $0.routeID.uuidString) < ($1.span.start, $1.routeID.uuidString) }
    }

    /// The routes that need a line of their own on a day: those in its time that stand for none of its
    /// hops. A hop's line speaks for a route drawn over it (`RecallOwnerRouteCoverage.covers`, as
    /// `ArchiveStore.ownerRoute(covering:)` reads it); a route drawn where the app found no move has no
    /// other line in the itinerary.
    static func unclaimed(_ routes: [RecallDrawnRoute], hops: [DateInterval], day: DateInterval) -> [RecallDrawnRoute] {
        routes.filter { route in
            route.span.start < day.end && route.span.end > day.start
                && !hops.contains { RecallOwnerRouteCoverage.covers(start: $0.start, end: $0.end, spans: [route.span]) }
        }
    }
}
