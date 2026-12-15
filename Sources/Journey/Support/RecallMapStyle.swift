import SwiftUI
import MapKit
import JourneyCore

enum RecallMapStyle {
    /// How much wider and taller than what it frames a fitted map is: a tenth on each side. Opening a
    /// trip or day, the fit buttons and 보기 > 지도 전체 보기 all frame with it.
    static let fitMargin = 1.2
    /// The least room, in points, between what a fit frames and the map's edge, however wide the trip.
    static let fitInset: CGFloat = 24

    /// Fit projected bounds to the actual viewport. A degree span alone can crop a
    /// north/south route in a wide, shallow map, and an unchanged span cannot refit after resize.
    /// `margin` is how much wider and taller than the coordinates the view is (1.2: a tenth on each side).
    /// The trip maps pass `fitMargin`; the default keeps the wider framing other maps were made with.
    static func fittedCamera(_ coordinates: [GeoCoordinate], viewport: CGSize, margin: Double = 1.4) -> MapCameraPosition {
        guard !coordinates.isEmpty else { return .region(region([])) }
        return position(showing: fittedRect(coordinates, viewport: viewport, margin: margin), viewport: viewport)
    }

    /// The flat-map rectangle a fit asks to see, centred on the coordinates, before it takes the map's
    /// proportions. Its west edge can lie west of the world's edge.
    static func fittedRect(_ coordinates: [GeoCoordinate], viewport: CGSize, margin: Double) -> MKMapRect {
        guard let first = coordinates.first else { return .world }
        let world = MKMapRect.world.size.width
        // Longitudes are laid out eastward from the start of the narrowest window that holds
        // them all, so a Pacific crossing or a trip around most of the globe is one span.
        // A flat MapKit map stops zooming out at about 7.5 points per degree of longitude (measured:
        // 155° in a 1,150-point map, 171° in 1,280). A trip wider than the map can show opens on the
        // part that holds most of its photos, that part whole and inset from the edges; asking for
        // more would only be clamped around the centre and cut both ends. A fit run before the map has
        // its size is framed again when the size arrives.
        let insetX = insetScale(viewport.width), insetY = insetScale(viewport.height)
        let widest = viewport.width.isFinite && viewport.width > 0 ? min(300, viewport.width / 7.5) : 165
        let longitudes = coordinates.map(\.longitude)
        var window = LongitudeWindow.visible(longitudes, limit: widest / insetX) ?? (west: first.longitude, span: 0)
        // Cut at one end only, the whole end gets room for the names beside its marks (they run east of a
        // mark): the window slides an eighth of itself out past that end, giving up more of the end already cut.
        if let full = LongitudeWindow.enclosing(longitudes), full.span > window.span + 1e-6 {
            var offset = (window.west - full.west).truncatingRemainder(dividingBy: 360)
            if offset < 0 { offset += 360 }
            if offset > 1e-6, offset + window.span >= full.span - 1e-6 { window.west += window.span / 8 }
            else if offset <= 1e-6 { window.west -= window.span / 8 }
        }
        let minX = MKMapPoint(CLLocationCoordinate2D(latitude: 0, longitude: window.west)).x
        let maxX = minX + window.span / 360 * world
        var minY = Double.infinity, maxY = -Double.infinity
        for coordinate in coordinates {
            let y = MKMapPoint(CLLocationCoordinate2D(latitude: min(85, max(-85, coordinate.latitude)), longitude: 0)).y
            minY = min(minY, y); maxY = max(maxY, y)
        }
        let minimum = MKMapPointsPerMeterAtLatitude(min(85, max(-85, first.latitude))) * (coordinates.count == 1 ? 1500 : 300)
        // Each end keeps `fitInset` points from the edge, whatever the margin.
        // Never ask for much more than the map can show: the usual margin shrinks for a very wide trip,
        // but never below the inset, so the trip's ends and the names beside them stay off the edge.
        let width = max(minimum, min((maxX - minX) * max(margin, insetX), max((maxX - minX) * insetX, widest / 360 * world)))
        let height = max(minimum, (maxY - minY) * max(margin, insetY))
        return MKMapRect(x: (minX + maxX - width) / 2, y: (minY + maxY - height) / 2, width: width, height: height)
    }

    /// How much longer than what it frames a side of the map must be to leave `fitInset` at both ends.
    private static func insetScale(_ length: CGFloat) -> Double {
        guard length.isFinite, length > fitInset * 4 else { return 1 }
        return Double(length / (length - 2 * fitInset))
    }

    /// The camera that shows all of a flat-map rectangle in a map of this size, centred on it.
    static func position(showing rect: MKMapRect, viewport: CGSize) -> MapCameraPosition {
        let world = MKMapRect.world.size.width
        let aspect = viewport.width.isFinite && viewport.height.isFinite && viewport.height > 0
            ? min(20, max(0.05, viewport.width / viewport.height)) : 2
        let width = min(world, max(rect.width, rect.height * aspect))
        let height = max(rect.height, width / aspect)
        // MapKit accepts a rect that runs east past the world edge, but not one that starts west of it.
        var x = rect.midX - width / 2
        while x < 0 { x += world }
        while x >= world { x -= world }
        let y = rect.midY - height / 2
        guard x + width > world || width > world / 2 else { return .rect(MKMapRect(x: x, y: y, width: width, height: height)) }
        // MapKit reads a rect or region wider than half the globe, or one across the
        // antimeridian, as the opposite side of the Earth. A centre and a distance are unambiguous.
        var centerX = x + width / 2
        if centerX >= world { centerX -= world }
        let limit = MKMapRect.world.size.height
        let center = MKMapPoint(x: centerX, y: min(limit, max(0, y + height / 2))).coordinate
        let meters = height / MKMapPointsPerMeterAtLatitude(center.latitude)
        // MapKit's camera has a 30° field of view: distance = height / (2 · tan 15°).
        return .camera(MapCamera(centerCoordinate: center, distance: min(60_000_000, meters * 1.866)))
    }

    /// The flat-map rectangle a region MapKit reported covers. MapKit puts the region's centre at the
    /// middle of that rectangle on the flat map, which is not its middle latitude, so the top and bottom
    /// edges are solved for. The west edge is within the world; the rectangle can run east past it.
    static func mapRect(_ region: MKCoordinateRegion) -> MKMapRect {
        let world = MKMapRect.world.size.width
        func y(_ latitude: Double) -> Double {
            MKMapPoint(CLLocationCoordinate2D(latitude: min(85, max(-85, latitude)), longitude: 0)).y
        }
        let center = min(85, max(-85, region.center.latitude)), span = min(170, max(0, region.span.latitudeDelta))
        let middle = y(center)
        // The south edge whose north edge, `span` degrees up, lies as far above the middle as it lies below.
        var low = center - span, high = center
        for _ in 0..<60 {
            let south = (low + high) / 2
            if y(south) + y(south + span) > 2 * middle { low = south } else { high = south }
        }
        let south = (low + high) / 2
        let top = y(south + span), bottom = y(south)
        let width = min(world, max(0, region.span.longitudeDelta) / 360 * world)
        var x = MKMapPoint(CLLocationCoordinate2D(latitude: 0, longitude: region.center.longitude)).x - width / 2
        while x < 0 { x += world }
        while x >= world { x -= world }
        return MKMapRect(x: x, y: top, width: width, height: bottom - top)
    }

    /// The one legend, "─ 확인 ╌ 추정 ┈ 미확인", drawn the same way everywhere: a recorded track and
    /// what the owner confirmed as a solid line, every automatic inference in short dashes, and a
    /// connection without evidence as a faint dotted line. The inferred dashes are short, dense and
    /// square-ended: butt caps keep each gap as wide as it is set (round caps would eat a line width
    /// out of it), so an inferred line lying over a solid track still reads as broken, while its gap
    /// stays well under the unknown line's, whose round dots sit far apart. All three stay thin and
    /// are drawn straight on the map, with nothing beneath; the day colours alone keep them apart from it.
    static let inferredDash: [CGFloat] = [3, 3.5]
    /// Round dots 1.6 pt wide, 8 pt apart: about a third of the line is ink, against nearly half of an
    /// inferred line's, so a straight "미확인" connection is found at trip and day zoom and still reads
    /// as weaker than any inferred way.
    static let unknownDash: [CGFloat] = [1, 7]
    static let lineWidth: CGFloat = 1.8
    /// Butt-capped dashes carry less ink than round ones, so an inferred line is drawn a little wider
    /// where the base width applies (connectors and the legend). A route that is not selected stays at
    /// the unselected width, never wider than a recorded track beside it.
    static let inferredLineWidth: CGFloat = 2.0
    static let selectedLineWidth: CGFloat = 2.2
    static let unselectedLineWidth: CGFloat = 1.6
    static func confirmed(selected: Bool = true) -> StrokeStyle {
        StrokeStyle(lineWidth: selected ? selectedLineWidth : unselectedLineWidth, lineCap: .round, lineJoin: .round)
    }
    static func inferred(width: CGFloat = inferredLineWidth) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .butt, lineJoin: .round, dash: inferredDash)
    }
    static let unknownLineWidth: CGFloat = 1.6
    static let unknown = StrokeStyle(lineWidth: unknownLineWidth, lineCap: .round, dash: unknownDash)

    static func stroke(for kind: RecallMapLayer.Kind, selected: Bool) -> StrokeStyle {
        kind == .unreviewedHypothesis ? inferred(width: selected ? selectedLineWidth : unselectedLineWidth) : confirmed(selected: selected)
    }
    static func stroke(for kind: RecallConnector.Kind) -> StrokeStyle {
        switch kind {
        case .photoOrder: inferred()
        case .flight: inferred()
        case .unknown: unknown
        }
    }
    /// A day's colour (`DayPalette`): on the standard map the light or dark tone by appearance, on the
    /// satellite map its own lighter tone, whatever the appearance. The day strip and the labels on
    /// their own background always take the standard tone, which is also the printed book's.
    static func color(day: Int?, satellite: Bool = false) -> Color {
        // Gray is a route that spans several days.
        guard let day else { return satellite ? severalDaysOnSatellite : severalDays }
        // Each day's color is made once: a color made anew is a different color to the map, which
        // then restyles every line and arrow of that day on each redraw.
        let key = DayColorKey(day: day, satellite: satellite)
        dayColorLock.lock(); defer { dayColorLock.unlock() }
        if let made = dayColors[key] { return made }
        let made: Color
        if satellite {
            let c = BookMapPlan.dayRGB(day, background: .satellite)
            made = Color(nsColor: NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1))
        } else {
            let light = BookMapPlan.dayRGB(day, background: .light), night = BookMapPlan.dayRGB(day, background: .dark)
            made = Color(nsColor: NSColor(name: nil) { appearance in
                let c = isDark(appearance) ? night : light
                return NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: 1)
            })
        }
        dayColors[key] = made
        return made
    }
    private struct DayColorKey: Hashable { let day: Int; let satellite: Bool }
    private static let dayColorLock = NSLock()
    nonisolated(unsafe) private static var dayColors: [DayColorKey: Color] = [:]
    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map { $0 == .darkAqua || $0 == .vibrantDark } ?? false
    }
    /// A route that spans several days: a neutral gray at the day colours' contrast.
    static let severalDays = Color(nsColor: NSColor(name: nil) { isDark($0) ? NSColor(white: 0.70, alpha: 1) : NSColor(white: 0.40, alpha: 1) })
    static let severalDaysOnSatellite = Color(nsColor: NSColor(white: 0.82, alpha: 1))
    /// The faint color of a "미확인" connection, and of the arrows along it: a neutral gray, never a
    /// day's colour, yet about 4.8:1 (light) and 5.5:1 (dark) against land of about 95% and 17% gray,
    /// so the connection is plainly found. On a satellite photo it is a white at 0.7.
    static func unknownLine(satellite: Bool) -> Color { satellite ? unknownLineOnSatellite : unknownLine }
    static let unknownLine = Color(nsColor: NSColor(name: nil) {
        isDark($0) ? NSColor(srgbRed: 0.92, green: 0.92, blue: 0.96, alpha: 0.62) : NSColor(srgbRed: 0.24, green: 0.24, blue: 0.26, alpha: 0.75)
    })
    private static let unknownLineOnSatellite = Color(nsColor: NSColor(white: 1, alpha: 0.7))
    /// The dark edge under the chosen day's lines on a satellite photo, which lifts the light day
    /// colours off bright roofs and sand. It follows the line's own dashes, so an inferred line stays broken.
    static let satelliteCasing = Color(nsColor: NSColor(white: 0, alpha: 0.45))
    static let satelliteCasingExtraWidth: CGFloat = 1.6
    static func region(_ coordinates: [GeoCoordinate]) -> MKCoordinateRegion {
        guard let first = coordinates.first else {
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 15, longitude: 0),
                span: MKCoordinateSpan(latitudeDelta: 120, longitudeDelta: 300))
        }
        let latitudes = coordinates.map(\.latitude)
        let longitudes = coordinates.map { coordinate -> Double in
            var value = coordinate.longitude
            while value - first.longitude > 180 { value -= 360 }
            while value - first.longitude < -180 { value += 360 }
            return value
        }
        let minLat = latitudes.min()!, maxLat = latitudes.max()!, minLon = longitudes.min()!, maxLon = longitudes.max()!
        let minimumSpan = max(maxLat - minLat, maxLon - minLon) > 0.00001 ? 0.003 : 0.02
        var longitude = (minLon + maxLon) / 2
        if longitude > 180 { longitude -= 360 }
        if longitude < -180 { longitude += 360 }
        return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: min(85, max(-85, (minLat + maxLat) / 2)), longitude: longitude),
            span: MKCoordinateSpan(latitudeDelta: min(170, max(minimumSpan, (maxLat - minLat) * 1.35)),
                longitudeDelta: min(360, max(minimumSpan, (maxLon - minLon) * 1.35))))
    }
}
