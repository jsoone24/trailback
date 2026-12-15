import SwiftUI
import MapKit
import JourneyCore

/// A trip map's many lines (photo links, train rides, road-matched hops and stored routes) as one
/// piece of map content. SwiftUI evaluates a map's content again whenever something the map reads
/// changes (a settled camera, new photo marks or arrows, the pointer's run) and then compares and
/// hands MapKit every line in it; with hundreds of lines on the whole-trip map that held the main
/// thread for tens of milliseconds on every such change. Content equal to the last is not evaluated
/// again, so a change that leaves every line's points and style alone costs the lines nothing.
struct RecallMapLineContent: MapContent, Equatable {
    struct Line: Identifiable {
        let id: String
        /// The points as `RecallMapPresentation.mapLine` keeps them: an unchanged line hands over the
        /// same array, so comparing it is a pointer check.
        let points: [CLLocationCoordinate2D]
        let color: Color
        let style: StrokeStyle
        /// Drawn over a dark edge of its own dashes: the chosen day's lines on the satellite map.
        var cased = false
    }
    /// What a line stands for, which sets its look.
    enum Look: Equatable {
        case link(RecallConnector.Kind)
        case rail
        case roadMatched
        case route(RecallMapLayer.Kind)
    }
    struct Source {
        let id: String
        /// The line's parts as drawn: the whole line, or its runs near the screen at a deep zoom
        /// (`RecallMapPresentation.clippedLine`). Each part is its own overlay.
        let parts: [[CLLocationCoordinate2D]]
        let dayNumber: Int?
        let dayKey: String?
        let look: Look
        /// The time the line stands for; a line inside the stretch a route is being drawn over gives way to it.
        var span: DateInterval? = nil
    }
    let lines: [Line]

    /// The lines of a map, styled by what they stand for and their day. On the day map a stored route
    /// of another day is drawn faint; on either map the day chosen in the strip is drawn a little wider.
    /// Nothing about the camera or the chosen photo goes in, so neither changes the content.
    /// `dimming`: the stretch a route is being drawn over; the automatic lines within it give way to the
    /// drawing and are left out, so the draft is never mistaken for them (a faint unknown link of either
    /// would otherwise lie in the same grey dots). A line that runs on past the stretch is only dimmed:
    /// its travel outside the drawing stays on the map.
    /// `satellite`: the lines lie on a satellite photo, which takes the day colours' satellite tone, and
    /// the chosen day's lines (all but its unconfirmed ones) a dark edge beneath.
    /// `focus`: the time of a photo group opened up close; the lines of other times are drawn at half strength.
    init(_ sources: [Source], overview: Bool, shownDay: String, dimming: DateInterval? = nil, focus: DateInterval? = nil, satellite: Bool = false) {
        lines = sources.flatMap { source -> [Line] in
            if let dimming, let span = source.span,
               RecallOwnerRouteCoverage.inside(start: span.start, end: span.end, spans: [dimming]) { return [] }
            return source.parts.enumerated().map { index, points in
                var line = Self.line(source, id: index == 0 ? source.id : "\(source.id)#\(index)", points: points,
                    overview: overview, shownDay: shownDay, satellite: satellite)
                line.cased = satellite && source.dayKey == shownDay && source.look != .link(.unknown)
                if let focus, source.span.map({ $0.start < focus.end && $0.end > focus.start }) != true {
                    line = Line(id: line.id, points: line.points, color: line.color.opacity(0.5), style: line.style, cased: false)
                }
                guard let dimming, let span = source.span,
                      RecallOwnerRouteCoverage.covers(start: span.start, end: span.end, spans: [dimming]) else { return line }
                return Line(id: line.id, points: line.points, color: line.color.opacity(0.3), style: line.style)
            }
        }
    }
    private static func line(_ source: Source, id: String, points: [CLLocationCoordinate2D], overview: Bool, shownDay: String, satellite: Bool) -> Line {
        let color = RecallMapStyle.color(day: source.dayNumber, satellite: satellite)
        switch source.look {
        case .link(let kind):
            return Line(id: id, points: points, color: kind == .unknown ? RecallMapStyle.unknownLine(satellite: satellite) : color,
                style: RecallMapStyle.stroke(for: kind))
        case .rail:
            // Train rides follow the railway, drawn like any other inferred line.
            return Line(id: id, points: points, color: color, style: RecallMapStyle.stroke(for: .unreviewedHypothesis, selected: false))
        case .roadMatched:
            return Line(id: id, points: points, color: color, style: RecallMapStyle.inferred(width: 2))
        case .route(let kind):
            let selected = source.dayKey == shownDay, full = overview || selected || source.dayKey == nil
            return Line(id: id, points: points, color: full ? color : color.opacity(0.4),
                style: RecallMapStyle.stroke(for: kind, selected: selected))
        }
    }

    var body: some MapContent {
        // The edges first, so no edge ever covers another line.
        ForEach(lines.filter(\.cased)) { line in
            MapPolyline(coordinates: line.points).stroke(RecallMapStyle.satelliteCasing, style: Self.casing(line.style))
        }
        ForEach(lines) { line in
            MapPolyline(coordinates: line.points).stroke(line.color, style: line.style)
        }
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.lines.count == rhs.lines.count && zip(lhs.lines, rhs.lines).allSatisfy { a, b in
            a.id == b.id && a.color == b.color && a.style == b.style && a.cased == b.cased && same(a.points, b.points)
        }
    }

    /// A line's edge: the line's own dashes, wider on each side.
    nonisolated static func casing(_ style: StrokeStyle) -> StrokeStyle {
        var edge = style
        edge.lineWidth += RecallMapStyle.satelliteCasingExtraWidth
        return edge
    }

    /// Equal points; the same array, as an unchanged line hands over, is equal without reading it.
    nonisolated static func same(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        guard a.count == b.count else { return false }
        let shared = a.withUnsafeBufferPointer { a in b.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress } }
        return shared || zip(a, b).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }
}

extension RecallMapLineContent.Source {
    /// A line drawn whole, as one part.
    init(id: String, points: [CLLocationCoordinate2D], dayNumber: Int?, dayKey: String?, look: RecallMapLineContent.Look, span: DateInterval? = nil) {
        self.init(id: id, parts: [points], dayNumber: dayNumber, dayKey: dayKey, look: look, span: span)
    }
}
