import Foundation

/// A box on the map: a center and the degrees it spans. Longitudes wrap at the date line.
public struct RecallMapWindow: Equatable, Sendable {
    public let latitude: Double
    public let longitude: Double
    public let latitudeSpan: Double
    public let longitudeSpan: Double

    public init(latitude: Double, longitude: Double, latitudeSpan: Double, longitudeSpan: Double) {
        self.latitude = latitude; self.longitude = longitude
        self.latitudeSpan = latitudeSpan; self.longitudeSpan = longitudeSpan
    }

    public func contains(_ point: GeoCoordinate) -> Bool {
        var longitude = abs(point.longitude - self.longitude).truncatingRemainder(dividingBy: 360)
        if longitude > 180 { longitude = 360 - longitude }
        return abs(point.latitude - latitude) <= latitudeSpan / 2 && longitude <= longitudeSpan / 2
    }
}

/// The shown map camera, taken in steps. A trip map lays its marks out and simplifies its lines for
/// this, not for the exact camera, so a small pan or zoom changes nothing: every mark, and the overlay
/// MapKit draws it by, stays as it is until the camera has moved by a real step. Each step is kept a
/// little past its own range (hysteresis), so a camera resting on a boundary does not flip between two.
public struct RecallMapProjection: Equatable, Sendable {
    /// The shown region widened to about two to four times its size, its center on a coarse grid.
    /// Marks along lines and photo groups are laid out over it, so panning within it keeps them.
    public let latitude: Double
    public let longitude: Double
    public let latitudeSpan: Double
    public let longitudeSpan: Double
    /// The size in points that region fills at the zoom step it stands for, not at the exact zoom:
    /// sizes worked out from it (a chevron, a photo group's cell) hold through that whole step.
    public let width: Double
    public let height: Double
    /// About the screen itself: its center on a fine grid, its spans in steps of a quarter doubling.
    public let viewLatitude: Double
    public let viewLongitude: Double
    public let viewLatitudeSpan: Double
    public let viewLongitudeSpan: Double
    public let viewWidth: Double
    public let viewHeight: Double
    /// Ground metres across one screen point in steps of sixteen (`RecallLineSimplifier.zoomStep`).
    public let step: Double?

    /// Everything on screen is inside this box, wherever the exact camera is within the projection.
    /// It reaches a little past the screen's edges.
    public var screen: RecallMapWindow {
        let offset = viewLatitudeSpan * Self.centerSlack, widest = viewLatitudeSpan * Self.widest
        let margin = viewLatitudeSpan * ((Self.outer - Self.widest) / 2 - Self.centerSlack)
        let south = max(-90, Self.edges(center: viewLatitude - offset, span: widest).south - margin)
        let north = min(90, Self.edges(center: viewLatitude + offset, span: widest).north + margin)
        return .init(latitude: (south + north) / 2, longitude: viewLongitude,
                     latitudeSpan: north - south, longitudeSpan: viewLongitudeSpan * Self.outer)
    }
    /// Everything inside this box is on screen, wherever the exact camera is within the projection.
    /// It leaves out a band along the screen's edges.
    public var core: RecallMapWindow {
        let offset = viewLatitudeSpan * Self.centerSlack, narrowest = viewLatitudeSpan * Self.narrowest
        let margin = viewLatitudeSpan * ((Self.narrowest - Self.inner) / 2 - Self.centerSlack)
        let south = Self.edges(center: viewLatitude + offset, span: narrowest).south + margin
        let north = Self.edges(center: viewLatitude - offset, span: narrowest).north - margin
        return .init(latitude: (south + north) / 2, longitude: viewLongitude,
                     latitudeSpan: max(0, north - south), longitudeSpan: viewLongitudeSpan * Self.inner)
    }
    /// The area long lines are drawn over (`RecallLineClipper`): the layout region, itself two to four
    /// times the screen, doubled. A pan within the projection keeps it, so the lines keep their
    /// overlays, and a drag of a screen or more still finds the lines drawn before the camera settles.
    public var lineWindow: RecallMapWindow {
        .init(latitude: latitude, longitude: longitude, latitudeSpan: min(180, latitudeSpan * 2), longitudeSpan: min(360, longitudeSpan * 2))
    }
    /// Ground metres across one screen point, from the view's step.
    public var metresPerPoint: Double { viewLatitudeSpan * 111_320 / max(1, viewHeight) }

    /// The exact span lies between 0.97 and 1.225 times the view's step and the exact center within
    /// 0.0375 of that step from the view's center: 1.36 covers the screen and 0.88 stays inside it.
    /// In longitude the screen is that far to either side of its center. In latitude it is not: see `edges`.
    static let outer = 1.36
    static let inner = 0.88
    public static let widest = 1.225
    static let narrowest = 0.97
    static let centerSlack = 0.0375

    /// The latitudes at the bottom and the top of a screen that spans `span` degrees of latitude
    /// around `center`. The center MapKit reports is the middle of the screen, which on its Mercator
    /// map is not the middle of those latitudes: the screen reaches further toward the equator than
    /// toward the pole, by a few degrees once it shows a continent.
    static func edges(center: Double, span: Double) -> (south: Double, north: Double) {
        let radians = Double.pi / 180
        let middle = max(-85, min(85, center)) * radians
        // Half the screen's height in Mercator y is asinh(half); the edges follow from the sum formula.
        let half = tan(min(89, max(0, span / 2)) * radians) / cos(middle)
        let rise = tan(middle) * (1 + half * half).squareRoot(), reach = half / cos(middle)
        return (atan(rise - reach) / radians, atan(rise + reach) / radians)
    }
    static let viewStepsPerDoubling = 4.0
    static let viewGrid = 16.0

    /// The projection for a camera MapKit reported. `previous` is the projection now in use; its
    /// steps are kept while the camera is still within their widened ranges.
    public static func make(latitude: Double, longitude: Double, latitudeSpan: Double, longitudeSpan: Double,
                            width: Double, height: Double, previous: Self? = nil) -> Self? {
        guard latitude.isFinite, longitude.isFinite, latitudeSpan.isFinite, longitudeSpan.isFinite,
              width.isFinite, height.isFinite, abs(latitude) <= 90, abs(longitude) <= 360,
              latitudeSpan > 0, longitudeSpan > 0, width > 0, height > 0 else { return nil }
        let shownLatitude = min(180, max(0.000001, latitudeSpan)), shownLongitude = min(360, max(0.000001, longitudeSpan))

        // The layout region: four times the span's power of two, so two to four times the screen.
        let latitudeLevel = level(shownLatitude, perDoubling: 1, slack: 0.1, previous: previous?.latitudeLevel)
        let longitudeLevel = level(shownLongitude, perDoubling: 1, slack: 0.1, previous: previous?.longitudeLevel)
        let paddedLatitude = min(160, latitudeLevel * 4), paddedLongitude = min(360, longitudeLevel * 4)
        let centerLatitude = max(-80, min(80, snapped(latitude, grid: paddedLatitude / 4,
            previous: previous?.latitudeSpan == paddedLatitude ? previous?.latitude : nil)))
        let centerLongitude = wrapped(snapped(longitude, grid: paddedLongitude / 4,
            previous: previous?.longitudeSpan == paddedLongitude ? previous?.longitude : nil))
        // Points per degree at the middle of the zoom step, not at the exact zoom.
        let paddedWidth = width * paddedLongitude / (longitudeLevel * 2.squareRoot())
        let paddedHeight = height * paddedLatitude / (latitudeLevel * 2.squareRoot())

        let viewLatitudeSpan = level(shownLatitude, perDoubling: viewStepsPerDoubling, slack: 0.03, previous: previous?.viewLatitudeSpan)
        let viewLongitudeSpan = level(shownLongitude, perDoubling: viewStepsPerDoubling, slack: 0.03, previous: previous?.viewLongitudeSpan)
        let viewLatitude = max(-90, min(90, snapped(latitude, grid: viewLatitudeSpan / viewGrid,
            previous: previous?.viewLatitudeSpan == viewLatitudeSpan ? previous?.viewLatitude : nil)))
        let viewLongitude = wrapped(snapped(longitude, grid: viewLongitudeSpan / viewGrid,
            previous: previous?.viewLongitudeSpan == viewLongitudeSpan ? previous?.viewLongitude : nil))

        let metres = shownLongitude * 111_320 * cos(latitude * .pi / 180) / width
        return Self(latitude: centerLatitude, longitude: centerLongitude, latitudeSpan: paddedLatitude, longitudeSpan: paddedLongitude,
            width: paddedWidth, height: paddedHeight, viewLatitude: viewLatitude, viewLongitude: viewLongitude,
            viewLatitudeSpan: viewLatitudeSpan, viewLongitudeSpan: viewLongitudeSpan, viewWidth: width, viewHeight: height,
            step: RecallLineSimplifier.zoomStep(metresPerPoint: metres, previous: previous?.step),
            latitudeLevel: latitudeLevel, longitudeLevel: longitudeLevel)
    }

    /// The powers of two the layout region was made from. The region itself is capped for a view of
    /// the whole world, so the next projection reads the step from here.
    let latitudeLevel: Double
    let longitudeLevel: Double

    /// `value` rounded down to a power of two, or to one of `perDoubling` even steps between two
    /// powers. The step in use is kept while the value is within `slack` of its range.
    static func level(_ value: Double, perDoubling: Double, slack: Double, previous: Double?) -> Double {
        if let previous, previous > 0, value >= previous * (1 - slack),
           value < previous * pow(2, 1 / perDoubling) * (1 + slack) { return previous }
        return pow(2, floor(log2(value) * perDoubling) / perDoubling)
    }

    /// `value` on a grid. The grid point in use is kept until the value is clearly nearer another.
    static func snapped(_ value: Double, grid: Double, previous: Double?) -> Double {
        if let previous, abs(value - previous) <= grid * 0.6 { return previous }
        return (value / grid).rounded() * grid
    }

    private static func wrapped(_ longitude: Double) -> Double {
        var value = longitude
        while value > 180 { value -= 360 }
        while value < -180 { value += 360 }
        return value
    }
}
