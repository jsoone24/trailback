import Foundation

/// Counts for the lines that already describe a trip: its title line, each day's header and the day
/// strip. Deterministic, from the trip's photos alone, and computed off the main thread by the caller.
///
/// Distance is a lower bound: the great-circle length between time-ordered photo positions, joined the
/// way the map joins them (`RecallConnectorBuilder`) and leaving out every link it draws as unknown. A
/// route drawn on screen (a road match, a recorded track) is never measured, so the figure does not
/// change from one run of the directions to the next.
public struct TripStatistics: Equatable, Sendable {
    public struct Day: Equatable, Sendable, Identifiable {
        public let id: String
        public let number: Int
        public let photoCount: Int
        /// The day's first and last photo times; nil for a day without a timed photo. A photo the owner put
        /// in another day leaves its capture day's times and gives none to the day it went to.
        public let firstPhoto: Date?
        public let lastPhoto: Date?
        /// Metres of links that start on this day.
        public let meters: Double
    }
    /// A stretch of time the owner saved one mode for.
    public struct SavedMode: Equatable, Sendable {
        public let interval: DateInterval
        public let mode: TravelMode
        public init(interval: DateInterval, mode: TravelMode) { self.interval = interval; self.mode = mode }
    }
    /// How many days have the owner's writing, of the days there is something to write about.
    public struct Writing: Equatable, Sendable {
        public let written: Int
        public let of: Int
        /// The first day with photos and no writing yet.
        public let firstUnwrittenDayID: String?
    }

    public let days: [Day]
    /// All the trip's photos given, with or without a time.
    public let photoCount: Int
    public let meters: Double
    /// Metres by the owner's saved mode, `.flight` for links the map draws as a flight, and `.unknown`
    /// for the rest: links in photo order with no saved mode.
    public let metersByMode: [TravelMode: Double]

    public var dayCount: Int { days.count }
    /// The day with the most photos; the earliest of equals. Nil when no day has a photo.
    public var busiestDay: Day? {
        days.reduce(nil as Day?) { best, day in
            day.photoCount > (best?.photoCount ?? 0) ? day : best
        }
    }
    public func day(_ id: String) -> Day? { days.first { $0.id == id } }

    /// - Parameters:
    ///   - photos: the trip's photos as shown (photos the owner set aside already left out).
    ///   - days: the trip's days, in order.
    ///   - savedModes: modes the owner saved for hops; a saved flight is a flight whatever its speed.
    ///   - infersFlights: false on a trip the owner says had no flight.
    ///   - grounded: the days the owner says had no flight (`TripWorkspace.flightlessDays`).
    ///   - placements: photo → the day the owner put it in (`PhotoDayPlacements`); a photo counts in that day.
    ///   - airports: the trip's airports, as the map has them: a short flight between two of them, and the
    ///     ground leg of a flight to its airport, count as the map draws them.
    public init(photos: [TripPhotoMoment], days: [TripRecallDay], savedModes: [SavedMode] = [], infersFlights: Bool = true,
                grounded: [DateInterval] = [], placements: [UUID: String] = [:], airports: FlightAirports? = nil) {
        let counts = PhotoDayPlacements.photoCounts(photos, days: days, placements: placements)
        let dayIDs = Set(days.map(\.id))
        var first: [Int: Date] = [:], last: [Int: Date] = [:]
        for photo in photos {
            guard let time = photo.time, placements[photo.id].map({ !dayIDs.contains($0) }) ?? true else { continue }
            guard let index = TripRecallDay.index(containing: time, in: days) else { continue }
            if first[index].map({ time < $0 }) ?? true { first[index] = time }
            if last[index].map({ time > $0 }) ?? true { last[index] = time }
        }
        let points = photos.compactMap { photo -> RecallConnectorBuilder.Point? in
            guard let time = photo.time, let coordinate = photo.coordinate, !coordinate.isNullIsland else { return nil }
            return .init(time: time, coordinate: coordinate, pinned: photo.locationBasis == .humanAnchor)
        }
        let flights = savedModes.filter { $0.mode == .flight }.map(\.interval)
        let links = RecallConnectorBuilder.connectors(points: points, flights: flights, covered: [], infersFlights: infersFlights, grounded: grounded,
            airports: airports)
        var dayMeters: [Int: Double] = [:], byMode: [TravelMode: Double] = [:], total = 0.0
        for link in links where link.kind != .unknown {
            for (from, to) in zip(link.waypoints, link.waypoints.dropFirst()) {
                let meters = GeoMath.distance(from.coordinate, to.coordinate)
                guard meters.isFinite, meters > 0 else { continue }
                let middle = from.time.addingTimeInterval(to.time.timeIntervalSince(from.time) / 2)
                let mode: TravelMode = link.kind == .flight ? .flight
                    : savedModes.last(where: { $0.interval.start <= middle && middle <= $0.interval.end })?.mode ?? .unknown
                byMode[mode, default: 0] += meters
                total += meters
                if let index = TripRecallDay.index(containing: from.time, in: days) { dayMeters[index, default: 0] += meters }
            }
        }
        self.days = days.enumerated().map { index, day in
            Day(id: day.id, number: day.number, photoCount: counts[day.id] ?? 0, firstPhoto: first[index], lastPhoto: last[index],
                meters: dayMeters[index] ?? 0)
        }
        photoCount = photos.count
        meters = total
        metersByMode = byMode
    }

    /// Days written of the days with photos or writing. Cheap: it runs as the owner writes.
    public static func writing(days: [TripRecallDay], photoCounts: [String: Int], writtenDayIDs: Set<String>) -> Writing {
        var written = 0, of = 0
        var firstUnwritten: String?
        for day in days {
            let hasPhotos = (photoCounts[day.id] ?? 0) > 0, isWritten = writtenDayIDs.contains(day.id)
            guard hasPhotos || isWritten else { continue }
            of += 1
            if isWritten { written += 1 } else if firstUnwritten == nil { firstUnwritten = day.id }
        }
        return Writing(written: written, of: of, firstUnwrittenDayID: firstUnwritten)
    }

    /// Calendar days from `start` to `end` in the trip's zone, both counted; nil for an unusable range.
    /// Constant time, for a list of trips.
    public static func dayCount(start: Date, end: Date, timeZoneID: String) -> Int? {
        dayCount(start: start, startZoneID: timeZoneID, end: end, endZoneID: timeZoneID)
    }

    /// The dates from `start`'s in `startZoneID` to `end`'s in `endZoneID`, both counted: a trip whose
    /// last date was picked where it ended (`TripPeriodDays.period`) counts that date once.
    public static func dayCount(start: Date, startZoneID: String, end: Date, endZoneID: String) -> Int? {
        guard let first = TimeZone(identifier: startZoneID), let last = TimeZone(identifier: endZoneID), start <= end else { return nil }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = first
        let from = calendar.dateComponents([.year, .month, .day], from: start)
        calendar.timeZone = last
        let to = calendar.dateComponents([.year, .month, .day], from: end)
        calendar.timeZone = .gmt
        guard let a = calendar.date(from: from), let b = calendar.date(from: to),
              let days = calendar.dateComponents([.day], from: a, to: b).day, days >= 0 else { return nil }
        return days + 1
    }

    /// "38 km 이상", "12,300 km 이상": the lower bound rounded down to three figures, so the one hedge
    /// stays true. Nil under 1 km, which says nothing about a trip.
    public static func distanceText(_ meters: Double) -> String? {
        guard meters.isFinite, meters >= 1_000 else { return nil }
        let km = meters / 1_000
        guard km >= 10 else { return String(localized: "\(String(format: "%.1f", (km * 10).rounded(.down) / 10)) km 이상") }
        var step = 1.0
        while km >= step * 1_000 { step *= 10 }
        return String(localized: "\(String(describing: grouped(Int((km / step).rounded(.down) * step)))) km 이상")
    }

    /// "1,900" with a comma every three digits, whatever the locale.
    public static func grouped(_ value: Int) -> String {
        let digits = String(abs(value))
        var result = ""
        for (index, character) in digits.enumerated() {
            if index > 0, (digits.count - index) % 3 == 0 { result.append(",") }
            result.append(character)
        }
        return value < 0 ? "-" + result : result
    }
}

public extension TripStatistics {
    /// The analysis's hops with the mode the owner saved for them, in force now. `reviews` are the
    /// analysis's reviews by move (`candidateID`).
    static func savedModes(_ workspace: TripWorkspace, reviews: [UUID: [TripReviewRevision]]) -> [SavedMode] {
        guard let analysis = workspace.analysis else { return [] }
        return analysis.movements.compactMap { movement in
            guard movement.end >= movement.start, let own = reviews[movement.id],
                  let mode = HopModeHistory(reviews: own, candidateID: movement.id, analysisID: analysis.id).current else { return nil }
            return .init(interval: DateInterval(start: movement.start, end: movement.end), mode: mode)
        }
    }

    /// A trip's counts as its heading and the itinerary show them, made the same on every screen: the
    /// photos less those the owner hid as off the route, the modes the owner saved, the days photos were put in.
    init(workspace: TripWorkspace, days: [TripRecallDay], reviews: [UUID: [TripReviewRevision]], hidden: Set<UUID>,
         placements: [UUID: String], airports: FlightAirports?) {
        self.init(photos: workspace.photos.filter { !hidden.contains($0.id) }, days: days, savedModes: Self.savedModes(workspace, reviews: reviews),
                  infersFlights: !workspace.unusedModes.contains(.flight), grounded: workspace.flightlessDays, placements: placements,
                  airports: airports)
    }
}
