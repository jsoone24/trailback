import Foundation

/// The zone each device's clock showed, photo by photo, for photos whose file records no UTC offset.
///
/// A clock zone is what the device's clock was set to, not where the photo was taken: a phone follows
/// the network, a camera may stay on the time it was set to at home the whole trip. A device (a camera
/// model; a photo without one is a device of its own) keeps its zone until its clock is reset, so its
/// zones form a sequence that changes rarely. The sequence is chosen for all of a device's photos at
/// once, in the order of its clock (photos of one second by file path), by the least total cost (a
/// Viterbi pass). The zones it can choose from are only those something in the trip supports: an
/// embedded offset or a zone the owner set, a GPS time's offset, the zone of a fresh position or of a
/// recorded track, the trip's own zone, and for a device that does not follow the place, the offset at
/// which its photos stand where the traveller stood (a camera left on home time). The costs, in one unit:
///
/// - an embedded offset, a zone the owner set, or the photo's own GPS time (which is UTC) where the
///   difference falls within two minutes of a quarter hour some zone uses, fixes that photo's zone (any
///   other is impossible): what a photo observed is never outvoted by the photos around it;
/// - for a device whose own known offsets follow the zone of where they were taken (a phone on the
///   network): the zone of the photo's own fresh position, `placeCost` for any other; for its photos
///   without one, nothing for a zone the traveller's photos of known UTC were in at the moment it
///   gives, half of `routeCost` where they say nothing then but were in that zone in the hours
///   around, and `routeCost` for any other, so a zone the route contradicts never ties with one it
///   leaves open;
/// - for any photo with a fresh position: up to `routeCost` unless the moment a zone gives puts it
///   within reach (by the ground or a flight) of the photos of known UTC just before and after; the
///   route counts only where it confirms a zone, so a moment it says nothing about is no better than one
///   it rules out;
/// - a change of zone between two photos: `changeCost`, a little less the longer the gap between them
///   (a photo with no evidence of its own takes the zone of the device's nearest evidence, and where the
///   two sides differ the clock changed in the longest gap), except the trip zone's own daylight-saving
///   change; a change that makes the device's photos run backwards in UTC by more than ten minutes (east
///   by more hours than passed on its clock): `reverseCost`;
/// - the zone the rule gave the photo before: `previousCost` for any other, so a reading stays unless
///   evidence moves it, and a long run of readings does not move for one clock change less;
/// - the trip's own zone: `tripCost` for any other, so it decides only what nothing else does.
///
/// Around a flight between places of different zones, on which the rule has a device in both zones,
/// a device with a photo seen in a cabin in flight (the local model's scene, or an in-flight screen in
/// it) is read by its landing (`landingReadings`): before it the clock showed the departure's zone,
/// from it the arrival's, and a clock set back at landing interleaves the two in its own order. The
/// landing is the moment that leaves the fewest photos where their scene, light or in-flight screen
/// says they were not. A cabin the model alone saw, among photos minutes away on the same clock it saw
/// on the ground and none in a cabin, counts for nothing; a window whose clock shows a third zone (a
/// connection with no fix at its stop) is not read by one landing.
///
/// A position whose GPS time is not the capture's, or one fix repeated for ten minutes or more (a
/// photo in flight still carrying where the plane left), is stale: it sets no zone and places nothing.
/// No zone is taken from another camera's wall clock; other devices count only through moments in UTC.
public enum DeviceClockZones {
    public struct Photo: Sendable {
        public let id: UUID
        /// The camera model the photo records; none, or an empty one, is a device of its own.
        public let device: String?
        /// Breaks ties between photos recorded at the same second (the file's path).
        public let order: String
        /// The recorded wall-clock time read as if it were UTC, in seconds since 1970.
        public let wall: Double
        /// The offset (seconds east of UTC) already fixed: embedded in the file, or set by the owner.
        public let fixedOffset: Int?
        /// The EXIF GPS time, which is UTC, in seconds since 1970.
        public let gpsUTC: Double?
        public let position: GeoCoordinate?
        public let errorMeters: Double?
        /// Whether this rule sets the photo's zone (no offset of its own, nothing the owner decided).
        public let decides: Bool
        /// The offset this rule gave the photo before, if any.
        public let previousOffset: Int?
        /// Taken in an aircraft cabin in flight: the scene the local model read, or an in-flight
        /// screen in the photo (`FlightScreenText`).
        public let aboard: Bool
        /// Taken anywhere but in a cabin in flight, as the local model saw it.
        public let ground: Bool
        /// Seen in a cabin by the local model's scene alone: no in-flight screen or light says so too.
        public let sceneOnly: Bool
        /// Local times of day (seconds after midnight) an in-flight screen in the photo shows: the
        /// destination's, as a rule, so one counts only where it is the arrival's zone. One that is the
        /// photo's own clock (the origin's, as a rule) is left out: it says nothing the clock does not.
        public let screenLocalTimes: [Double]
        /// The time left to landing (seconds) an in-flight screen in the photo shows.
        public let screenRemaining: Double?
        /// The light the local model saw in the photo: daylight (true) or night (false).
        public let daylight: Bool?

        public init(id: UUID, device: String?, order: String, wall: Double, fixedOffset: Int?, gpsUTC: Double?,
                    position: GeoCoordinate?, errorMeters: Double?, decides: Bool, previousOffset: Int? = nil,
                    aboard: Bool = false, ground: Bool = false, screen: Bool = false, screenLocalTimes: [Double] = [],
                    screenRemaining: Double? = nil, daylight: Bool? = nil) {
            self.id = id; self.device = device; self.order = order; self.wall = wall; self.fixedOffset = fixedOffset
            self.gpsUTC = gpsUTC; self.position = position; self.errorMeters = errorMeters; self.decides = decides
            self.previousOffset = decides ? previousOffset : nil
            let screened = screen || !screenLocalTimes.isEmpty || screenRemaining != nil
            self.aboard = aboard || screened
            self.ground = ground && !self.aboard
            self.sceneOnly = aboard && !screened && daylight == nil
            self.screenLocalTimes = FlightScreenText(localTimes: screenLocalTimes)
                .beside(wall: wall, tolerance: DeviceClockZones.screenTolerance).localTimes
            self.screenRemaining = screenRemaining; self.daylight = daylight
        }
    }

    /// A recorded track point: a position at a known UTC moment.
    public struct Track: Sendable {
        public let time: Double
        public let position: GeoCoordinate
        public init(time: Double, position: GeoCoordinate) { self.time = time; self.position = position }
    }

    /// What chose a photo's zone, strongest first.
    public enum Evidence: String, Sendable {
        /// The photo's own GPS time.
        case gpsTime
        /// Where the photo was taken, for a device whose clock follows the place.
        case place
        /// Where the traveller was, at the moment this zone gives, before and after the photo.
        case route
        /// The same device's photos before and after, its clock unchanged between them.
        case device
        /// Nothing else: the trip's own zone.
        case tripZone
        /// Nothing else: the zone the rule read before, which nothing contradicts more than any other.
        case previous
        /// Taken aboard a flight: the clock still showed the zone of the device's last photo on the ground before it.
        case aboard
        /// The destination's local time on an in-flight screen in the photo.
        case screen
        /// Taken after the device's flight landed: the clock showed the arrival's zone from then on.
        case landed
    }

    public struct Decision: Equatable, Sendable {
        public let zoneID: String
        public let offset: Int
        public let evidence: Evidence
    }

    static let placeCost = 3.0, routeCost = 2.0, changeCost = 4.0, reverseCost = 40.0
    static let previousCost = 0.05, tripCost = 0.000_01
    /// The most a change of zone is dearer for a short gap than for a long one: it only places a change.
    static let gapShare = 0.5
    /// How far a device's photos may run backwards in UTC before it counts: a clock a few minutes off.
    static let reverseTolerance = 600.0
    /// A GPS time this close to a quarter hour off the wall clock is the capture's own.
    static let quarterTolerance = 120.0
    static let maximumOffset = 14 * 3600
    /// A GPS time further off than this is no reading at all (a placeholder such as 2038-01-19), not a stale one.
    static let unrelatedGPSTime = 2 * 86_400.0
    /// How far before and after a moment the photos of known UTC count as where the traveller was.
    static let routeWindow = 5_400.0, hopWindow = 7_200.0
    /// How far back and ahead, when nothing is known at a moment, the zone the traveller was in counts.
    static let aroundWindow = 12 * 3_600.0
    /// How close a camera's photo must stand to where the traveller was to place its clock, and how
    /// long that visit may last for the moment to be one.
    static let sameSpotMeters = 3_000.0, oneVisit = 1_800.0
    /// The share of the traveller's nearby photos that must agree on a zone for it to count.
    static let routeAgreement = 0.7
    /// How far the local time an in-flight screen shows may be from a zone's: the screen shows minutes and
    /// may lag, and the photo may be taken a little after.
    static let screenTolerance = 600.0
    /// What a reading around a flight costs where the photo's scene says otherwise (`flightCost`). The
    /// model calls far more photos a cabin than are, so a cabin scene counts for less than a ground one.
    static let groundInAirCost = 1.0, cabinAfterLandingCost = 0.5, cabinBeforeTakeoffCost = 0.25
    /// An in-flight screen whose local time, or time left, another reading would contradict.
    static let screenCost = 5.0
    /// The light the model saw where the sun says otherwise: as much as a scene.
    static let lightCost = 1.0
    /// How far the landing an in-flight screen's time left gives may be from the landing read.
    static let screenLandingTolerance = 1_200.0
    /// A photo that no reading puts on either side of the landing, and a reading other than the clock rule's.
    static let strandedCost = 1.0, stayCost = 0.01
    /// Photos this close on one device's clock were taken at one place, unless the clock was set back between them.
    static let burstSeconds = 300.0

    /// What reading a photo at `time` in zone `state` costs, around a flight from `departure`'s zone to
    /// `arrival`'s that took off at `takeoff` and landed at `landing`: a photo seen in a cabin in flight
    /// read after landing or before take-off, one seen anywhere else read in the air, one whose
    /// in-flight screen shows a local time or a time left that the reading contradicts, and one whose
    /// light the sun at `place` then contradicts.
    /// `aboard` is what counts of the photo's cabin (`Photo.aboard` unless the photos around it say otherwise).
    static func flightCost(_ photo: Photo, aboard: Bool? = nil, at time: Double, state: Int, departure: Int, arrival: Int,
                           landing: Double, takeoff: Double, place: GeoCoordinate? = nil) -> Double {
        let flying = state == departure && time >= takeoff && time < landing
        var cost = 0.0
        if aboard ?? photo.aboard {
            if state != departure { cost += cabinAfterLandingCost } else if !flying { cost += cabinBeforeTakeoffCost }
        } else if flying { cost += groundInAirCost }
        // A local time that is the departure's then is the origin's clock on the screen: no contradiction either.
        if !photo.screenLocalTimes.isEmpty, !screenAgrees(photo, at: time, arrival: arrival),
           !screenAgrees(photo, at: time, arrival: departure) { cost += screenCost }
        if let remaining = photo.screenRemaining, state != departure || abs(time + remaining - landing) > screenLandingTolerance { cost += screenCost }
        // Daylight in the photo with the sun well down where the reading puts it, or night with it well up.
        if let daylight = photo.daylight, let place {
            let elevation = SunPosition.elevation(at: Date(timeIntervalSince1970: time), place)
            if daylight ? elevation <= -PhotoClockLight.clearElevation : elevation >= PhotoClockLight.clearElevation { cost += lightCost }
        }
        return cost
    }

    /// Whether a local time on the photo's in-flight screen is the arrival zone's at `time`.
    static func screenAgrees(_ photo: Photo, at time: Double, arrival: Int) -> Bool {
        photo.screenLocalTimes.contains { local in
            var implied = (local - time).truncatingRemainder(dividingBy: 86_400)
            while implied < -12 * 3600 { implied += 86_400 }
            while implied >= 14 * 3600 { implied -= 86_400 }
            return abs(implied - Double(arrival)) <= screenTolerance
        }
    }

    /// Whether anyone could cover `meters` in `seconds`: by the ground at up to 70 m/s beyond a few
    /// kilometres of position error and lag, or by air at 300 m/s after half an hour of taxi and climb.
    static func reachable(_ meters: Double, in seconds: Double) -> Bool {
        let ground = 3_000 + 70 * seconds
        let air = seconds > 1_800 ? 300 * (seconds - 1_800) : 0
        return meters <= max(ground, air)
    }

    /// A fixed-offset zone name: `Etc/GMT-1` for UTC+1, the system's `GMT+0530` for others.
    public static func fixedZoneID(offset: Int) -> String {
        if offset % 3600 == 0 {
            let hours = offset / 3600
            return hours == 0 ? "Etc/GMT" : "Etc/GMT\(hours > 0 ? "-" : "+")\(abs(hours))"
        }
        return TimeZone(secondsFromGMT: offset)?.identifier ?? "Etc/GMT"
    }

    private struct Prepared {
        let photo: Photo
        var measured: Int? = nil
        var fresh: GeoCoordinate? = nil
        var placeIDs: [String] = []
        var placeOffset: Int? = nil
        var known: Int? { photo.fixedOffset ?? measured }
    }

    private struct Reference {
        let time: Double
        let position: GeoCoordinate
        let error: Double
        let placeIDs: [String]
        let placeOffset: Int?
        let photoID: UUID?
    }

    /// `width` above 1 asks the zones of the distinct days and points the pass will need on that many
    /// threads before it starts; the pass itself then reads them as it would have asked them, in turn.
    public static func decide(photos: [Photo], tracks: [Track], tripZoneID: String,
                              placeZones: @Sendable (GeoCoordinate) -> [String]) -> [UUID: Decision] {
        decide(photos: photos, tracks: tracks, tripZoneID: tripZoneID, placeZones: placeZones, width: RoutingTuning.workers)
    }
    static func decide(photos: [Photo], tracks: [Track], tripZoneID: String,
                       placeZones: @Sendable (GeoCoordinate) -> [String], width: Int) -> [UUID: Decision] {
        let decisions = deciding(photos: photos, tracks: tracks, tripZoneID: tripZoneID, placeZones: placeZones, width: width)
        if RoutingTuning.verifies, width > 1 {
            precondition(deciding(photos: photos, tracks: tracks, tripZoneID: tripZoneID, placeZones: placeZones, width: 1) == decisions,
                         "clock zones decided with the zones asked in parallel differ")
        }
        return decisions
    }

    /// The offsets some zone uses at noon UTC of `day` (days counted from 1970).
    static func realOffsets(onDay day: Int) -> Set<Int> {
        let date = Date(timeIntervalSince1970: Double(day) * 86_400 + 43_200)
        return Set(TimeZone.knownTimeZoneIdentifiers.compactMap { TimeZone(identifier: $0)?.secondsFromGMT(for: date) })
    }
    /// Fewer distinct points than this are asked in turn: threads would cost more than they save.
    static let parallelZonePoints = 64

    private static func deciding(photos: [Photo], tracks: [Track], tripZoneID: String,
                                 placeZones: @Sendable (GeoCoordinate) -> [String], width: Int) -> [UUID: Decision] {
        guard photos.contains(where: \.decides) else { return [:] }
        let tripZone = TimeZone(identifier: tripZoneID) ?? .gmt
        var realOffsets: [Int: Set<Int>] = [:]
        func day(_ time: Double) -> Int { Int((time / 86_400).rounded(.down)) }
        func isRealOffset(_ offset: Int, at time: Double) -> Bool {
            let day = day(time)
            if let known = realOffsets[day] { return known.contains(offset) }
            let found = Self.realOffsets(onDay: day)
            realOffsets[day] = found
            return found.contains(offset)
        }
        // The offsets of the days the pass will ask, each day's on a thread of its own (some 600 zones a day).
        func prefillDays(_ times: [Double]) {
            guard width > 1 else { return }
            let days = Set(times.map(day)).subtracting(realOffsets.keys).sorted()
            guard days.count > 1,
                  let found = try? ParallelWork.orderedMap(days, width: width, observesTask: false, { Self.realOffsets(onDay: $0) })
            else { return }
            for (day, offsets) in zip(days, found) { realOffsets[day] = offsets }
        }
        // Keyed by the exact point: a neighbour's answer near a border would depend on which came first.
        var zoneCache: [String: [String]] = [:]
        func zoneKey(_ point: GeoCoordinate) -> String { "\(point.latitude.bitPattern),\(point.longitude.bitPattern)" }
        func lookUp(_ point: GeoCoordinate) -> [String] { placeZones(point).filter { TimeZone(identifier: $0) != nil }.sorted() }
        func zones(at point: GeoCoordinate) -> [String] {
            let key = zoneKey(point)
            if let known = zoneCache[key] { return known }
            let found = lookUp(point)
            zoneCache[key] = found
            return found
        }
        if width > 1 {
            // Every point the pass may ask (a fix later found stale among them: its answer is only not
            // read), asked a part at a time side by side; each answer depends on its own point alone.
            var points: [GeoCoordinate] = [], seen = Set<String>()
            for photo in photos {
                guard let position = photo.position, !position.isNullIsland,
                      (photo.errorMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters else { continue }
                if seen.insert(zoneKey(position)).inserted { points.append(position) }
            }
            for track in tracks where !track.position.isNullIsland {
                if seen.insert(zoneKey(track.position)).inserted { points.append(track.position) }
            }
            if points.count >= parallelZonePoints,
               let parts = try? ParallelWork.orderedMap(Database.decodingParts(points.count, perPart: 16), width: width,
                                                        observesTask: false, { range in points[range].map(lookUp) }) {
                for (point, found) in zip(points, parts.joined()) { zoneCache[zoneKey(point)] = found }
            }
            // The days whose offsets a photo's own GPS time is checked against below.
            prefillDays(photos.compactMap { photo in
                guard let gps = photo.gpsUTC, photo.fixedOffset == nil else { return nil }
                let difference = photo.wall - gps
                guard abs(difference) <= unrelatedGPSTime else { return nil }
                let quarter = Int((difference / 900).rounded()) * 900
                return abs(difference - Double(quarter)) <= quarterTolerance && abs(quarter) <= maximumOffset ? gps : nil
            })
        }
        func offset(of ids: [String], at time: Double) -> Int? {
            let offsets = Set(ids.compactMap { TimeZone(identifier: $0)?.secondsFromGMT(for: Date(timeIntervalSince1970: time)) })
            return offsets.count == 1 ? offsets.first : nil
        }

        // Each device's photos in the order of its clock. File names are not that order: files renamed
        // or numbered on export, a counter that wraps and two people's files of one camera model all
        // sort otherwise, and a photo put out of its place reads as a clock that ran backwards.
        var devices: [String: [Prepared]] = [:]
        for photo in photos {
            let model = photo.device?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            devices[model.isEmpty ? "\u{0}" + photo.id.uuidString : model, default: []].append(Prepared(photo: photo))
        }
        for key in devices.keys.sorted() {
            devices[key]!.sort { $0.photo.wall == $1.photo.wall ? $0.photo.order < $1.photo.order : $0.photo.wall < $1.photo.wall }
        }

        // Fresh positions and measured offsets.
        for key in devices.keys.sorted() {
            var members = devices[key]!
            var stale = Set<Int>(), confirmed = Set<Int>()
            for index in members.indices {
                let photo = members[index].photo
                guard let gps = photo.gpsUTC else { continue }
                if let fixed = photo.fixedOffset {
                    let lag = abs(photo.wall - Double(fixed) - gps)
                    if lag <= 300 { confirmed.insert(index) } else if lag <= unrelatedGPSTime { stale.insert(index) }
                    continue
                }
                let difference = photo.wall - gps
                guard abs(difference) <= unrelatedGPSTime else { continue }
                let quarter = Int((difference / 900).rounded()) * 900
                if abs(difference - Double(quarter)) <= quarterTolerance, abs(quarter) <= maximumOffset, isRealOffset(quarter, at: gps) {
                    members[index].measured = quarter
                    confirmed.insert(index)
                } else { stale.insert(index) }
            }
            // One fix repeated over ten minutes or more is where the device last had one, not where it is,
            // unless the photo's own GPS time says the fix is the capture's.
            var start = 0
            while start < members.count {
                var end = start + 1
                if let first = members[start].photo.position {
                    while end < members.count, let next = members[end].photo.position,
                          next.latitude == first.latitude, next.longitude == first.longitude { end += 1 }
                    if end - start >= 3, members[end - 1].photo.wall - members[start].photo.wall >= 600 {
                        stale.formUnion((start..<end).filter { !confirmed.contains($0) })
                    }
                }
                start = end
            }
            for index in members.indices where !stale.contains(index) {
                let photo = members[index].photo
                guard let position = photo.position, !position.isNullIsland,
                      (photo.errorMeters ?? 0) <= TripAnalyzer.maximumRouteAnchorUncertaintyMeters else { continue }
                members[index].fresh = position
                members[index].placeIDs = zones(at: position)
                let time = photo.wall - Double(members[index].known ?? tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: photo.wall)))
                members[index].placeOffset = offset(of: members[index].placeIDs, at: time)
            }
            devices[key] = members
        }

        // Where the traveller was at moments of known UTC.
        var references: [Reference] = []
        for members in devices.values {
            for member in members {
                guard let known = member.known, let position = member.fresh else { continue }
                let time = member.photo.wall - Double(known)
                references.append(Reference(time: time, position: position, error: member.photo.errorMeters ?? 0,
                    placeIDs: member.placeIDs, placeOffset: offset(of: member.placeIDs, at: time), photoID: member.photo.id))
            }
        }
        for track in tracks where !track.position.isNullIsland {
            let ids = zones(at: track.position)
            references.append(Reference(time: track.time, position: track.position, error: 0, placeIDs: ids,
                placeOffset: offset(of: ids, at: track.time), photoID: nil))
        }
        references.sort { $0.time == $1.time ? ($0.photoID?.uuidString ?? "") < ($1.photoID?.uuidString ?? "") : $0.time < $1.time }
        func lowerBound(_ time: Double) -> Int {
            var low = 0, high = references.count
            while low < high { let mid = (low + high) / 2; if references[mid].time < time { low = mid + 1 } else { high = mid } }
            return low
        }
        // The zone of where the traveller's photos of known UTC were within `window` of `time`, when most
        // agree (the nearer, the more each counts); `said` is whether any of them was in a zone at all,
        // so silence is told from disagreement.
        func routeZone(at time: Double, within window: Double = routeWindow, scale: Double = 600) -> (zone: Int?, said: Bool) {
            var weights: [Int: Double] = [:], total = 0.0
            var index = lowerBound(time - window)
            while index < references.count, references[index].time <= time + window {
                if let zone = references[index].placeOffset {
                    let weight = 1 / (1 + abs(references[index].time - time) / scale)
                    weights[zone, default: 0] += weight; total += weight
                }
                index += 1
            }
            guard total > 0, let best = weights.max(by: { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }),
                  best.value / total >= routeAgreement else { return (nil, total > 0) }
            return (best.key, true)
        }
        // The share of the nearest moments of known UTC, before and after, that the photo could not be reached from.
        func unreachableShare(_ member: Prepared, at time: Double) -> Double? {
            guard let position = member.fresh else { return nil }
            let split = lowerBound(time)
            var neighbours: [Reference] = []
            var index = split - 1
            while index >= 0, time - references[index].time <= hopWindow {
                if references[index].photoID != member.photo.id { neighbours.append(references[index]); break }
                index -= 1
            }
            index = split
            while index < references.count, references[index].time - time <= hopWindow {
                if references[index].photoID != member.photo.id { neighbours.append(references[index]); break }
                index += 1
            }
            guard !neighbours.isEmpty else { return nil }
            let unreachable = neighbours.filter { neighbour in
                let meters = max(0, GeoMath.distance(position, neighbour.position) - (member.photo.errorMeters ?? 0) - neighbour.error)
                return !reachable(meters, in: abs(neighbour.time - time))
            }
            return Double(unreachable.count) / Double(neighbours.count)
        }

        // The name of the zone: the place's own where its offset is the clock's, else a fixed offset.
        func zoneID(_ member: Prepared, _ state: Int) -> String {
            let time = member.photo.wall - Double(state)
            func matching(_ ids: [String]) -> String? {
                ids.first { TimeZone(identifier: $0)?.secondsFromGMT(for: Date(timeIntervalSince1970: time)) == state }
            }
            if let own = matching(member.placeIDs) { return own }
            let split = lowerBound(time)
            var before = split - 1, after = split, steps = 0
            while steps < 400, before >= 0 || after < references.count {
                let useBefore = after >= references.count || (before >= 0 && time - references[before].time <= references[after].time - time)
                let reference = references[useBefore ? before : after]
                guard abs(reference.time - time) <= 6 * 3600 else { break }
                if let id = matching(reference.placeIDs) { return id }
                if useBefore { before -= 1 } else { after += 1 }
                steps += 1
            }
            if tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: time)) == state { return tripZoneID }
            return fixedZoneID(offset: state)
        }

        // A device that follows the place: its own known offsets match where they were taken.
        var follows: [String: Bool] = [:]
        for (key, members) in devices {
            let comparable = members.filter { $0.known != nil && $0.placeOffset != nil }
            follows[key] = members.count == 1
                || (comparable.count >= 3 && Double(comparable.filter { $0.known == $0.placeOffset }.count) >= 0.8 * Double(comparable.count))
        }

        // The zones anything in the trip supports; no other is a reading.
        var candidates = Set<Int>()
        for members in devices.values {
            for member in members {
                if let known = member.known { candidates.insert(known) }
                if let place = member.placeOffset { candidates.insert(place) }
                candidates.insert(tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: member.photo.wall)))
            }
        }
        for reference in references { if let zone = reference.placeOffset { candidates.insert(zone) } }
        // A clock that does not follow the place (a camera left on home time) shows a zone nothing else
        // may: the offset at which its photos stand where the traveller stood. A photo counts where one
        // visit of the traveller's comes within a few kilometres of it; a zone counts where enough agree.
        // Each photo's offset and the moment of the visit it stands at are found first; the days of those
        // moments are then asked together, and the votes counted as before.
        let homeClocks = devices.keys.sorted().filter { follows[$0] == false }
        var visits: [String: [(offset: Int, time: Double)]] = [:]
        for key in homeClocks {
            for member in devices[key]! where member.known == nil {
                guard let position = member.fresh else { continue }
                let wall = member.photo.wall
                var index = lowerBound(wall - Double(maximumOffset)), nearest: (meters: Double, time: Double)? = nil
                var first = Double.infinity, last = -Double.infinity
                while index < references.count, references[index].time <= wall + 12 * 3600 {
                    let reference = references[index]
                    index += 1
                    guard reference.photoID != member.photo.id else { continue }
                    let meters = GeoMath.distance(position, reference.position) - (member.photo.errorMeters ?? 0) - reference.error
                    guard meters <= sameSpotMeters else { continue }
                    first = min(first, reference.time); last = max(last, reference.time)
                    if nearest == nil || meters < nearest!.meters { nearest = (meters, reference.time) }
                }
                guard let nearest, last - first <= oneVisit else { continue }
                let offset = Int(((wall - nearest.time) / 900).rounded()) * 900
                guard abs(offset) <= maximumOffset else { continue }
                visits[key, default: []].append((offset, nearest.time))
            }
        }
        prefillDays(homeClocks.flatMap { visits[$0] ?? [] }.map(\.time))
        for key in homeClocks {
            var votes: [Int: Int] = [:], voters = 0
            for visit in visits[key] ?? [] where isRealOffset(visit.offset, at: visit.time) {
                votes[visit.offset, default: 0] += 1; voters += 1
            }
            for (offset, count) in votes where count >= 3 && Double(count) >= 0.2 * Double(voters) { candidates.insert(offset) }
        }
        let states = candidates.filter { abs($0) <= maximumOffset }.sorted()

        var decisions: [UUID: Decision] = [:]
        for key in devices.keys.sorted() {
            let members = devices[key]!
            guard members.contains(where: \.photo.decides) else { continue }
            let follows = follows[key] ?? false

            // For a photo without a position, a zone the traveller's photos confirm at the moment it
            // gives costs nothing; one they contradict, or that nothing says anything about, the full
            // `routeCost`; where nothing is said at that moment but the traveller was in that zone in the
            // hours around it, half: a zone the route contradicts never ties with it.
            func routeOnly(_ member: Prepared, _ state: Int) -> Double {
                let time = member.photo.wall - Double(state)
                if member.fresh != nil { return routeCost * (unreachableShare(member, at: time) ?? 1) }
                guard follows else { return 0 }
                let route = routeZone(at: time)
                if let zone = route.zone { return zone == state ? 0 : routeCost }
                guard !route.said else { return routeCost }
                return routeZone(at: time, within: aroundWindow, scale: 3600).zone == state ? routeCost / 2 : routeCost
            }
            func unary(_ member: Prepared, _ state: Int) -> Double {
                if let fixed = member.photo.fixedOffset { return fixed == state ? 0 : .infinity }
                if let measured = member.measured { return measured == state ? 0 : .infinity }
                var cost = tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: member.photo.wall - Double(state))) == state ? 0 : tripCost
                if let previous = member.photo.previousOffset, previous != state { cost += previousCost }
                if follows, member.fresh != nil, let place = member.placeOffset, place != state { cost += placeCost }
                return cost + routeOnly(member, state)
            }

            // Viterbi over some of the device's photos, in its clock's order. A clock on the trip's zone
            // follows that zone's own daylight-saving changes: moving with one between two photos is no reset.
            let count = states.count
            func onTripZone(_ member: Prepared) -> [Bool] {
                states.map { tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: member.photo.wall - Double($0))) == $0 }
            }
            // Each photo's cost in every zone, and whether every zone is the trip's own then, depend on that
            // photo alone (the references, states and trip zone are only read): worked out for runs of photos
            // side by side, in the photos' order, before the recursion that must go from one photo to the next.
            let part = max(256, members.count / (max(1, width) * 4) + 1)
            let parts = stride(from: 0, to: members.count, by: part).map { $0..<min($0 + part, members.count) }
            let tables = ParallelWork.mapInOrder(parts, width: width) { range in
                range.map { index in (cost: states.map { unary(members[index], $0) }, onTrip: onTripZone(members[index])) }
            }.flatMap { $0 }
            func solve(_ chosen: [Int]) -> [Int]? {
                guard let firstIndex = chosen.first else { return [] }
                var total = tables[firstIndex].cost
                var back: [[Int32]] = [[]]
                var previousOnTrip = tables[firstIndex].onTrip
                for step in chosen.indices.dropFirst() {
                    let member = members[chosen[step]]
                    let gap = member.photo.wall - members[chosen[step - 1]].photo.wall
                    let change = changeCost + gapShare / (1 + max(0, gap) / 3600)
                    let onTrip = tables[chosen[step]].onTrip
                    defer { previousOnTrip = onTrip }
                    var next = [Double](repeating: .infinity, count: count), pointers = [Int32](repeating: 0, count: count)
                    for target in 0..<count {
                        let own = tables[chosen[step]].cost[target]
                        guard own.isFinite else { continue }
                        var best = Double.infinity, choice = 0
                        for source in 0..<count where total[source].isFinite {
                            var cost = total[source]
                            if source != target, !(previousOnTrip[source] && onTrip[target]) { cost += change }
                            if gap - Double(states[target] - states[source]) < -reverseTolerance { cost += reverseCost }
                            if cost < best { best = cost; choice = source }
                        }
                        next[target] = best + own; pointers[target] = Int32(choice)
                    }
                    total = next; back.append(pointers)
                }
                guard var last = total.indices.min(by: { total[$0] == total[$1] ? $0 < $1 : total[$0] < total[$1] }),
                      total[last].isFinite else { return nil }
                var path = [Int](repeating: 0, count: chosen.count)
                for step in stride(from: chosen.count - 1, through: 0, by: -1) {
                    path[step] = states[last]
                    if step > 0 { last = Int(back[step][last]) }
                }
                return path
            }

            // A clock that crossed zones on a flight kept the departure's zone until the aircraft landed
            // and showed the arrival's from then on; one set back at landing shows the same hours again,
            // so the photos taken in the air fall among the arrival's in the clock's order and no order
            // of the clock tells them apart. The landing tells them apart: before it, a photo reads in
            // the departure's zone, from it in the arrival's. It is the moment that leaves the fewest
            // photos where their scene says they were not (`flightCosts`): one taken in a cabin in flight
            // after landing or long before take-off, one taken on the ground while the aircraft was in
            // the air, one whose in-flight screen shows another time or another time left. Of moments
            // that leave as few, the earliest. A flight is one between two places of different zones a
            // flight apart (the trip's moments of known UTC, and the device's own places as the clock
            // rule read them), on which the rule already has the device in both zones; a device with no
            // photo seen in a cabin in flight on it keeps the rule's reading.
            func landingReadings(_ path: [Int]) -> [Int: (state: Int, evidence: Evidence)] {
                guard members.contains(where: { $0.photo.aboard && $0.photo.decides }) else { return [:] }
                typealias Anchor = (time: Double, position: GeoCoordinate, zone: Int?)
                var anchors: [Anchor] = references.map { ($0.time, $0.position, $0.placeOffset) }
                for index in members.indices where members[index].known == nil {
                    guard let position = members[index].fresh else { continue }
                    let time = members[index].photo.wall - Double(path[index])
                    anchors.append((time, position, offset(of: members[index].placeIDs, at: time)))
                }
                anchors.sort { $0.time < $1.time }
                var result: [Int: (state: Int, evidence: Evidence)] = [:]
                for (from, to) in zip(anchors, anchors.dropFirst()) {
                    guard let departure = from.zone, let arrival = to.zone, departure != arrival,
                          RecallConnectorBuilder.isPlausibleFlight(.init(time: Date(timeIntervalSince1970: from.time), coordinate: from.position),
                                                                  .init(time: Date(timeIntervalSince1970: to.time), coordinate: to.position)) else { continue }
                    func inside(_ time: Double) -> Bool { time > from.time && time < to.time }
                    let window = members.indices.filter { index in
                        let photo = members[index].photo
                        return photo.decides && members[index].known == nil
                            && (inside(photo.wall - Double(departure)) || inside(photo.wall - Double(arrival)))
                    }
                    let shown = Set(window.map { path[$0] })
                    // A third zone between them is a connection with no fix at its stop: no one landing reads it.
                    guard shown == [departure, arrival] else { continue }
                    // A cabin the model alone saw, among photos a few minutes away on the same clock that it saw
                    // on the ground and none in a cabin, is no cabin: it does not move the photo across the landing.
                    func cabin(_ index: Int) -> Bool {
                        let photo = members[index].photo
                        guard photo.aboard else { return false }
                        guard photo.sceneOnly else { return true }
                        var ground = false
                        for step in [-1, 1] {
                            var other = index + step
                            while members.indices.contains(other), abs(members[other].photo.wall - photo.wall) <= burstSeconds {
                                if members[other].photo.aboard { return true }
                                if members[other].photo.ground { ground = true }
                                other += step
                            }
                        }
                        return !ground
                    }
                    let aboard = Dictionary(uniqueKeysWithValues: window.map { ($0, cabin($0)) })
                    guard window.contains(where: { aboard[$0]! && inside(members[$0].photo.wall - Double(departure)) }) else { continue }
                    let meters = GeoMath.distance(from.position, to.position)
                    let flight = meters / PhotoFixFusion.flightMetersPerSecond
                    let soonest = from.time + meters / PhotoFixFusion.aircraftMetersPerSecond
                    var moments = Set<Double>()
                    for index in window {
                        let photo = members[index].photo
                        for moment in [photo.wall - Double(departure) + 1, photo.wall - Double(arrival)]
                            + (photo.screenRemaining.map { [photo.wall - Double(departure) + $0, photo.wall - Double(arrival) + $0] } ?? [])
                            where moment >= soonest && moment <= to.time { moments.insert(moment) }
                    }
                    var best: (cost: Double, landing: Double, reads: [Int: Int])?
                    for landing in moments.sorted() {
                        var cost = 0.0, reads: [Int: Int] = [:]
                        for index in window {
                            let photo = members[index].photo
                            var options: [(state: Int, cost: Double)] = []
                            for state in [departure, arrival] {
                                let time = photo.wall - Double(state)
                                guard inside(time), state == departure ? time < landing : time >= landing else { continue }
                                // Where the traveller was then: at the origin before take-off, on the flight line, at the destination.
                            let takeoff = landing - flight
                            let place = state != departure ? to.position : time < takeoff ? from.position
                                : GeoMath.interpolate(from.position, to.position, fraction: (time - takeoff) / flight) ?? from.position
                            options.append((state, Self.flightCost(photo, aboard: aboard[index], at: time, state: state, departure: departure, arrival: arrival,
                                    landing: landing, takeoff: takeoff, place: place) + (state == path[index] ? 0 : stayCost)))
                            }
                            guard let chosen = options.min(by: { $0.cost < $1.cost }) else { cost += strandedCost; continue }
                            cost += chosen.cost; reads[index] = chosen.state
                        }
                        if best == nil || cost < best!.cost - 1e-9 { best = (cost, landing, reads) }
                    }
                    guard let best else { continue }
                    for (index, state) in best.reads {
                        let time = members[index].photo.wall - Double(state)
                        let screened = state == departure && Self.screenAgrees(members[index].photo, at: time, arrival: arrival)
                        if screened { result[index] = (state, .screen) }
                        else if state != path[index] { result[index] = (state, state == arrival ? .landed : .aboard) }
                    }
                }
                return result
            }

            guard let path = solve(Array(members.indices)) else { continue }
            let kept = Array(members.indices)

            // What chose each photo's zone: its own evidence, else what holds its unbroken run.
            func ownEvidence(_ index: Int) -> Evidence? {
                let member = members[index], state = path[index]
                if member.known == state { return member.measured == nil ? .device : .gpsTime }
                if follows, member.fresh != nil, member.placeOffset == state { return .place }
                // The route chose it where it confirms this zone and not every other, or where, with
                // nothing confirmed, only this zone is where the traveller was in the hours around.
                let route = routeOnly(member, state)
                if route == 0, states.contains(where: { routeOnly(member, $0) > 0 }) { return .route }
                if member.fresh == nil, route < routeCost, states.contains(where: { $0 != state }),
                   states.allSatisfy({ $0 == state || routeOnly(member, $0) > route }) { return .route }
                return nil
            }
            // Each photo's own evidence and the name of its zone depend on that photo and its zone alone:
            // worked out side by side, in the photos' order, and the runs read them in turn.
            let readings = ParallelWork.mapInOrder(parts, width: width) { range in
                range.map { index in (own: ownEvidence(index), zone: members[index].photo.decides ? zoneID(members[index], path[index]) : nil) }
            }.flatMap { $0 }
            var start = 0
            while start < kept.count {
                var end = start + 1
                while end < kept.count, path[end] == path[start] { end += 1 }
                let run = kept[start..<end]
                let held: Evidence? = run.contains { readings[$0].own != nil } ? .device : nil
                for index in run where members[index].photo.decides {
                    let member = members[index], state = path[index]
                    let tripOffset = tripZone.secondsFromGMT(for: Date(timeIntervalSince1970: member.photo.wall - Double(state)))
                    let evidence = readings[index].own ?? held
                        ?? (state == tripOffset ? .tripZone : member.photo.previousOffset == state ? .previous : .device)
                    decisions[member.photo.id] = Decision(zoneID: readings[index].zone ?? zoneID(member, state), offset: state, evidence: evidence)
                }
                start = end
            }
            // Around each flight the device's clock crossed zones on, the moment it switched is looked
            // for (`landingReadings`); photos it reads otherwise than the clock rule take that reading.
            for (index, reading) in landingReadings(path) {
                let member = members[index]
                decisions[member.photo.id] = Decision(zoneID: zoneID(member, reading.state), offset: reading.state, evidence: reading.evidence)
            }
        }

        return decisions
    }
}
