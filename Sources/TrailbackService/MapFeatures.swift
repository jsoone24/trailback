import Foundation
import JourneyCore

/// A trip's or a day's map as GeoJSON for MapLibre. The core decides how each line is drawn and writes it
/// in `style`; the screen only picks a layer by that word:
/// - `observed`: a recorded track, solid
/// - `inferred`: photo order or a road matched to it, dashed
/// - `flight`: a flight arc, dashed
/// - `unknown`: an unconfirmed straight connection, faint
enum MapFeatures {
    struct Line {
        let id: String
        let style: String
        let mode: String?
        let start: Date
        let end: Date
        let parts: [[GeoCoordinate]]
        let movementID: UUID?
        let title: String?
        let attribution: String?
        /// The number of the day the line is drawn on (its colour); nil for a line that spans several days.
        var day: Int? = nil
        /// A recorded location track (GPX, timeline): 지도 표시 > 기록된 위치 트랙 shows or hides these.
        var recorded = false
    }

    /// The short word for a travel mode, the same for a line's saved mode and its road mode.
    static func modeWord(_ mode: TravelMode) -> String {
        switch mode {
        case .unknown: "unknown"
        case .walking: "walking"
        case .cycling: "cycling"
        case .road: "road"
        case .rail: "rail"
        case .flight: "flight"
        case .ferry: "ferry"
        }
    }

    static func modeWord(_ mode: RoadMode) -> String {
        switch mode {
        case .walking: "walking"
        case .cycling: "cycling"
        case .driving: "road"
        }
    }

    static func line(_ layer: RecallMapLayer) -> Line {
        let flown = layer.manualMode == .flight
            || (layer.transportMode.map { $0.lowercased().contains("flight") || $0.lowercased().contains("air") } ?? false)
        let style: String
        if layer.kind == .sampleTrace { style = "observed" }
        else if layer.isUnconfirmedLink { style = "unknown" }
        else if flown { style = "flight" }
        else { style = "inferred" }
        let mode = layer.manualMode.map(modeWord) ?? layer.roadMode.map(modeWord) ?? layer.transportMode
        var line = Line(id: layer.id, style: style, mode: mode, start: layer.start, end: layer.end, parts: layer.mapLineParts,
                        movementID: layer.movementID, title: layer.title.isEmpty ? nil : layer.title,
                        attribution: layer.attribution.isEmpty ? nil : layer.attribution)
        line.recorded = layer.kind == .sampleTrace
        return line
    }

    static func line(_ connector: RecallConnector) -> Line {
        let style: String
        switch connector.kind {
        case .photoOrder: style = "inferred"
        case .flight: style = "flight"
        case .unknown: style = "unknown"
        }
        return Line(id: connector.id, style: style, mode: connector.kind == .flight ? "flight" : nil, start: connector.start,
                    end: connector.end, parts: connector.parts, movementID: nil, title: nil, attribution: nil)
    }

    /// A train ride inferred from the photos: the railway between two stations, dashed.
    static func line(_ ride: RecallRailLine) -> Line {
        Line(id: ride.id.uuidString, style: "inferred", mode: "rail", start: ride.start, end: ride.end, parts: [ride.geometry],
             movementID: ride.movementID, title: nil, attribution: "OpenStreetMap")
    }

    /// A line drawn for a hop without asking anyone: a flight's curve, a train on the railway, a boat, a 기타 move.
    static func line(_ local: RecallLocalLine) -> Line {
        Line(id: local.id, style: local.mode == .flight ? "flight" : "inferred", mode: modeWord(local.mode), start: local.start,
             end: local.end, parts: [local.geometry], movementID: local.movementID, title: nil,
             attribution: local.provider == .openStreetMap ? "OpenStreetMap" : nil)
    }

    static func feature(_ line: Line) -> JSONValue {
        let parts = line.parts.filter { $0.count >= 2 }
        let geometry: JSONValue = parts.count == 1
            ? .object(["type": .string("LineString"), "coordinates": positions(parts[0])])
            : .object(["type": .string("MultiLineString"), "coordinates": .array(parts.map(positions))])
        var properties: [String: JSONValue] = [
            "kind": .string("line"), "id": .string(line.id), "style": .string(line.style),
            "start": .string(iso(line.start)), "end": .string(iso(line.end)),
        ]
        if let mode = line.mode { properties["mode"] = .string(mode) }
        if let movementID = line.movementID { properties["movementID"] = .string(movementID.uuidString) }
        if let title = line.title { properties["title"] = .string(title) }
        if let attribution = line.attribution { properties["attribution"] = .string(attribution) }
        if let day = line.day { properties["day"] = .int(day) }
        if line.recorded { properties["recorded"] = .bool(true) }
        return .object(["type": .string("Feature"), "geometry": geometry, "properties": .object(properties)])
    }

    /// A photo where the map stands it. `day` is the number of the day its time falls on, whose colour
    /// the Mac app's photo icon takes.
    static func photoFeature(_ photo: TripPhotoMoment, time: Date, coordinate: GeoCoordinate, placement: String, day: Int?) -> JSONValue {
        var properties: [String: JSONValue] = [
            "kind": .string("photo"), "photoID": .string(photo.photoID.uuidString),
            "time": .string(iso(time)), "locationBasis": .string(photo.locationBasis.rawValue),
            "placement": .string(placement),
        ]
        if let day { properties["day"] = .int(day) }
        // Where the photo's own record puts it (what the Mac map's comparison line and the ring of a moved photo start from).
        if let recorded = photo.coordinate, !(recorded.latitude == 0 && recorded.longitude == 0) {
            properties["recordedLatitude"] = .double(recorded.latitude); properties["recordedLongitude"] = .double(recorded.longitude)
        }
        return .object([
            "type": .string("Feature"),
            "geometry": .object(["type": .string("Point"), "coordinates": position(coordinate)]),
            "properties": .object(properties),
        ])
    }

    static func collection(_ features: [JSONValue]) -> JSONValue {
        .object(["type": .string("FeatureCollection"), "features": .array(features)])
    }

    static func position(_ coordinate: GeoCoordinate) -> JSONValue {
        .array([.double(coordinate.longitude), .double(coordinate.latitude)])
    }

    static func positions(_ line: [GeoCoordinate]) -> JSONValue { .array(line.map(position)) }

    /// `ISO8601DateFormatter` output (UTC, whole seconds, "Z"), worked out by hand: a formatter made for each photo cost most of a 20,000-photo trip's map.
    static func iso(_ date: Date) -> String {
        let seconds = date.timeIntervalSince1970
        guard seconds.isFinite, abs(seconds) < 1e11 else { return ISO8601DateFormatter().string(from: date) }
        let whole = Int(seconds.rounded(.down))
        var days = whole / 86_400, rest = whole % 86_400
        if rest < 0 { rest += 86_400; days -= 1 }
        // Civil date from days since 1970-01-01 (Howard Hinnant's algorithm).
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * mp + 2) / 5 + 1
        let month = mp < 10 ? mp + 3 : mp - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        guard (1...9999).contains(year) else { return ISO8601DateFormatter().string(from: date) }
        func two(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }
        let y = String(year)
        return String(repeating: "0", count: max(0, 4 - y.count)) + y + "-" + two(month) + "-" + two(day) + "T"
            + two(rest / 3600) + ":" + two(rest % 3600 / 60) + ":" + two(rest % 60) + "Z"
    }

    /// [west, south, east, north] around the coordinates, or nil when there are none.
    static func bounds(_ coordinates: [GeoCoordinate]) -> [Double]? {
        guard let first = coordinates.first else { return nil }
        var west = first.longitude, east = first.longitude, south = first.latitude, north = first.latitude
        for coordinate in coordinates.dropFirst() {
            west = min(west, coordinate.longitude); east = max(east, coordinate.longitude)
            south = min(south, coordinate.latitude); north = max(north, coordinate.latitude)
        }
        return [west, south, east, north]
    }
}
