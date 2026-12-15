import Foundation
import JourneyCore

/// The light grouping of a day's itinerary: rows that belong together sit one step in, under a thin rule,
/// below the line they belong to. There are two kinds, never one inside the other:
/// - a move: a hop line, and the photo groups taken while it was under way (each wholly inside its time);
/// - a place: a place's heading, and its photo groups that follow at that place.
/// A move wins over a place. A move with no photos taken during it, or a place, stays a plain line. A stay
/// the app joined as a hop (`Hop.holds`, `stays`) is no move: its line holds no photos and stands where it starts. A place is a named
/// one (the owner's, a reviewed visit, a station, a landmark, an airport) or the area its photos were taken
/// in (`Row.isArea`), which names no place for photos taken during a move and, ended by a hop line, heads
/// a block of its own again after it, as an airport's groups do. A time zone change in a flight's time stays in its block.
/// A group ends where something else stands between its rows: another move's line, or a 위치 naming
/// another place.
/// A move's line stands in front of its first photo group, so it reads before the photos taken on the way
/// (where `RecallHopPlacement` puts it in front of the group it reaches). Flights the owner chose that meet
/// are one move, as the map draws them: the line of the run's first flight stands for the whole run
/// (`folded`), and its group holds every photo group taken in the run's time, the first leg's own included,
/// with no place heading inside it; a row between them that is not such a group (a time zone change, a
/// boarding pass's flight, the owner's block, photos moved in from another day) stays inside it too.
/// Short legs that meet end to start, or with a short gap covered fast between them, faster than a walk,
/// with only photos taken on the way between them, are one ride (`rides`), folded the same way, as are the moves the owner joined (`ownerRuns`); the owner's
/// cut keeps a ride apart.
enum RecallItineraryGroups {
    struct Row {
        let start: Date
        let end: Date
        /// A photo group of the day's own time that can sit in a group: not a time zone change, nor photos
        /// moved here from another day, nor a boarding pass's flight, which holds its own photos under it.
        let isPhotos: Bool
        /// A time zone change: inside a run of joined flights it stays in the run's group between photos
        /// taken aboard, never ending it.
        var isZoneChange = false
        /// A block of the owner's, which can take in several of the app's groups and the moves between them:
        /// it can stand under a place, never under a move of its own; between photos taken aboard joined
        /// flights it stays in their group.
        var isOwnerBlock = false
        /// The place the row's photos were taken at, when it has one, carried on from the row above it when
        /// the row continues that place.
        var place: String? = nil
        /// The row names its place: the first of adjacent rows at one place.
        var heading = false
        /// The name a 위치 at its place carries: an airport's own name, else the name its heading shows.
        var title: String? = nil
        /// The names of the owner's 위치 that stand in front of the row.
        var stops: [String] = []
        /// The row's place is the area its photos were taken in ("X 주변"), not a place of its own: taken
        /// during a move, it names none.
        var isArea = false
        /// The row's place is an airport: ended by a hop line (a walk to the gate, say), its groups after
        /// the line head a block of their own again under its name, as an area's do.
        var isAirport = false
        /// One of those 위치 stands at the row's very start (`RecallItineraryBlocks.namesBlock`): it names the
        /// block the row heads rather than ending a place.
        var namedAtStart = false
        /// The app recognised a landmark the row's photos were taken at: a place, never photos on the way.
        var isLandmark = false
    }
    struct Hop {
        let key: String
        let start: Date
        let end: Date
        /// The row the hop's line stands in front of (`RecallHopPlacement`); nil after the day's last row.
        let before: Int?
        /// The photo group the hop itself leaves (`RecallHopPlacement.Run.placed`); nil for none of this day's.
        var from: Int? = nil
        /// The time its photos are taken in, when longer than its own: the flights the owner chose that
        /// meet, which the map draws as one, a ride (`rides`) or a run the owner joined (`ownerRuns`). Every
        /// leg of one run has the same.
        var reach: DateInterval? = nil
        /// The hop is the first flight of that run (`AppleRecallDirections.JoinedFlight.firstRequestID`): its
        /// line stands for the run. Without one on the day, the run's earliest hop does.
        var leads = false
        /// The hop is a move that can hold the photos taken in its time; false for a stay between two
        /// places (`stays`), whose line stands alone in front of the group it reaches.
        var holds = true
        /// The hop is a flight (or a run of joined flights): a time zone change on the way is its.
        var flies = false
        /// Its `reach` is a ride (`rides`), or a run the owner joined that starts where its first leg leaves,
        /// not flights: the photo group its first leg leaves stays the place it was, even when its last photo
        /// is taken the second the ride starts.
        var rides = false
        /// Its `reach` is a run the owner joined that goes on past where its last leg arrives (the owner put
        /// the photos taken there in the move): the rows it holds are bounded by its time and by other lines
        /// alone, not by the row its last leg's line stood in front of.
        var takesAfter = false
    }
    /// One of the day's hops as the automatic ride reads it (`rides`).
    struct Leg {
        let start: Date
        let end: Date
        /// The row its line stands in front of, and the photo group it leaves, as a `Hop`'s.
        let before: Int?
        var from: Int? = nil
        /// A move that can hold photos, not a stay between two places (`stays`).
        var moves = true
        /// A flight, or a leg of flights the owner joined: never part of a ride.
        var flies = false
        /// The owner's choice of how it was travelled, in a word equal for equal choices (a mode, or 기타
        /// with its name); nil when the owner chose none.
        var owner: String? = nil
        /// Where it leaves and where it arrives.
        var departs: GeoCoordinate? = nil
        var arrives: GeoCoordinate? = nil
    }
    /// Legs that meet within this, end to start, can be one ride.
    static let rideJoinSeconds: TimeInterval = 1
    /// Legs with a gap of up to this between them can be one ride too, when the gap covers ground faster
    /// than `rideBridgeMetersPerSecond` and no stay lies in it: a cabin's photos taken seconds apart make
    /// short moves too short for a hop of their own, which leave such gaps. Longer, the gap is a stop.
    static let rideBridgeSeconds: TimeInterval = 60
    /// A gap between two legs of one ride covers ground faster than this in a straight line (about
    /// 15 km/h, faster than any walk): slower, it is a pause, as for a photo on a walk.
    static let rideBridgeMetersPerSecond = 4.0
    /// A ride covers ground faster than this in a straight line from its start to its end (about 10 km/h):
    /// slower, its legs are a walk about a place, which stays a place.
    static let rideMetersPerSecond = 2.7
    /// A leg longer than this is judged on its own pace (`rideLegMetersPerSecond`); one of this or less is
    /// not, as a cabin slows between two photos.
    static let rideLegSeconds: TimeInterval = 300
    /// Such a long leg covers ground at least this fast in a straight line from where it leaves to where it
    /// arrives: slower, it is a walk, a wait or a stop, never part of a ride, whatever the owner chose for it.
    static let rideLegMetersPerSecond = 2.0
    /// A ride covers at least this much ground in a straight line from its start to its end: shorter, its
    /// legs are position jitter or a few steps at a jog, and stay lines of their own.
    static let rideLeastMeters = 1_000.0
    /// Whether a row can stand between two legs of one ride: photos taken on the way, in an area or at no
    /// place, with nothing there of the owner's (a block, a 위치) or of a place of its own (a named place, an
    /// airport, a landmark).
    static func onTheWay(_ row: Row) -> Bool {
        row.isPhotos && !row.isOwnerBlock && !row.isZoneChange && !row.isAirport && !row.isLandmark && row.stops.isEmpty
            && (row.place == nil || row.isArea)
    }
    /// The day's rides: runs of two legs or more that the app shows as one move, as a cabin's photos cut a
    /// ride into one-minute hops wherever its speed changes. Adjacent legs, in time order among all the day's
    /// hops, are one ride when both are moves (no stay, no flight), they meet end to start within
    /// `rideJoinSeconds` or the gap between them is a short one on the way (`bridges`), every row from the first leg's line to the last one's is photos on the way
    /// (`onTheWay`), and no two of them carry different owner choices; the ride must cover ground faster than
    /// `rideMetersPerSecond` from its start to its end, and at least `rideLeastMeters` of it. A leg longer
    /// than `rideLegSeconds` that covers ground slower than `rideLegMetersPerSecond` from where it leaves to
    /// where it arrives is no leg of a ride, whatever the owner chose for it: it ends the ride before it and
    /// starts none; a leg without both positions is not judged so. A leg that touches `joins`, a span the owner set, is
    /// the owner's to join or keep apart, never the app's; nor is a ride carried across a meeting of two legs
    /// in `apart`, one the owner keeps apart (`ownerRuns`).
    /// `stops` are the stays the analysis found in the day: a gap one lies in is never bridged.
    static func rides(legs: [Leg], rows: [Row], joins: [DateInterval] = [], apart: [DateInterval] = [], stops: [DateInterval] = []) -> [DateInterval] {
        var result: [DateInterval] = [], chain: [Leg] = [], owner: String?
        // The gap from `last` to `leg` is a short one on the way: no longer than `rideBridgeSeconds`, covered
        // faster than `rideBridgeMetersPerSecond`, with no stay in it.
        func bridges(_ last: Leg, _ leg: Leg) -> Bool {
            let gap = leg.start.timeIntervalSince(last.end)
            guard gap > rideJoinSeconds, gap <= rideBridgeSeconds, let arrives = last.arrives, let departs = leg.departs else { return false }
            return GeoMath.distance(arrives, departs) / gap > rideBridgeMetersPerSecond
                && !stops.contains { $0.start < leg.start && $0.end > last.end }
        }
        // Every row in `lower..<upper` (the rows of the day only) is on the way; with `during`, only those in its time count.
        func onTheWay(_ lower: Int?, _ upper: Int?, during: DateInterval? = nil) -> Bool {
            let low = max(0, lower ?? rows.count), high = min(rows.count, upper ?? rows.count)
            guard low < high else { return true }
            return (low..<high).allSatisfy { index in
                if let during, rows[index].end < during.start || rows[index].start > during.end { return true }
                return Self.onTheWay(rows[index])
            }
        }
        // The leg is a long one that covers ground slower than a ride does: a walk, a wait or a stop.
        func slow(_ leg: Leg) -> Bool {
            let seconds = leg.end.timeIntervalSince(leg.start)
            guard seconds > rideLegSeconds, let departs = leg.departs, let arrives = leg.arrives else { return false }
            return GeoMath.distance(departs, arrives) / seconds < rideLegMetersPerSecond
        }
        func close() {
            defer { chain = []; owner = nil }
            guard chain.count >= 2, let first = chain.first, let last = chain.last, let departs = first.departs, let arrives = last.arrives else { return }
            let seconds = last.end.timeIntervalSince(first.start), meters = GeoMath.distance(departs, arrives)
            guard seconds > 0, meters / seconds > rideMetersPerSecond, meters >= rideLeastMeters else { return }
            result.append(DateInterval(start: first.start, end: last.end))
        }
        for leg in legs.sorted(by: { ($0.start, $0.end) < ($1.start, $1.end) }) {
            let own = DateInterval(start: leg.start, end: max(leg.start, leg.end))
            // The rows its own time passes over, between the group it leaves and its line, are on the way too.
            guard leg.moves, !leg.flies, !slow(leg), !joins.contains(where: { $0.start < own.end && own.start < $0.end }),
                  onTheWay(leg.from.map { $0 + 1 } ?? 0, leg.before, during: own) else { close(); continue }
            if let last = chain.last, abs(leg.start.timeIntervalSince(last.end)) <= rideJoinSeconds || bridges(last, leg),
               !apart.contains(where: { $0.start <= max(last.end, leg.start) && min(last.end, leg.start) <= $0.end }),
               owner == nil || leg.owner == nil || leg.owner == owner, onTheWay(last.before, leg.before) {
                chain.append(leg)
                owner = owner ?? leg.owner
            } else {
                close()
                chain = [leg]
                owner = leg.owner
            }
        }
        close()
        return result
    }
    /// The run of `spans` (rides, joined flights) a hop from `start` to `end` is a leg of: one it lies wholly
    /// inside, with a second's slack.
    static func run(over start: Date, _ end: Date, in spans: [DateInterval]) -> DateInterval? {
        spans.first { $0.start <= start.addingTimeInterval(rideJoinSeconds) && end <= $0.end.addingTimeInterval(rideJoinSeconds) }
    }

    /// The owner's word on which of the day's legs are one line: a join or a cut the owner made
    /// (`RecallMoveJoin`), or a route the owner drew in one mode over several moves, which joins its span
    /// only when two legs or more lie in it (`least`). Where words overlap, the one with the larger `order`
    /// (the newer) wins. A join that `widens` takes in the photos of its span beside its legs too (이 사진들을
    /// 이동에 넣기); any other joins its legs alone, wherever its span's ends lie.
    struct Say: Equatable {
        let span: DateInterval
        let joins: Bool
        let order: Int
        var least = 1
        var widens = false
    }
    /// A run of legs the owner's words make one line, over `span`: from its first leg's start to its last
    /// leg's end, or further where a join takes in photos before the first leg leaves (`widensStart`) or
    /// after the last one arrives (`widensEnd`).
    struct OwnerRun: Equatable {
        let span: DateInterval
        var widensStart = false
        var widensEnd = false
    }
    /// The runs the owner's words make of the day's legs, and the meetings of two legs they keep apart
    /// (for `rides`). Where two legs that follow each other meet, the newest word over that meeting decides:
    /// a join whose span holds both legs wholly (with a second's slack, as `run`) joins them, a cut whose span
    /// touches the meeting keeps them apart. A flight is never joined. A join that `widens` also takes in the
    /// photos of its span before its first leg or after its last one, unless a newer cut lies over them, so a
    /// join over one leg and photos beside it is a run of its own.
    static func ownerRuns(legs: [Leg], says: [Say]) -> (runs: [OwnerRun], apart: [DateInterval]) {
        let sorted = legs.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
        guard !says.isEmpty, !sorted.isEmpty else { return ([], []) }
        let slack = rideJoinSeconds
        func inside(_ leg: Leg, _ span: DateInterval) -> Bool {
            !leg.flies && span.start <= leg.start.addingTimeInterval(slack) && leg.end <= span.end.addingTimeInterval(slack)
        }
        // Each join's first and last leg, by index, and how many it holds.
        let held = says.map { say -> (first: Int, last: Int, count: Int)? in
            guard say.joins else { return nil }
            let indices = sorted.indices.filter { inside(sorted[$0], say.span) }
            guard let first = indices.first, let last = indices.last, indices.count >= say.least else { return nil }
            return (first, last, indices.count)
        }
        var joined = Array(repeating: false, count: sorted.count - 1), apart: [DateInterval] = []
        for k in joined.indices {
            let a = sorted[k], b = sorted[k + 1]
            guard !a.flies, !b.flies else { continue }
            let meeting = DateInterval(start: min(a.end, b.start), end: max(a.end, b.start))
            let winner = says.indices.filter { index in
                let say = says[index]
                if say.joins { return held[index] != nil && inside(a, say.span) && inside(b, say.span) }
                return say.span.start.addingTimeInterval(-slack) <= meeting.end && meeting.start <= say.span.end.addingTimeInterval(slack)
            }.max { says[$0].order < says[$1].order }
            guard let winner else { continue }
            if says[winner].joins { joined[k] = true } else { apart.append(meeting) }
        }
        var runs: [OwnerRun] = [], k = 0
        while k < sorted.count {
            var j = k
            while j < joined.count, joined[j] { j += 1 }
            defer { k = j + 1 }
            let first = sorted[k], last = sorted[j]
            guard !first.flies else { continue }
            var start = first.start, end = last.end
            for (index, say) in says.enumerated() {
                guard say.widens, let held = held[index] else { continue }
                // A newer cut over the photos it would take in leaves them out.
                func cut(_ from: Date, _ to: Date) -> Bool {
                    says.contains { !$0.joins && $0.order > say.order && $0.span.start <= to && from <= $0.span.end }
                }
                if held.first == k, say.span.start < first.start.addingTimeInterval(-slack), !cut(say.span.start, first.start.addingTimeInterval(-slack)) {
                    start = min(start, say.span.start)
                }
                if held.last == j, say.span.end > last.end.addingTimeInterval(slack), !cut(last.end.addingTimeInterval(slack), say.span.end) {
                    end = max(end, say.span.end)
                }
            }
            guard j > k || start < first.start || end > last.end else { continue }
            runs.append(OwnerRun(span: DateInterval(start: start, end: max(start, end)), widensStart: start < first.start, widensEnd: end > last.end))
        }
        return (runs, apart)
    }
    /// Whether the owner can cut a run of `legs` (each one's time) at `time`, a photo's: the photo is taken
    /// where two of its legs meet or between them, not while one of them is under way, with a leg on each side.
    static func cuts(_ legs: [DateInterval], at time: Date) -> Bool {
        let slack = rideJoinSeconds
        return legs.contains { $0.end <= time.addingTimeInterval(slack) } && legs.contains { $0.start >= time.addingTimeInterval(-slack) }
            && !legs.contains { $0.start.addingTimeInterval(slack) < time && time < $0.end.addingTimeInterval(-slack) }
    }
    /// Whether two lines can be joined by the owner across `rows`, the rows between the first one's line
    /// and the second one's: photos taken on the way only (`onTheWay`), as between two legs of one ride.
    static func joinable(across rows: some Collection<Row>) -> Bool { rows.allSatisfy(onTheWay) }
    /// Longer than this, a hop that covers little ground is a stay, not a move.
    static let stayLeastSeconds: TimeInterval = 3_600
    /// Slower than this end to end (5 km/h, a walk's pace), such a hop is a stay.
    static let stayMetersPerSecond = 5_000.0 / 3_600
    /// Whether a hop the app joined is a stay between two places rather than a move: over an hour at less
    /// than a walk's pace in a straight line from end to end (`meters` over `seconds`), with no position
    /// between its ends (`between`), as a day's sightseeing without a position between its first and last
    /// photo reads. A flight, a crossing the app opened as a ferry (`mode`), a hop with positions along the
    /// way (a recorded walk), or a hop whose mode or route the owner chose, stays a move. A hop opened as
    /// rail because it lies along a line is not exempt: a city day between two stations reads the same.
    static func stays(meters: Double, seconds: TimeInterval, owner: Bool, flight: Bool, between: Int = 0, mode: TravelMode? = nil) -> Bool {
        !owner && !flight && between == 0 && mode != .ferry && mode != .flight
            && seconds > stayLeastSeconds && meters / seconds < stayMetersPerSecond
    }
    /// Where a flight block's rows start reading in the zone it lands in: the index of the first row that
    /// does. Each row is a wall-clock reading of its start and end in its own zone (`own`) and in the arrival
    /// zone (`arrival`); `change` is the landing's 시간대 이동 read in the arrival zone. As many leading rows
    /// as can keep their own time (photos taken on the ground before take-off, on their own date), so that
    /// the readings, the 시간대 이동 last, never run backwards; only the rows after them change zone. A
    /// flight to a zone ahead changes none.
    static func arrivalZoneStart(own: [(start: Date, end: Date)], arrival: [(start: Date, end: Date)], change: Date) -> Int {
        func ordered(_ cut: Int) -> Bool {
            let readings = (0..<own.count).flatMap { $0 < cut ? [own[$0].start, own[$0].end] : [arrival[$0].start, arrival[$0].end] } + [change]
            return zip(readings, readings.dropFirst()).allSatisfy { $0 <= $1 }
        }
        return (0...own.count).reversed().first(where: ordered) ?? 0
    }
    enum Head: Hashable {
        /// The heading of row `row`.
        case place(row: Int)
        /// The hop line `hop`.
        case move(hop: String)
    }
    struct Layout: Equatable {
        /// Each row that sits in a group, with the line it sits under.
        var head: [Int: Head] = [:]
        /// Each group's rows, first to last.
        var rows: [Head: ClosedRange<Int>] = [:]
        /// The hop lines that head a move and so stand in front of its first row, where that is not where
        /// they stood.
        var moved: [String: Int] = [:]
        /// The hop lines shown as another's: each other hop of a run of flights the owner chose that meet, by
        /// its key, with the key of the hop that leads the run (`Hop.leads`), whose one line stands for it.
        var folded: [String: String] = [:]
        /// Rows inside a run of joined flights, or still in its time, whose place heading is not shown: they
        /// were taken on the way.
        var unheaded: Set<Int> = []
        /// The first row after a run of joined flights that continues a place without naming it: it names
        /// the place again, as the row (by index) that first named it.
        var reheaded: [Int: Int] = [:]
        /// Whether row `index` is a group's first row.
        func opens(_ index: Int) -> Bool { head[index].map { rows[$0]?.lowerBound == index } ?? false }
    }

    /// Whether a row's photos can sit in a group: photos of the day's own time (not moved here from another
    /// day), and not a boarding pass's flight, which holds the photos taken aboard under its own line.
    static func sits(hasPhotos: Bool, inDay: Bool, context: RecallPhotoEpisodeContext?) -> Bool {
        hasPhotos && inDay && !(context?.basis == .ticketFlight && context?.mode == .flight)
    }

    static func layout(rows: [Row], hops: [Hop]) -> Layout {
        var layout = Layout()
        // A hop's time reaches into the groups it joins (`RecallHopPlacement.slack`): only the rows between
        // the group it leaves and the one it reaches can be taken during it. Flights that meet reach to the
        // group the last of them reaches.
        // nil: open to the day's end (a flight that leaves the day).
        var reaches: [DateInterval: Int?] = [:]
        for hop in hops {
            guard let reach = hop.reach else { continue }
            let bound: Int? = if let known = reaches[reach] { known.flatMap { a in hop.before.map { max(a, $0) } } } else { hop.before }
            reaches.updateValue(bound, forKey: reach)
        }
        let sorted = hops.sorted(by: { ($0.start, $0.key) < ($1.start, $1.key) })
        // The first flight of each run of joined flights stands for the run (else its earliest hop): every
        // other hop of it is folded into its line, whether or not photos were taken aboard it.
        var runHeads: [DateInterval: String] = [:]
        for hop in sorted where hop.leads { if let reach = hop.reach, runHeads[reach] == nil { runHeads[reach] = hop.key } }
        for hop in sorted { if let reach = hop.reach, runHeads[reach] == nil { runHeads[reach] = hop.key } }
        for hop in sorted { if let reach = hop.reach, let head = runHeads[reach], head != hop.key { layout.folded[hop.key] = head } }
        // Moves first, earliest first; a row one move took stays with it.
        for hop in sorted where layout.folded[hop.key] == nil && (hop.holds || hop.reach != nil) {
            let joined = hop.reach != nil
            let reach = hop.reach ?? DateInterval(start: hop.start, end: max(hop.start, hop.end))
            let upper: Int? = if hop.takesAfter { nil } else if let reach = hop.reach, let bound = reaches[reach] { bound } else { hop.before }
            // A run's time bounds its photos: the group its first leg leaves can itself be taken in it (the
            // photos taken while taxiing start the second the leg does).
            func inside(_ index: Int) -> Bool {
                let row = rows[index]
                return (joined && !hop.rides || index > (hop.from ?? -1)) && index < (upper ?? rows.count)
                    && row.isPhotos && !row.isOwnerBlock && layout.head[index] == nil && reach.start <= row.start && row.end <= reach.end
            }
            // Any other row between photos taken aboard a run stays in its group: a time zone change, a
            // boarding pass's flight, the owner's block, photos moved in from another day (whose time is not
            // the run's). It is held only when photos taken aboard follow it.
            func bridges(_ index: Int) -> Bool {
                (joined || changesZone(index)) && layout.head[index] == nil && index < (upper ?? rows.count)
            }
            // A time zone change in a flight's time (its landing, with slack) is the flight's: the clock
            // changes aboard, so it stays in its group, between its photos or after the last of them.
            func changesZone(_ index: Int) -> Bool {
                (joined || hop.flies) && rows[index].isZoneChange && reach.start <= rows[index].start
                    && rows[index].start <= reach.end.addingTimeInterval(RecallHopPlacement.slack)
            }
            guard let first = rows.indices.first(where: inside) else { continue }
            // Its line would have to move down past rows it does not hold.
            if let before = hop.before, before < first { continue }
            // Another move's line standing between its rows ends it there: no line is drawn inside a move
            // it does not belong to. One in front of its first row stands before its line (`RecallShownHops`).
            // A folded leg has no line of its own.
            func foreign(_ index: Int) -> Bool {
                hops.contains { other in
                    other.key != hop.key && layout.folded[other.key] == nil && (other.reach == nil || other.reach != hop.reach)
                        && (layout.moved[other.key] ?? other.before) == index
                }
            }
            var last = first, next = first + 1
            while next < rows.count, !foreign(next) {
                if inside(next) { last = next } else if !bridges(next) { break }
                next += 1
            }
            while last + 1 < rows.count, changesZone(last + 1), bridges(last + 1), !foreign(last + 1) { last += 1 }
            let head = Head.move(hop: hop.key)
            for index in first...last { layout.head[index] = head }
            layout.rows[head] = first...last
            if hop.before != first { layout.moved[hop.key] = first }
            // Photos taken on the way are in an area, not at a place: their area heads no place.
            layout.unheaded.formUnion((first...last).filter { rows[$0].isArea })
            guard joined else { continue }
            // Photos taken on the way name no place, nor do those after the group still in the run's time
            // (past another move's line); the first row after them that continues a place names it.
            layout.unheaded.formUnion((first...last).filter { rows[$0].heading })
            var after = last + 1
            while after < (upper ?? rows.count), layout.head[after] == nil, rows[after].isPhotos,
                  reach.start <= rows[after].start, rows[after].end <= reach.end {
                if rows[after].heading { layout.unheaded.insert(after) }
                after += 1
            }
            if after < rows.count, !rows[after].heading, let place = rows[after].place,
               let named = rows[..<after].lastIndex(where: { $0.heading && $0.place == place }) {
                layout.reheaded[after] = named
            }
        }
        // A stay's line holds nothing but stands where it starts: in front of the first row taken in its
        // time, so its times never run backwards against the photos it spans, when no move's row or other
        // line stands between there and where it stood.
        for hop in sorted where !hop.holds && hop.reach == nil && layout.folded[hop.key] == nil {
            let upper = hop.before ?? rows.count
            guard let first = rows.indices.first(where: { $0 > (hop.from ?? -1) && $0 < upper && hop.start <= rows[$0].start }),
                  (first..<upper).allSatisfy({ layout.head[$0] == nil }),
                  !hops.contains(where: { other in
                      other.key != hop.key && layout.folded[other.key] == nil
                          && (layout.moved[other.key] ?? other.before).map { first < $0 && $0 < upper } == true
                  }) else { continue }
            layout.moved[hop.key] = first
        }
        // A row a later move took stands under that move's line: it names no place again.
        layout.reheaded = layout.reheaded.filter { layout.head[$0.key] == nil }
        // Where each hop line stands once the moves' lines stand in front of their photos.
        var standing = Set<Int>()
        for hop in hops where layout.folded[hop.key] == nil { if let at = layout.moved[hop.key] ?? hop.before { standing.insert(at) } }
        for (index, row) in rows.enumerated() where row.isPhotos && layout.head[index] == nil && !layout.unheaded.contains(index) {
            guard let place = row.place else { continue }
            // A row that goes on in an area whose block something else ended (a hop line, a move) names it
            // again and heads a block of its own, unless a 위치 naming another place stands in front of it or
            // of a row since the area was named.
            if !row.heading, layout.reheaded[index] == nil {
                guard row.isArea || row.isAirport, let named = rows[..<index].lastIndex(where: { $0.heading && $0.place == place }),
                      case let title = rows[named].title, rows[(named + 1)..<index].allSatisfy({ $0.stops.allSatisfy { $0 == title } }),
                      row.namedAtStart || row.stops.allSatisfy({ $0 == title }) else { continue }
                layout.reheaded[index] = named
            }
            let title = layout.reheaded[index].map { rows[$0].title } ?? row.title
            var last = index
            // A hop line between two of its groups ends the place: what follows is after a move.
            while last + 1 < rows.count, layout.head[last + 1] == nil, !standing.contains(last + 1) {
                let next = rows[last + 1]
                // A 위치 naming another place, standing in front of the row, ends it too.
                guard next.isPhotos, !next.heading, next.place == place, next.stops.allSatisfy({ $0 == title }) else { break }
                last += 1
            }
            let head = Head.place(row: index)
            for member in index...last { layout.head[member] = head }
            layout.rows[head] = index...last
        }
        return layout
    }
}

/// Several of the day's hops shown as one line: flights the owner chose that meet, which the map draws as
/// one flight, a ride the app joined (`RecallItineraryGroups.rides`) or a run the owner joined
/// (`RecallItineraryGroups.ownerRuns`). Its time is the whole run's, and each of its legs takes this same
/// span as its `reach`.
struct RecallMoveRun: Equatable {
    enum Kind: Equatable { case flights, ride, owner }
    let span: DateInterval
    let kind: Kind
    /// The joined flight, for a run of flights: its ends on the ground and its first flight.
    let flight: AppleRecallDirections.JoinedFlight?
    /// A run the owner joined takes in photos before its first leg leaves, or after its last one arrives
    /// (`RecallItineraryGroups.OwnerRun`).
    var widensStart = false
    var widensEnd = false
    var start: Date { span.start }
    var end: Date { span.end }
    init(flight: AppleRecallDirections.JoinedFlight) {
        span = DateInterval(start: flight.start, end: max(flight.start, flight.end))
        kind = .flights
        self.flight = flight
    }
    init(ride: DateInterval, kind: Kind = .ride) {
        span = ride
        self.kind = kind
        flight = nil
    }
    /// A ride or a run the owner joined: a line over moves on the ground, whose mode, 기타 name and drawn
    /// route are every leg's.
    var isGround: Bool { kind != .flights }
}

/// A line of a day's itinerary that stands for several moves on the ground (a ride or a run the owner
/// joined), as its day last laid it out: a mode, a 기타 name or 기타… chosen for one of its moves anywhere
/// else (a map's "?", 여행 > 선택한 이동) is the line's, as on the line itself.
struct RecallGroundLine: Equatable {
    struct Member: Equatable {
        let movementID: UUID
        /// The plan's request the itinerary shows the move by; nil for a move the plan leaves out.
        let requestID: String?
    }
    let span: DateInterval
    /// The move whose row heads the line: its 기타 field opens there.
    let head: UUID
    /// Every move the line stands for, its head's first.
    let members: [Member]

    /// The line among `lines` that stands for the move `movementID` shown by `requestID`.
    static func line(holding movementID: UUID, requestID: String?, in lines: [RecallGroundLine]) -> RecallGroundLine? {
        lines.first { $0.members.contains(.init(movementID: movementID, requestID: requestID)) }
    }
}

/// What every day's itinerary published of its lines on the ground, by day (`TripRecallDay.id`).
@MainActor @Observable final class RecallGroundLineBoard {
    private(set) var days: [String: [RecallGroundLine]] = [:]
    func publish(_ lines: [RecallGroundLine], day: String) {
        guard days[day, default: []] != lines else { return }
        days[day] = lines
    }
    /// The line on the ground that stands for a move, on any day shown.
    func line(holding movementID: UUID, requestID: String?) -> RecallGroundLine? {
        days.keys.sorted().lazy.compactMap { RecallGroundLine.line(holding: movementID, requestID: requestID, in: self.days[$0] ?? []) }.first
    }
}
