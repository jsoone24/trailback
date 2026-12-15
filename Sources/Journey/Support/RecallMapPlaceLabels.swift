import Foundation
import JourneyCore

/// Which place names the trip map shows: the places with the most photos first, each name only where
/// it does not cover a name already kept, so names over a dense area do not pile up. A place left out
/// comes back when the map zooms in; its photos still mark the spot. Laid out for the settled
/// projection, so the same projection always keeps the same names.
enum RecallMapPlaceLabels {
    static let cap = 80
    /// The capsule's height at caption size with its padding, and the space kept between two capsules.
    static let height = 22.0
    static let gap = 4.0
    /// How far a name stands above its spot while the photo group icons show: the group's icon (a 13 pt
    /// glyph in a circle padded by 5 pt) stands on the same point by its bottom edge, so the name clears it.
    static let iconClearance = 30.0
    /// A name's text, also measured here for the layout: the place and its photo count.
    static func text(_ title: String, photoCount: Int) -> String { title + " · " + AppLanguage.photos(photoCount) }

    /// The pins worth a name in `projection`, most photos first, at most `cap` of them.
    static func kept<Pin>(_ pins: [Pin], projection: RecallMapProjection, cap: Int = cap, clearance: Double = 0,
                          title: (Pin) -> String, photoCount: (Pin) -> Int, coordinate: (Pin) -> GeoCoordinate) -> [Pin] {
        guard cap > 0 else { return [] }
        let keys = pins.map { (title: title($0), count: photoCount($0), coordinate: coordinate($0)) }
        let ranked = keys.indices.sorted { lhs, rhs in
            let a = keys[lhs], b = keys[rhs]
            if a.count != b.count { return a.count > b.count }
            if a.title != b.title { return a.title < b.title }
            if a.coordinate.latitude != b.coordinate.latitude { return a.coordinate.latitude < b.coordinate.latitude }
            if a.coordinate.longitude != b.coordinate.longitude { return a.coordinate.longitude < b.coordinate.longitude }
            return lhs < rhs
        }
        var placed: [CGRect] = []
        var kept: [Pin] = []
        for index in ranked {
            let key = keys[index]
            let rect = frame(label: text(key.title, photoCount: key.count), at: key.coordinate, projection: projection, clearance: clearance)
            guard !placed.contains(where: { $0.intersects(rect) }) else { continue }
            placed.append(rect); kept.append(pins[index])
            if kept.count == cap { break }
        }
        return kept
    }

    /// Where a name's capsule stands, in points of the projection's layout region (y grows downward),
    /// widened by `gap` on every side. The annotation stands on its coordinate by its bottom middle,
    /// `clearance` points above it.
    static func frame(label: String, at coordinate: GeoCoordinate, projection: RecallMapProjection, clearance: Double = 0) -> CGRect {
        let point = position(coordinate, projection: projection), width = estimatedWidth(label)
        return CGRect(x: point.x - width / 2 - gap, y: point.y - clearance - height - gap, width: width + 2 * gap, height: height + 2 * gap)
    }

    /// A coordinate on the Web-Mercator map, in points from the screen's center. The scale is the
    /// fewest points per degree of longitude the screen can have within the projection's view step (its
    /// widest span), which on a Mercator map holds for latitude too: names kept apart here never touch
    /// on screen, at most a few that would just miss are left out.
    static func position(_ coordinate: GeoCoordinate, projection: RecallMapProjection) -> CGPoint {
        let perDegree = projection.viewWidth / max(0.000001, projection.viewLongitudeSpan * RecallMapProjection.widest)
        var dx = (coordinate.longitude - projection.viewLongitude).truncatingRemainder(dividingBy: 360)
        if dx > 180 { dx -= 360 } else if dx < -180 { dx += 360 }
        let dy = mercator(coordinate.latitude) - mercator(projection.viewLatitude)
        return CGPoint(x: dx * perDegree, y: -dy * 180 / .pi * perDegree)
    }

    private static func mercator(_ latitude: Double) -> Double {
        let radians = max(-85.05, min(85.05, latitude)) * .pi / 180
        return log(tan(.pi / 4 + radians / 2))
    }

    /// A generous width for a name at caption size: wide characters (Hangul, kana, CJK) count 12 points,
    /// others 7, and the pin icon with the padding 30.
    static func estimatedWidth(_ label: String) -> Double {
        label.unicodeScalars.reduce(30) { width, scalar in
            width + (isWide(scalar) ? 12 : 7)
        }
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: true
        default: false
        }
    }
}
