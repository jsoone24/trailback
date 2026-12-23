#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The part of the Earth a book map shows, in Web Mercator units of one whole world: `x` runs east
/// from the antimeridian (0 ..< 1), `y` runs south from the top of the projection. A frame that
/// crosses the antimeridian simply ends east of 1, so a Pacific day is one unbroken rectangle.
public struct BookMapFrame: Hashable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    /// The figure's shape on the page: the text width by a height that leaves room for the day.
    public static let aspect = 499.28 / 280

    static func mercatorX(_ longitude: Double) -> Double { (longitude + 180) / 360 }
    static func mercatorY(_ latitude: Double) -> Double {
        let phi = min(85, max(-85, latitude)) * .pi / 180
        return 0.5 - log(tan(.pi / 4 + phi / 2)) / (2 * .pi)
    }
    public static func latitude(y: Double) -> Double { atan(sinh((0.5 - y) * 2 * .pi)) * 180 / .pi }
    public static func longitude(x: Double) -> Double {
        var value = (x - floor(x)) * 360 - 180
        if value >= 180 { value -= 360 }
        return value
    }

    /// The frame that holds every coordinate with a margin around them, in the figure's shape.
    /// Longitudes take the narrowest window that holds them all, so a day across the antimeridian is
    /// framed around the crossing rather than around the whole globe. One place alone (or a day spent
    /// on one spot) gets a neighbourhood-sized frame; nothing to show gives no frame.
    public static func fit(_ coordinates: [GeoCoordinate], aspect: Double = BookMapFrame.aspect, padding: Double = 0.16) -> BookMapFrame? {
        let located = coordinates.filter { !$0.isNullIsland }
        guard let first = located.first, let window = LongitudeWindow.enclosing(located.map(\.longitude)), aspect > 0 else { return nil }
        let ys = located.map { mercatorY($0.latitude) }
        let minY = ys.min()!, maxY = ys.max()!
        let west = mercatorX(window.west), span = window.span / 360
        // About 3 km across for one spot and 600 m for the smallest walk, at that latitude.
        let metres = span < 1e-9 && maxY - minY < 1e-9 ? 3000.0 : 600.0
        let minimum = metres / (40_075_016.686 * max(0.05, cos(first.latitude * .pi / 180)))
        var width = max(minimum, span * (1 + 2 * padding))
        let tall = max(minimum / aspect, (maxY - minY) * (1 + 2 * padding))
        width = max(width, tall * aspect)
        // A flat map shows the world once: a trip around the globe is framed as the whole world.
        width = min(1, width)
        let height = width / aspect
        var x = west + span / 2 - width / 2
        x -= floor(x)
        let y = min(1 - height, max(0, (minY + maxY) / 2 - height / 2))
        return BookMapFrame(x: x, y: y, width: width, height: height)
    }

    /// Where a coordinate falls in the frame: (0, 0) is its north-west corner, (1, 1) its south-east.
    public func position(_ coordinate: GeoCoordinate) -> (x: Double, y: Double) {
        var mx = Self.mercatorX(coordinate.longitude)
        // The copy of the world nearest the frame's centre.
        let centre = x + width / 2
        mx += (centre - mx).rounded()
        return ((mx - x) / width, (Self.mercatorY(coordinate.latitude) - y) / height)
    }
}

/// What one book map draws: the area, and the day's lines and photo positions in the app map's
/// three line styles and day colour. The whole-trip map carries every chosen day's lines.
public struct BookMapPlan: Identifiable, Sendable {
    public struct Line: Equatable, Sendable {
        let stroke: BookRouteFigure.Stroke
        /// The day's number in the trip, which gives the line its colour; nil for no single day.
        let day: Int?
        let points: [GeoCoordinate]
    }
    struct Dot: Equatable, Sendable { let day: Int?; let coordinate: GeoCoordinate }
    /// The chapter's ID, or the book's own ID for the whole-trip map.
    public let id: UUID
    public let frame: BookMapFrame
    let lines: [Line]
    let dots: [Dot]
    /// Road geometry made from OpenStreetMap data is drawn, so its credit is printed.
    let usesOpenStreetMap: Bool
    /// The lines and stations of the day's train rides, printed under its map.
    var rides: [String] = []

    public static let appleCredit = String(localized: "지도: Apple 지도 © Apple 및 데이터 제공자")
    public static let fallbackNote = String(localized: "위쪽이 북쪽")
    /// The one legend under every map: the three line styles in plain words.
    static let legend: [(stroke: BookRouteFigure.Stroke, title: String)] = [(.confirmed, String(localized: "확인한 경로")), (.inferred, String(localized: "추정한 경로")), (.unknown, String(localized: "미확인 구간"))]

    /// The most line points one day's map and the whole-trip map draw. A printed figure is about
    /// 500 pt wide, so more points than this change nothing the reader can see.
    static let dayPoints = 6000, tripPoints = 24_000

    /// The same lines with fewer points when together they have more than `limit`: every line keeps
    /// its share, its two ends and its style. However long the trip, a map is thinned, never refused.
    static func budgeted(_ lines: [Line], limit: Int) -> [Line] {
        let total = lines.reduce(0) { $0 + $1.points.count }
        guard total > limit, limit > 0 else { return lines }
        let share = Double(limit) / Double(total)
        return lines.map { Line(stroke: $0.stroke, day: $0.day, points: BookRouteFigure.thinned($0.points, limit: max(2, Int(Double($0.points.count) * share)))) }
    }

    /// A day's line colour in sRGB for the ground it is drawn over (`DayPalette`). The book prints the
    /// light map's colours, so a day has the same colour on the page as on the screen's standard map.
    public static func dayRGB(_ day: Int, background: DayColorBackground) -> (red: Double, green: Double, blue: Double) {
        DayPalette.rgb(day, background: background)
    }

    /// The printed colour of a line: its day's colour (gray for no single day), and a fainter gray
    /// for an unknown connection whatever the day, as on the app's light map.
    static func rgba(_ stroke: BookRouteFigure.Stroke, day: Int?) -> (red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        if stroke == .unknown { return (0.3, 0.3, 0.3, 0.6) }
        guard let day else { return (0.4, 0.4, 0.4, 1) }
        let rgb = dayRGB(day, background: .light)
        return (CGFloat(rgb.red), CGFloat(rgb.green), CGFloat(rgb.blue), 1)
    }

    /// The printed colour as a Core Graphics colour in sRGB, the space the palette is computed in.
    /// (`CGColor(red:green:blue:alpha:)` is Generic RGB on macOS and would print every day lighter.)
    /// The printed colour for the book's canvas: sRGB, the space the palette is computed in.
    static func ink(_ stroke: BookRouteFigure.Stroke, day: Int?) -> BookInk {
        let color = rgba(stroke, day: day)
        return .srgb(color.red, color.green, color.blue, alpha: color.alpha)
    }

#if canImport(CoreGraphics)
    static func cgColor(_ stroke: BookRouteFigure.Stroke, day: Int?) -> CGColor {
        let color = rgba(stroke, day: day)
        return CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
    }
    #endif

    /// The attribution printed under a map; under a schematic only the road data's credit remains.
    /// - Parameter background: the map picture's own credit when there is a picture (Apple Maps
    ///   unless the picture names another source), nil without one.
    func credits(background: String?) -> String {
        ((background.map { [$0] } ?? []) + (usesOpenStreetMap ? [String(localized: "경로 자료 \(String(describing: BookRouteFigure.osmCredit))")] : [])).joined(separator: "\n")
    }
}

/// A rendered map picture and the area it actually shows, which may differ a little from the area
/// asked for. Lines are drawn over it by that area, so they always sit on the right streets.
public struct BookMapBackground: Sendable {
    public let image: Data
    public let frame: BookMapFrame
    /// The credit its map data asks for, printed under the map. Nil means Apple Maps (MapKit).
    public let attribution: String?
    public init(image: Data, frame: BookMapFrame, attribution: String? = nil) {
        self.image = image; self.frame = frame; self.attribution = attribution
    }
    /// The line printed under a map drawn on this picture.
    public var credit: String {
        guard let attribution, !attribution.isEmpty else { return BookMapPlan.appleCredit }
        return String(localized: "지도: \(String(describing: attribution))")
    }
}

extension BookChapter {
    /// The day's map: its lines, photo positions and the area that holds them. Nil for a day with
    /// no position at all, which prints no map.
    func mapPlan() -> BookMapPlan? {
        let routes = BookRouteFigure.routes(of: revision)
        let moments = Dictionary(revision.sources.photos.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let photos = revision.photoIDs.compactMap { moments[$0] }
        let dots = photos.compactMap { RecallPhotoDisplayPosition.coordinate(of: $0, adjustment: recorded.adjustments[$0.id]) }.filter { !$0.isNullIsland }
        let lines = BookRouteFigure.lines(routes: routes, photos: photos, recorded: recorded)
        guard let frame = BookMapFrame.fit(lines.flatMap(\.points) + dots) else { return nil }
        let drawn = BookMapPlan.budgeted(lines.map { .init(stroke: $0.stroke, day: dayNumber, points: $0.points) }, limit: BookMapPlan.dayPoints)
        var seen = Set<String>()
        return BookMapPlan(id: id, frame: frame, lines: drawn,
            dots: dots.map { .init(day: dayNumber, coordinate: $0) },
            usesOpenStreetMap: BookRouteFigure.needsOSMCredit(routes.map(\.attribution) + recorded.stored.map(\.attribution)),
            rides: recorded.stored.sorted { $0.start < $1.start }.compactMap(\.title).filter { seen.insert($0).inserted })
    }
}

extension BookSnapshot {
    /// Every map the book prints: the whole trip first, then each day that has a position.
    public var mapPlans: [BookMapPlan] { maps }

    /// `trip` is every day of the trip: the whole-trip map shows all of it, however few days the book
    /// prints. Without it the whole-trip map is made from the printed days, when there are two or more.
    static func plans(id: UUID, chapters: [BookChapter], trip: [BookChapter]? = nil, width: Int = RoutingTuning.workers) -> [BookMapPlan] {
        // Each day's map is made from its own chapter alone, so the days are made side by side and kept in order.
        let printed = Set(chapters.map(\.id))
        let extra = (trip ?? []).filter { !printed.contains($0.id) }
        let made = ParallelWork.mapInOrder(chapters + extra, width: width) { $0.mapPlan() }
        let days = Array(made.prefix(chapters.count)).compactMap { $0 }
        let order = Dictionary((trip ?? chapters).enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let whole = (trip == nil ? days : made.compactMap { $0 }.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) })
        // The whole trip keeps each line's shape with far fewer points, and one dot per place.
        let lines = BookMapPlan.budgeted(whole.flatMap { plan in
            plan.lines.map { BookMapPlan.Line(stroke: $0.stroke, day: $0.day, points: BookRouteFigure.thinned($0.points, limit: 400)) }
        }, limit: BookMapPlan.tripPoints)
        var seen = Set<String>()
        let dots = whole.flatMap(\.dots).filter { seen.insert(String(format: "%.3f,%.3f", $0.coordinate.latitude, $0.coordinate.longitude)).inserted }
        guard trip != nil || days.count > 1, let frame = BookMapFrame.fit(lines.flatMap(\.points) + dots.map(\.coordinate)) else { return days }
        return [BookMapPlan(id: id, frame: frame, lines: lines, dots: dots, usesOpenStreetMap: whole.contains(where: \.usesOpenStreetMap))] + days
    }
}
