import Foundation

/// Why a road lookup could not connect one hop, as the directions found it: who was asked, with
/// which mode, how long the photos allow and what went wrong. Display only; never stored.
public struct RecallHopLookupFailure: Equatable, Sendable {
    public enum Cause: Equatable, Sendable {
        /// No provider returned a way between the two places.
        case noRoute
        /// A way exists but needs far more time than the photos allow (the quickest one found).
        case tooSlow(routeSeconds: TimeInterval)
        /// The library keeps no OpenStreetMap area around the hop.
        case noMapData
        /// The provider cannot draw this mode.
        case unsupportedMode
        /// The provider could not be reached.
        case unreachable
        /// The provider could not place the start or the end.
        case noPosition
        /// No retained railway joins the two photos.
        case noRailway
        /// The whole route through the owner's pins does not fit between the photos.
        case pinsDoNotFit
    }
    /// Short provider names in the order they were asked: "OSM".
    public let providers: [String]
    public let mode: TravelMode
    /// Time between the two photos; nil for a pin without a time.
    public let photoSeconds: TimeInterval?
    public let cause: Cause
    public init(providers: [String], mode: TravelMode, photoSeconds: TimeInterval?, cause: Cause) {
        self.providers = providers; self.mode = mode; self.photoSeconds = photoSeconds; self.cause = cause
    }

    /// The more telling of two causes for one hop: a route that does not fit says the most (the
    /// quickest such route), a provider without an answer the least.
    public static func preferred(_ a: Cause?, _ b: Cause) -> Cause {
        guard let a else { return b }
        func rank(_ cause: Cause) -> Int {
            switch cause {
            case .tooSlow: 6
            case .noRoute: 5
            case .noRailway, .pinsDoNotFit: 4
            case .noMapData: 3
            case .noPosition: 2
            case .unsupportedMode: 1
            case .unreachable: 0
            }
        }
        if case .tooSlow(let x) = a, case .tooSlow(let y) = b { return .tooSlow(routeSeconds: min(x, y)) }
        return rank(b) > rank(a) ? b : a
    }
}

/// Why a hop between two photos has no drawn route, said in one Korean sentence on the map's "?"
/// badge and in the itinerary's hop row.
public enum RecallUnknownHopReason: Equatable, Sendable {
    /// The road plan left the move out before any lookup.
    case skipped(RecallRoadRoutingSkip.Reason, seconds: TimeInterval, meters: Double)
    /// The plan could not use the move's positions; the plan's own sentence.
    case evidence(String)
    /// More positions than one lookup takes (129).
    case tooManyWaypoints
    /// A lookup was made and failed.
    case lookup(RecallHopLookupFailure)
    /// A faint unknown link between two records with no move of the analysis behind it.
    case connector(seconds: TimeInterval, meters: Double)

    public var sentence: String {
        switch self {
        case .skipped(let reason, let seconds, let meters):
            switch reason {
            case .longGap: return String(localized: "6시간 넘게 기록이 없어 길찾기를 하지 않았습니다")
            case .uncertainLocation: return String(localized: "사진 위치가 확실하지 않아 길찾기를 하지 않았습니다")
            case .insufficientEvidence: return String(localized: "위치 기록이 부족해 길찾기를 하지 않았습니다")
            case .tooManyPoints: return String(localized: "위치가 2,000곳을 넘어 길찾기를 하지 않았습니다")
            case .nearby: return String(localized: "가까운 곳 사이라 길찾기를 하지 않았습니다")
            case .nonRoadOnly: return String(localized: "도로로 다닌 구간으로 보이지 않아 길찾기를 하지 않았습니다")
            case .roadTimeConflict:
                return String(localized: "사진 사이 \(String(describing: RecallUnknownHopText.duration(seconds)))에 \(String(describing: RecallUnknownHopText.distance(meters)))라 도로로는 갈 수 없어 길찾기를 하지 않았습니다")
            }
        case .evidence(let text): return AppLanguage.shown(text)
        case .tooManyWaypoints: return String(localized: "경유점이 129곳을 넘어 길찾기를 하지 않았습니다")
        case .connector(let seconds, let meters):
            return String(localized: "사진 사이 \(String(describing: RecallUnknownHopText.duration(seconds))), \(String(describing: RecallUnknownHopText.distance(meters))) 떨어져 있어 어떻게 이동했는지 알 수 없습니다")
        case .lookup(let failure): return RecallUnknownHopText.sentence(failure)
        }
    }
}

public enum RecallUnknownHopText {
    /// A word with its topic particle, 은 after a final consonant and 는 otherwise ("차량은", "걷기는").
    public static func topic(_ word: String) -> String {
        guard !AppLanguage.isEnglish else { return word }
        guard let last = word.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return word + "은(는)" }
        return word + ((last.value - 0xAC00) % 28 == 0 ? "는" : "은")
    }
    /// The owner's choices for a hop, in the order the menus show them.
    public static let choices: [TravelMode] = [.walking, .road, .cycling, .rail, .flight, .ferry]
    /// The one name of each mode, wherever the app shows one: menus, the trip editor, the itinerary and the map.
    public static func choiceTitle(_ mode: TravelMode) -> String {
        switch mode {
        case .walking: String(localized: "걷기"); case .road: String(localized: "차량"); case .cycling: String(localized: "자전거")
        case .rail: String(localized: "기차·지하철"); case .flight: String(localized: "비행기"); case .ferry: String(localized: "배"); case .unknown: String(localized: "모름")
        }
    }
    /// A provider as the owner knows it: the roads kept in the library are "저장한 지도".
    static func provider(_ name: String) -> String { name == "OSM" ? String(localized: "저장한 지도") : name }
    /// "걸어서", "차로", … as in "차로 2시간 거리".
    static func by(_ mode: TravelMode) -> String {
        switch mode {
        case .walking: String(localized: "걸어서"); case .road: String(localized: "차로"); case .cycling: String(localized: "자전거로")
        case .rail: String(localized: "기차로"); case .flight: String(localized: "비행기로"); case .ferry: String(localized: "배로"); case .unknown: ""
        }
    }
    /// "40분", "2시간", "2시간 10분", "1일 3시간".
    public static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 60 { return String(localized: "\(String(describing: minutes))분") }
        let hours = minutes / 60, rest = minutes % 60
        if hours >= 24 { return hours % 24 == 0 ? AppLanguage.days(hours / 24) : String(localized: "\(String(describing: AppLanguage.days(hours / 24))) \(String(describing: hours % 24))시간") }
        return rest == 0 || hours >= 10 ? String(localized: "\(String(describing: hours))시간") : String(localized: "\(String(describing: hours))시간 \(String(describing: rest))분")
    }
    /// "800m", "3.2km", "120km".
    public static func distance(_ meters: Double) -> String {
        if meters < 1_000 { return "\(max(1, Int(meters.rounded())))m" }
        if meters < 10_000 { return String(format: "%.1fkm", meters / 1_000) }
        return "\(Int((meters / 1_000).rounded()))km"
    }
    /// "저장한 지도가 경로를 찾지 못했습니다: 사진 사이 40분, 차로 2시간 거리".
    public static func sentence(_ failure: RecallHopLookupFailure) -> String {
        let providers = failure.providers.isEmpty ? [String(localized: "길찾기")] : failure.providers.map(provider)
        let subject: String
        if providers.count > 1 { subject = String(localized: "\(String(describing: providers.joined(separator: "·"))) 모두") }
        else { subject = String(localized: "\(String(describing: providers[0]))가") }
        var details: [String] = []
        if let seconds = failure.photoSeconds, seconds > 0 { details.append(String(localized: "사진 사이 \(String(describing: duration(seconds)))")) }
        let head: String
        switch failure.cause {
        case .noRoute: head = String(localized: "\(String(describing: subject)) 경로를 찾지 못했습니다")
        case .tooSlow(let route):
            head = String(localized: "\(String(describing: subject)) 경로를 찾지 못했습니다")
            details.append(String(localized: "\(String(describing: by(failure.mode))) \(String(describing: duration(route))) 거리"))
        case .noMapData: head = String(localized: "이 지역 지도가 아직 없어 직선으로 이었습니다")
        case .unsupportedMode: head = String(localized: "\(String(describing: topic(choiceTitle(failure.mode)))) 길찾기로 그릴 수 없습니다")
        case .unreachable: head = String(localized: "길찾기 서버에 연결하지 못했습니다")
        case .noPosition: head = String(localized: "\(String(describing: subject)) 출발지나 도착지를 찾지 못했습니다")
        case .noRailway: head = String(localized: "두 사진을 잇는 선로를 찾지 못했습니다")
        case .pinsDoNotFit: head = String(localized: "핀을 거치는 경로가 사진 사이 시간에 맞지 않습니다")
        }
        return details.isEmpty ? head : head + ": " + details.joined(separator: ", ")
    }
}

/// The "?" hops of a trip: one at the middle of each hop that has no drawn route. The maps and the
/// itinerary read the same list (`Table`), so they always agree; a map adds only the faint unknown
/// links no hop of the plan covers. Same rules for every region; nothing here asks a provider.
public enum RecallUnknownHops {
    /// A hop the directions could not connect or the plan left out.
    public struct Candidate: Equatable, Sendable {
        public let id: String
        public let movementID: UUID?
        public let requestID: String?
        public let start: Date, end: Date
        public let from: GeoCoordinate, to: GeoCoordinate
        public let reason: RecallUnknownHopReason
        /// A mode the owner chooses for it is routed: always for a request, for a move the plan left
        /// out only when its rules let a saved mode join it (`Unrouted.acceptsMode`).
        public let acceptsMode: Bool
        public init(id: String, movementID: UUID?, requestID: String?, start: Date, end: Date,
                    from: GeoCoordinate, to: GeoCoordinate, reason: RecallUnknownHopReason, acceptsMode: Bool) {
            self.id = id; self.movementID = movementID; self.requestID = requestID
            self.start = start; self.end = end; self.from = from; self.to = to; self.reason = reason; self.acceptsMode = acceptsMode
        }
    }
    /// A faint unknown link the map draws between two records.
    public struct Link: Equatable, Sendable {
        public let start: Date, end: Date
        public let from: GeoCoordinate, to: GeoCoordinate
        public init(start: Date, end: Date, from: GeoCoordinate, to: GeoCoordinate) {
            self.start = start; self.end = end; self.from = from; self.to = to
        }
    }
    public struct Span: Equatable, Sendable {
        public let id: UUID
        public let start: Date, end: Date
        public init(id: UUID, start: Date, end: Date) { self.id = id; self.start = start; self.end = end }
    }
    public struct Badge: Identifiable, Equatable, Sendable {
        public let id: String
        /// The move the owner's choice is saved on; nil when the analysis has none there.
        public let movementID: UUID?
        public let requestID: String?
        public let start: Date, end: Date
        public let coordinate: GeoCoordinate
        public let reason: RecallUnknownHopReason
        public let acceptsMode: Bool
        public var sentence: String { reason.sentence }
    }
    /// The trip's "?" hops in time order, found by request or by move in constant time.
    public struct Table: Sendable {
        public static let empty = Table(hops: [])
        public let hops: [Badge]
        private let byRequest: [String: Int]
        private let byMovement: [UUID: Int]
        init(hops: [Badge]) {
            self.hops = hops
            var requests: [String: Int] = [:], movements: [UUID: Int] = [:]
            for (index, hop) in hops.enumerated() {
                if let request = hop.requestID { if requests[request] == nil { requests[request] = index } }
                else if let movement = hop.movementID, movements[movement] == nil { movements[movement] = index }
            }
            byRequest = requests; byMovement = movements
        }
        /// The "?" of a request the directions could not connect.
        public func hop(request id: String) -> Badge? { byRequest[id].map { hops[$0] } }
        /// The "?" of a move the plan left out (it has no request).
        public func hop(movement id: UUID) -> Badge? { byMovement[id].map { hops[$0] } }
    }

    /// Time spans in start order, answering "does any overlap this time" without a scan of them all.
    struct Index {
        let items: [(start: Date, end: Date, index: Int)]
        let maxEnd: [Date]
        init(_ spans: [(start: Date, end: Date)]) {
            items = spans.enumerated().map { ($0.element.start, $0.element.end, $0.offset) }.sorted { $0.start < $1.start }
            var running = Date.distantPast
            maxEnd = items.map { running = max(running, $0.end); return running }
        }
        /// Indexes of the spans that overlap `start..<end`, in start order.
        func overlapping(_ start: Date, _ end: Date) -> [Int] {
            var low = 0, high = items.count
            while low < high { let mid = (low + high) / 2; if items[mid].start < end { low = mid + 1 } else { high = mid } }
            var result: [Int] = []
            var index = low - 1
            while index >= 0, maxEnd[index] > start {
                if items[index].end > start { result.append(items[index].index) }
                index -= 1
            }
            return result.reversed()
        }
    }

    /// The trip's "?" hops: every candidate whose time no drawn route covers (`covers`: stored routes,
    /// recorded tracks and train rides, which the maps draw instead), one per request and one per move
    /// the plan left out. A request in `previewing` is the owner trying a mode: its own result counts,
    /// whatever covers it.
    public static func table(candidates: [Candidate], covers: [(start: Date, end: Date)], previewing: Set<String> = []) -> Table {
        let drawn = Index(covers)
        var result: [Badge] = [], seenRequests = Set<String>(), seenMovements = Set<UUID>()
        for candidate in candidates.sorted(by: { ($0.start, $0.id) < ($1.start, $1.id) }) where candidate.end > candidate.start {
            if let request = candidate.requestID {
                guard previewing.contains(request) || drawn.overlapping(candidate.start, candidate.end).isEmpty,
                      seenRequests.insert(request).inserted else { continue }
            } else {
                guard drawn.overlapping(candidate.start, candidate.end).isEmpty else { continue }
                if let movement = candidate.movementID, !seenMovements.insert(movement).inserted { continue }
            }
            result.append(.init(id: candidate.id, movementID: candidate.movementID, requestID: candidate.requestID,
                start: candidate.start, end: candidate.end, coordinate: midpoint(candidate.from, candidate.to),
                reason: candidate.reason, acceptsMode: candidate.acceptsMode))
        }
        return Table(hops: result)
    }

    /// What a map shows: the trip's `hops` it shows, and a "?" on every faint unknown link none of them
    /// covers, tied to the move of the analysis it overlaps most. In time order.
    public static func badges(hops: [Badge], links: [Link], movements: [Span]) -> [Badge] {
        var result = hops, seenIDs = Set(hops.map(\.id))
        let covered = Index(hops.map { ($0.start, $0.end) })
        let moves = Index(movements.map { ($0.start, $0.end) })
        for link in links.sorted(by: { $0.start < $1.start }) where link.end > link.start {
            guard covered.overlapping(link.start, link.end).isEmpty else { continue }
            let movement = moves.overlapping(link.start, link.end).max { a, b in
                overlap(movements[a], link) < overlap(movements[b], link)
            }.map { movements[$0].id }
            let id = "unknown:\(link.start.timeIntervalSince1970):\(link.end.timeIntervalSince1970)"
            guard seenIDs.insert(id).inserted else { continue }
            result.append(.init(id: id, movementID: movement, requestID: nil, start: link.start, end: link.end,
                coordinate: midpoint(link.from, link.to),
                reason: .connector(seconds: link.end.timeIntervalSince(link.start), meters: GeoMath.distance(link.from, link.to)),
                acceptsMode: false))
        }
        return result.sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    }

    /// The badges inside the shown part of the map, at most `limit`, so MapKit gets a bounded number.
    public static func visible(_ badges: [Badge], limit: Int, contains: (GeoCoordinate) -> Bool) -> [Badge] {
        var shown: [Badge] = []
        for badge in badges where contains(badge.coordinate) {
            shown.append(badge)
            if shown.count >= limit { break }
        }
        return shown
    }

    static func overlap(_ span: Span, _ link: Link) -> TimeInterval {
        min(span.end, link.end).timeIntervalSince(max(span.start, link.start))
    }
    static func midpoint(_ a: GeoCoordinate, _ b: GeoCoordinate) -> GeoCoordinate {
        GeoMath.interpolate(a, b, fraction: 0.5) ?? a
    }
}
