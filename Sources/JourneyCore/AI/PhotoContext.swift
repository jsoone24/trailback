import Foundation

/// Where the sun stood, from the instant (UTC) and the position alone: NOAA's solar position
/// formula, good to well under a degree. It does not depend on any clock's time zone.
public enum SunPosition {
    /// Degrees above the horizon; negative below it.
    public static func elevation(at time: Date, _ coordinate: GeoCoordinate) -> Double {
        func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }
        func degrees(_ radians: Double) -> Double { radians * 180 / .pi }
        let seconds = time.timeIntervalSince1970
        let century = (seconds / 86_400 + 2_440_587.5 - 2_451_545) / 36_525
        let meanLongitude = (280.46646 + century * (36_000.76983 + 0.0003032 * century)).truncatingRemainder(dividingBy: 360)
        let anomaly = radians(357.52911 + century * (35_999.05029 - 0.0001537 * century))
        let eccentricity = 0.016708634 - century * (0.000042037 + 0.0000001267 * century)
        let centre = sin(anomaly) * (1.914602 - century * (0.004817 + 0.000014 * century))
            + sin(2 * anomaly) * (0.019993 - 0.000101 * century) + sin(3 * anomaly) * 0.000289
        let node = radians(125.04 - 1_934.136 * century)
        let apparent = meanLongitude + centre - 0.00569 - 0.00478 * sin(node)
        let obliquity = 23 + (26 + (21.448 - century * (46.815 + century * (0.00059 - century * 0.001813))) / 60) / 60 + 0.00256 * cos(node)
        let declination = asin(sin(radians(obliquity)) * sin(radians(apparent)))
        let y = pow(tan(radians(obliquity / 2)), 2), l0 = radians(meanLongitude)
        let equation = 4 * degrees(y * sin(2 * l0) - 2 * eccentricity * sin(anomaly) + 4 * eccentricity * y * sin(anomaly) * cos(2 * l0)
            - 0.5 * y * y * sin(4 * l0) - 1.25 * eccentricity * eccentricity * sin(2 * anomaly))
        let minutes = (seconds.truncatingRemainder(dividingBy: 86_400) + 86_400).truncatingRemainder(dividingBy: 86_400) / 60
        var solarTime = (minutes + equation + 4 * coordinate.longitude).truncatingRemainder(dividingBy: 1_440)
        if solarTime < 0 { solarTime += 1_440 }
        let hourAngle = radians(solarTime / 4 - 180)
        let latitude = radians(coordinate.latitude)
        let cosZenith = sin(latitude) * sin(declination) + cos(latitude) * cos(declination) * cos(hourAngle)
        return 90 - degrees(acos(max(-1, min(1, cosZenith))))
    }
}

/// What the app already knows around one photo, worked out from data in memory and nothing else:
/// its local time and the sun then, where it is held to be and what is there, how the traveller was
/// moving before and after, and the photos just before and after. It is what a question to the local
/// model may carry as context; every value is computed here, deterministically, and none comes from a model.
public struct PhotoContext: Equatable, Sendable {
    /// Which parts of the context a question sends.
    public struct Fields: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let time = Fields(rawValue: 1), sun = Fields(rawValue: 2), position = Fields(rawValue: 4)
        public static let places = Fields(rawValue: 8), route = Fields(rawValue: 16), neighbours = Fields(rawValue: 32)
        /// The neighbours' stored scenes. They are themselves model readings, so few questions send them.
        public static let neighbourScenes = Fields(rawValue: 64)
        static let named: [(Fields, String)] = [(.time, "time"), (.sun, "sun"), (.position, "position"), (.places, "places"),
            (.route, "route"), (.neighbours, "neighbours"), (.neighbourScenes, "neighbourScenes")]
        public var names: [String] { Self.named.filter { contains($0.0) }.map(\.1) }
        public static let all: Fields = [.time, .sun, .position, .places, .route, .neighbours, .neighbourScenes]
    }

    public enum Sun: String, Codable, Sendable {
        case daylight, twilight, night
        /// Above the horizon is daylight; down to 6° below, twilight; lower, night.
        public init(elevation: Double) { self = elevation >= 0 ? .daylight : elevation >= -6 ? .twilight : .night }
    }

    public enum ZoneConfidence: String, Sendable {
        /// One zone for the whole day.
        case single
        /// The day crosses a time-zone change.
        case transitionDay
        /// The photo has no position, so the zone is the day's.
        case noPosition
        /// The photo falls on none of the trip's days.
        case noDay
    }

    public struct Time: Equatable, Sendable {
        public let utc: Date
        public let zoneID: String
        /// "Tue 14:05", in `zoneID`.
        public let localText: String
        public let dayNumber: Int?
        public let sun: Sun?
        public let sunElevation: Double?
        public let zoneConfidence: ZoneConfidence
    }

    public struct PlaceRef: Equatable, Sendable {
        public let key: Int64
        public let name: String
        public let kind: OfflinePlaceClass
        public init(key: Int64, name: String, kind: OfflinePlaceClass) { self.key = key; self.name = name; self.kind = kind }
    }

    /// What the place store says about a point.
    public struct PlaceLookup: Equatable, Sendable {
        public var places: [PlaceRef]
        public var airport: String?
        public var station: String?
        public var settlement: String?
        public init(places: [PlaceRef] = [], airport: String? = nil, station: String? = nil, settlement: String? = nil) {
            self.places = places; self.airport = airport; self.station = station; self.settlement = settlement
        }
        public var text: String {
            var bits: [String] = []
            if let airport { bits.append("inside airport \(airport)") }
            if let station { bits.append("by station \(station)") }
            if let place = places.first { bits.append("\(place.name) (\(place.kind.words))") }
            if let settlement, settlement != places.first?.name { bits.append(settlement) }
            return String(bits.prefix(3).joined(separator: ", ").prefix(120))
        }
    }

    public struct Position: Equatable, Sendable {
        public enum Source: String, Sendable { case gps, owner, estimate, none }
        public let source: Source
        /// Never sent to the model: questions carry names and distances, not coordinates.
        public let coordinate: GeoCoordinate?
        public let accuracyMeters: Double?
        public let lookup: PlaceLookup?
        /// A place store was asked about this point: without one, `airport` nil says nothing.
        public let placesChecked: Bool
        public var places: [PlaceRef] { lookup?.places ?? [] }
        public var airport: String? { lookup?.airport }
        public var station: String? { lookup?.station }
        public var settlement: String? { lookup?.settlement }
    }

    public struct Hop: Equatable, Sendable {
        public let meters: Double
        public let seconds: Double
        public var kmh: Double { seconds > 0 ? meters / seconds * 3.6 : 0 }
        /// The mode of the move the photo falls in, as the analysis has it.
        public let mode: TravelMode?
    }

    public struct Route: Equatable, Sendable {
        /// From the nearest trusted position at least 30 s before, and to the nearest at least 30 s after.
        public let before: Hop?
        public let after: Hop?
        /// The time falls in a flight (a flight move, a given flight window, or a hop at airliner speed).
        public let inFlightWindow: Bool
    }

    public struct Neighbour: Equatable, Sendable {
        public let photoID: UUID
        /// Negative before the photo.
        public let offsetSeconds: Double
        /// From this photo's held position, when both have one.
        public let meters: Double?
        public let place: String?
        public let scene: String?
        public let sameDevice: Bool
    }

    public let photoID: UUID
    public let time: Time
    public let position: Position
    public let route: Route
    /// Nearest first; three at most on each side, photos within 20 s of one already chosen left out.
    public let before: [Neighbour]
    public let after: [Neighbour]

    /// The context of one photo. `places` answers what is at a point (nil without a place store);
    /// `devices` names each photo's camera; `hidden` are photos whose positions are left out, the
    /// photo itself included when its own position is in doubt. The neighbours' places are looked up
    /// only when `fields` sends them. Nil when the photo has no time.
    public static func build(photoID: UUID, workspace: TripWorkspace, days: [TripRecallDay],
        places: ((GeoCoordinate) -> PlaceLookup?)? = nil, scenes: [UUID: String] = [:], devices: [UUID: String] = [:],
        flightWindows: [DateInterval] = [], hidden: Set<UUID> = [], fields: Fields = .all) -> PhotoContext? {
        Timeline(workspace: workspace, days: days, places: places, scenes: scenes, devices: devices,
            flightWindows: flightWindows, hidden: hidden).context(photoID, fields: fields)
    }

    /// The same for many photos, sorting the trip once.
    public static func build(photoIDs: [UUID], workspace: TripWorkspace, days: [TripRecallDay],
        places: ((GeoCoordinate) -> PlaceLookup?)? = nil, scenes: [UUID: String] = [:], devices: [UUID: String] = [:],
        flightWindows: [DateInterval] = [], hidden: Set<UUID> = [], fields: Fields = .all) -> [UUID: PhotoContext] {
        let timeline = Timeline(workspace: workspace, days: days, places: places, scenes: scenes, devices: devices,
            flightWindows: flightWindows, hidden: hidden)
        return timeline.contexts(photoIDs, fields: fields)
    }

    // MARK: Text

    /// The context as short English lines, only the parts in `fields`, 1,200 characters at most.
    public func lines(_ fields: Fields) -> [String] {
        var lines: [String] = []
        if fields.contains(.time) {
            var line = "Time: \(time.localText) local (\(time.zoneID))" + (time.dayNumber.map { ", day \($0) of the trip" } ?? "") + "."
            if time.zoneConfidence == .transitionDay { line += " The time zone changes on this day." }
            lines.append(line)
        }
        if fields.contains(.sun), let sun = time.sun, let elevation = time.sunElevation {
            lines.append("Sun at that time and place: \(sun.rawValue) (elevation \(Int(elevation.rounded()))°).")
        }
        if fields.contains(.position) {
            let source = ["gps": "recorded GPS", "owner": "set by the traveller", "estimate": "estimated from the photos around it"][position.source.rawValue]
            if let source {
                var line = "Position held for this photo (\(source))"
                if fields.contains(.places), let text = position.lookup?.text, !text.isEmpty { line += ": \(text)" }
                if let accuracy = position.accuracyMeters, accuracy >= 100 { line += ", the device gave an error of \(Self.distance(accuracy))" }
                lines.append(line + ".")
            } else { lines.append("No position is known for this photo.") }
        }
        if fields.contains(.route) {
            for (word, hop) in [("before", route.before), ("after", route.after)] {
                guard let hop else { continue }
                lines.append("Movement \(word) it: \(Self.distance(hop.meters)) in \(Self.duration(hop.seconds)) (\(Int(hop.kmh.rounded())) km/h)"
                    + (hop.mode.map { ", route mode \($0.rawValue)" } ?? "") + ".")
            }
            lines.append(route.inFlightWindow ? "This time falls within a flight." : "This time is not within any flight known to the app.")
        }
        if fields.contains(.neighbours) {
            for (word, items) in [("before", before), ("after", after)] {
                for item in items {
                    let place = fields.contains(.places) ? item.place.map { String($0.prefix(80)) } : nil
                    var line = "Photo \(Self.duration(abs(item.offsetSeconds))) \(word)" + (place.map { ": \($0)" } ?? "")
                    if fields.contains(.neighbourScenes), let scene = item.scene { line += "; scene \(scene)" }
                    if let meters = item.meters { line += "; \(Self.distance(meters)) away" }
                    if item.sameDevice { line += "; same camera" }
                    lines.append(line + ".")
                }
            }
        }
        var total = 0
        return lines.filter { total += $0.count + 1; return total <= 1_200 }
    }

    /// Another photo sent with a question, in one line against image 1 (`base`): when it was taken
    /// from it, and the parts of `fields` that describe it alone (how far from image 1 only with
    /// `.position`). Empty when nothing is to be said.
    public func line(against base: PhotoContext?, fields: Fields) -> String {
        var bits: [String] = []
        if let base {
            let offset = time.utc.timeIntervalSince(base.time.utc)
            bits.append(abs(offset) < 30 ? "taken at about the same time as image 1"
                : "taken \(Self.duration(offset)) \(offset < 0 ? "before" : "after") image 1")
        }
        if fields.contains(.time) { bits.append("\(time.localText) local") }
        if fields.contains(.sun), let sun = time.sun { bits.append("sun: \(sun.rawValue)") }
        if fields.contains(.position) {
            if let base, let here = position.coordinate, let there = base.position.coordinate {
                bits.append("\(Self.distance(GeoMath.distance(here, there))) from image 1")
            }
            if fields.contains(.places), let text = position.lookup?.text, !text.isEmpty { bits.append("at \(text)") }
        }
        if fields.contains(.route) {
            if let fastest = [route.before, route.after].compactMap({ $0 }).max(by: { $0.kmh < $1.kmh }) {
                bits.append("moving \(Int(fastest.kmh.rounded())) km/h around it")
            }
            if route.inFlightWindow { bits.append("within a flight") }
        }
        return String(bits.joined(separator: "; ").prefix(300))
    }

    static func distance(_ meters: Double) -> String {
        meters >= 1_000 ? String(format: "%.1f km", meters / 1_000) : "\(Int(meters.rounded())) m"
    }
    static func duration(_ seconds: Double) -> String {
        let seconds = abs(seconds)
        if seconds >= 5_400 { return String(format: "%.1f h", seconds / 3_600) }
        if seconds >= 90 { return "\(Int((seconds / 60).rounded())) min" }
        return "\(Int(seconds.rounded())) s"
    }
}

extension OfflinePlaceClass {
    /// "place of worship", for a prompt.
    var words: String {
        String(describing: self).reduce(into: "") { text, letter in
            if letter.isUppercase { text += " " + letter.lowercased() } else { text.append(letter) }
        }
    }
}

extension PhotoContext.PlaceLookup {
    /// What a place store says about a point: the place it is in, the airport whose footprint holds
    /// it, the nearest station within 150 m, and the town around it. Nil when the store has nothing.
    public static func reading(_ reader: OfflinePlaceStore.Reader, at coordinate: GeoCoordinate) -> Self? {
        let point = E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude)
        var lookup = Self()
        if let name = try? reader.placeName(at: coordinate) {
            lookup.places = [.init(key: name.key, name: name.name, kind: name.placeClass)]
            lookup.settlement = name.settlement
        }
        let box = OfflinePlaceGeometry.box(around: point, metres: 50)
        if let airport = (try? reader.airports(in: box))?.first(where: { $0.footprint.map { OfflinePlaceGeometry.contains($0, point) } ?? false }) {
            lookup.airport = airport.names.preferred(["en", "ko"]) ?? airport.iata ?? airport.icao
        }
        if let stop = (try? reader.stops(near: coordinate, radius: 150, modes: .rail))?.first {
            lookup.station = stop.names.preferred(["en", "ko"])
        }
        return lookup == Self() ? nil : lookup
    }
}

/// What one job's questions take their context from: the trip as it stands, its days, the place store,
/// each photo's camera, the photos whose positions are left out (a held GPS fix) and the scenes kept.
/// Built once for a job; every question of the job builds its photos' contexts from it.
public struct LocalAIContextSource {
    public let workspace: TripWorkspace
    public let days: [TripRecallDay]
    /// The days are the trip's own (one time zone), the chronology not being at hand: local times are then
    /// left out of every context, since a trip across zones would give wrong ones. Sun and place stand.
    public let daysAreFallback: Bool
    let lookup: ((GeoCoordinate) -> PhotoContext.PlaceLookup?)?
    let devices: [UUID: String]
    let hidden: Set<UUID>
    let scenes: [UUID: String]
    /// The trip in time order, sorted once for every question of the job.
    private let timeline: Timeline

    /// `lookupSideBySide`: `lookup` may be asked from several threads at once.
    public init(workspace: TripWorkspace, days: [TripRecallDay], lookup: ((GeoCoordinate) -> PhotoContext.PlaceLookup?)? = nil,
                devices: [UUID: String] = [:], hidden: Set<UUID> = [], scenes: [UUID: String] = [:], lookupSideBySide: Bool = false) {
        self.workspace = workspace
        let fallback = days.isEmpty ? (try? TripRecallDay.days(for: workspace.revision.trip)) ?? [] : []
        self.days = days.isEmpty ? fallback : days; daysAreFallback = days.isEmpty
        self.lookup = lookup; self.devices = devices; self.hidden = hidden; self.scenes = scenes
        timeline = Timeline(workspace: workspace, days: self.days, places: lookup, scenes: scenes, devices: devices, flightWindows: [],
                            hidden: hidden, placesSideBySide: lookupSideBySide)
    }

    /// `wanted` as far as these days allow it.
    public func fields(_ wanted: PhotoContext.Fields) -> PhotoContext.Fields { daysAreFallback ? wanted.subtracting(.time) : wanted }

    /// One photo's context with `fields`; `hiding` leaves out more positions (the photo's own, when it is what is asked about).
    public func context(_ id: UUID, fields: PhotoContext.Fields, hiding: Set<UUID> = []) -> PhotoContext? {
        // More positions left out: a timeline of their own (rare: the sign reading's photos without a trusted position).
        guard hiding.isSubset(of: hidden) else {
            return PhotoContext.build(photoID: id, workspace: workspace, days: days, places: lookup, scenes: scenes, devices: devices,
                hidden: hidden.union(hiding), fields: self.fields(fields))
        }
        return timeline.context(id, fields: self.fields(fields))
    }

    public func contexts(_ ids: [UUID], fields: PhotoContext.Fields) -> [UUID: PhotoContext] {
        timeline.contexts(ids, fields: self.fields(fields))
    }
}

extension PhotoContext {
    /// `time` as an en_US_POSIX `DateFormatter` writes it with "EEE HH:mm" in `zone` ("Tue 09:05"),
    /// from the zone's offset at that moment. A formatter made for every photo takes a lock inside ICU
    /// that the photos worked out side by side would wait on.
    static func weekdayAndTime(_ time: Date, in zone: TimeZone) -> String {
        let local = Int64((time.timeIntervalSince1970).rounded(.down)) + Int64(zone.secondsFromGMT(for: time))
        let day = local >= 0 ? local / 86_400 : (local - 86_399) / 86_400
        let seconds = local - day * 86_400
        // 1 January 1970 was a Thursday.
        let weekday = ["Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed"][Int(((day % 7) + 7) % 7)]
        let hour = seconds / 3_600, minute = seconds % 3_600 / 60
        return weekday + " " + (hour < 10 ? "0" : "") + String(hour) + ":" + (minute < 10 ? "0" : "") + String(minute)
    }
}

/// The trip's photos in time order, built once for many contexts.
private struct Timeline {
    struct Fix { let time: Date; let coordinate: GeoCoordinate; let photoID: UUID? }
    let workspace: TripWorkspace
    let days: [TripRecallDay]
    let places: ((GeoCoordinate) -> PhotoContext.PlaceLookup?)?
    /// `places` may be asked from several threads at once (a lookup with a reader per thread).
    let placesSideBySide: Bool
    let scenes: [UUID: String]
    let devices: [UUID: String]
    let flightWindows: [DateInterval]
    let hidden: Set<UUID>
    let timed: [TripPhotoMoment]
    let index: [UUID: Int]
    /// Trusted positions in time order: photos not hidden and the recorded track.
    let fixes: [Fix]
    let accuracy: [UUID: Double]

    init(workspace: TripWorkspace, days: [TripRecallDay], places: ((GeoCoordinate) -> PhotoContext.PlaceLookup?)?,
         scenes: [UUID: String], devices: [UUID: String], flightWindows: [DateInterval], hidden: Set<UUID>, placesSideBySide: Bool = false) {
        self.workspace = workspace; self.days = days; self.places = places; self.placesSideBySide = placesSideBySide
        self.scenes = scenes; self.devices = devices
        self.hidden = hidden
        let flights = workspace.analysis?.movements.filter { $0.modeAlternatives.first == .flight && $0.end > $0.start }
            .map { DateInterval(start: $0.start, end: $0.end) } ?? []
        self.flightWindows = flightWindows + flights
        timed = workspace.photos.filter { $0.time != nil }.sorted { $0.time! == $1.time! ? $0.id.uuidString < $1.id.uuidString : $0.time! < $1.time! }
        index = Dictionary(timed.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        var fixes = timed.compactMap { photo -> Fix? in
            guard !hidden.contains(photo.id), photo.locationBasis != .unknown, let time = photo.time, let coordinate = photo.coordinate else { return nil }
            return Fix(time: time, coordinate: coordinate, photoID: photo.id)
        }
        fixes += workspace.observations.filter { $0.origin.isTrackEvidence }.map { Fix(time: $0.timestamp, coordinate: $0.coordinate, photoID: nil) }
        self.fixes = fixes.sorted { $0.time < $1.time }
        var accuracy: [UUID: Double] = [:]
        for observation in workspace.observations where observation.origin == .photoGPS {
            let parts = observation.sourcePath.split(separator: "/")
            if parts.count >= 2, let id = UUID(uuidString: String(parts[1])), let meters = observation.accuracyMeters { accuracy[id] = meters }
        }
        self.accuracy = accuracy
    }

    /// The contexts of `ids`, as one `context` after another gives them (a later id stands over an
    /// earlier one). The timeline holds nothing that changes: without a place lookup (the caller's,
    /// which need not be safe to call from several threads at once), or with one that is, the photos
    /// are worked out side by side.
    func contexts(_ ids: [UUID], fields: PhotoContext.Fields) -> [UUID: PhotoContext] {
        let inTurn = { ids.map { context($0, fields: fields) } }
        let found = places != nil && !placesSideBySide ? inTurn()
            : ((try? ParallelWork.orderedMap(Database.decodingParts(ids.count, perPart: 64), observesTask: false) { range in
                ids[range].map { context($0, fields: fields) }
            }.flatMap { $0 }) ?? inTurn())
        var result: [UUID: PhotoContext] = [:]
        for (id, context) in zip(ids, found) { result[id] = context }
        return result
    }

    /// The first fix at or after `time`.
    func firstFix(atOrAfter time: Date) -> Int {
        var low = 0, high = fixes.count
        while low < high { let middle = (low + high) / 2; if fixes[middle].time < time { low = middle + 1 } else { high = middle } }
        return low
    }

    func lookup(_ coordinate: GeoCoordinate) -> PhotoContext.PlaceLookup? { places?(coordinate) }

    /// The context of one photo, with the parts `fields` names (the neighbours and their places only when sent).
    func context(_ id: UUID, fields: PhotoContext.Fields) -> PhotoContext? {
        guard let i = index[id], let time = timed[i].time else { return nil }
        let photo = timed[i]
        // Where the photo is held to be.
        var source: PhotoContext.Position.Source = .none
        var coordinate: GeoCoordinate?
        if !hidden.contains(id), let own = photo.coordinate {
            coordinate = own
            switch photo.locationBasis {
            case .embedded: source = .gps
            case .humanAnchor: source = .owner
            case .reviewedEstimate, .unknown: source = .estimate
            }
        } else {
            let next = firstFix(atOrAfter: time)
            let after = fixes[next...].first { $0.photoID != id }, before = fixes[..<next].last { $0.photoID != id }
            if let before, let after, after.time.timeIntervalSince(before.time) <= 3 * 3_600 {
                let span = after.time.timeIntervalSince(before.time), share = span > 0 ? time.timeIntervalSince(before.time) / span : 0
                coordinate = try? GeoCoordinate(latitude: before.coordinate.latitude + share * (after.coordinate.latitude - before.coordinate.latitude),
                    longitude: before.coordinate.longitude + share * (after.coordinate.longitude - before.coordinate.longitude))
            } else if let near = [before, after].compactMap({ $0 }).min(by: { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }),
                      abs(near.time.timeIntervalSince(time)) <= 30 * 60 {
                coordinate = near.coordinate
            }
            if coordinate != nil { source = .estimate }
        }
        // The place store is asked only when the names are sent: a lookup is the slow part of a context.
        let asksPlaces = fields.contains(.places) && places != nil
        let position = PhotoContext.Position(source: source, coordinate: coordinate, accuracyMeters: hidden.contains(id) ? nil : accuracy[id],
            lookup: asksPlaces ? coordinate.flatMap(lookup) : nil, placesChecked: coordinate != nil && asksPlaces)

        // Local time from the day the chronology put the photo on.
        let trip = workspace.revision.trip
        let day = days.first { $0.contains(time) }
        let zoneID = day?.timeZoneID(at: time, fallback: trip.timeZoneID) ?? trip.timeZoneID
        let zone = TimeZone(identifier: zoneID) ?? .gmt
        let elevation = coordinate.map { SunPosition.elevation(at: time, $0) }
        let confidence: PhotoContext.ZoneConfidence = day == nil ? .noDay : coordinate == nil ? .noPosition : (day?.transitions.isEmpty == false ? .transitionDay : .single)
        let timeContext = PhotoContext.Time(utc: time, zoneID: zoneID, localText: PhotoContext.weekdayAndTime(time, in: zone),
            dayNumber: day?.number, sun: elevation.map(PhotoContext.Sun.init(elevation:)), sunElevation: elevation, zoneConfidence: confidence)

        // Movement on each side, from the nearest trusted position at least 30 s away (3 h at most).
        let mode = workspace.analysis?.movements.first { $0.start <= time && time <= $0.end }?.modeAlternatives.first
        func hop(_ fix: Fix?) -> PhotoContext.Hop? {
            guard let fix, let coordinate else { return nil }
            let seconds = abs(fix.time.timeIntervalSince(time))
            guard seconds >= 30, seconds <= 3 * 3_600 else { return nil }
            return .init(meters: GeoMath.distance(coordinate, fix.coordinate), seconds: seconds, mode: mode)
        }
        let next = firstFix(atOrAfter: time)
        let before = hop(fixes[..<next].last { $0.photoID != id && time.timeIntervalSince($0.time) >= 30 })
        let after = hop(fixes[next...].first { $0.photoID != id && $0.time.timeIntervalSince(time) >= 30 })
        let flying = flightWindows.contains { $0.contains(time) } || [before, after].contains { ($0?.kmh ?? 0) >= 250 }
        let route = PhotoContext.Route(before: before, after: after, inFlightWindow: flying)

        // The photos around it, their places looked up only when they are sent.
        let device = devices[id]
        guard fields.contains(.neighbours) else {
            return PhotoContext(photoID: id, time: timeContext, position: position, route: route, before: [], after: [])
        }
        let namesNeighbours = fields.contains(.places)
        func neighbours(step: Int) -> [PhotoContext.Neighbour] {
            var found: [PhotoContext.Neighbour] = [], j = i + step
            while j >= 0, j < timed.count, found.count < 3 {
                defer { j += step }
                let other = timed[j]
                guard let otherTime = other.time, !hidden.contains(other.id) else { continue }
                let offset = otherTime.timeIntervalSince(time)
                guard abs(offset) <= 6 * 3_600 else { break }
                guard !found.contains(where: { abs($0.offsetSeconds - offset) < 20 }) else { continue }
                var meters: Double?
                if let coordinate, let theirs = other.coordinate { meters = GeoMath.distance(coordinate, theirs) }
                found.append(.init(photoID: other.id, offsetSeconds: offset, meters: meters,
                    place: namesNeighbours ? other.coordinate.flatMap(lookup).map(\.text).flatMap { $0.isEmpty ? nil : $0 } : nil,
                    scene: scenes[other.id], sameDevice: device != nil && devices[other.id] == device))
            }
            return found
        }
        return PhotoContext(photoID: id, time: timeContext, position: position, route: route, before: neighbours(step: -1),
            after: neighbours(step: 1))
    }
}
