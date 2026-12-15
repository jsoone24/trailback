import Foundation

/// Finding a place by name: the trip map's search field, and anything else that lets the owner type a
/// place (a place stop, a moved photo's new spot).
///
/// One question (`PlaceSearchQuery`: the typed text, where the map is looking and where the trip went)
/// goes to every source at once; what they find is ranked together (`PlaceSearchRanking`) and comes
/// back best first. Sources, in the order they are trusted:
/// 1. the offline place store (`OfflinePlaceSearchSource`): landmarks, settlements, stations and
///    airports, in any language the store keeps;
/// 2. the trip's own names (`PlaceSearchListSource`): its landmark visits and named photo spots;
/// 3. a fallback (Apple, in the app) asked only when the others found little, and only when the
///    owner allowed it.
/// A source that cannot answer (a store on a drive that is not connected) is left out, with a note.
public struct PlaceSearch: Sendable {
    public var sources: [any PlaceSearchSource]
    /// Asked after the others, only when they found fewer than `fallbackBelow` places.
    public var fallback: (any PlaceSearchSource)?
    public var fallbackBelow: Int
    public var limit: Int
    /// How long the sources are waited for together. What has come in by then is shown at once; a
    /// source still out (a store whose drive macOS is still asking about) goes on loading, and its
    /// places join the list when they come. The place store's first search of a session took about
    /// 2 s on an external SSD (later ones 0.3–0.7 s), so the default leaves it room.
    public var patience: Duration
    /// How long the fallback waits for a source still out before it is decided without it. Until then
    /// a slow store can still find enough places for the fallback not to be asked.
    public var fallbackPatience: Duration

    public init(sources: [any PlaceSearchSource], fallback: (any PlaceSearchSource)? = nil, fallbackBelow: Int = 5, limit: Int = 10,
                patience: Duration = .seconds(3), fallbackPatience: Duration = .seconds(8)) {
        self.sources = sources; self.fallback = fallback; self.fallbackBelow = fallbackBelow; self.limit = limit
        self.patience = patience; self.fallbackPatience = max(patience, fallbackPatience)
    }

    /// What the sources find, the fallback included when it is asked, as soon as it is settled: every
    /// source has answered, or the ones still out have taken longer than `patience` and the fallback is
    /// decided without them (then `isLoading`, and their places are not in it).
    public func results(for query: PlaceSearchQuery) async throws -> PlaceSearchResponse {
        var last = PlaceSearchResponse(results: [], notes: [], isFinal: true)
        for try await response in updates(for: query) {
            last = response
            if response.isSettled { break }
        }
        // A cancelled reader's stream ends quietly; the caller hears of it here.
        try Task.checkCancellation()
        return last
    }

    /// The local sources' answer first (when they have all answered, or at `patience` with what has
    /// come), then each change worth showing: a late source's places, the fallback's when it is asked.
    /// The fallback is decided once the sources have found enough without it, once they have all
    /// answered, or at `fallbackPatience`. The last answer is `isFinal`. Ends at once, with nothing, for
    /// a query too short to search. Cancelling the task that reads it stops every source.
    public func updates(for query: PlaceSearchQuery) -> AsyncThrowingStream<PlaceSearchResponse, Error> {
        AsyncThrowingStream { continuation in
            let work = Task.detached(priority: .userInitiated) {
                do {
                    guard query.isSearchable else {
                        continuation.yield(PlaceSearchResponse(results: [], notes: [], isFinal: true)); continuation.finish(); return
                    }
                    try await Self.gather(sources: sources, fallback: fallback, fallbackBelow: fallbackBelow, limit: limit, patience: patience,
                                          fallbackPatience: fallbackPatience, query: query) { continuation.yield($0) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private enum Event: Sendable { case answered(Int, PlaceSearchBatch), patience, fallbackPatience, fallback(PlaceSearchBatch) }
    private enum FallbackState { case undecided, asking, done }

    /// Asks every source at once and reports each change worth showing (see `updates`).
    private static func gather(sources: [any PlaceSearchSource], fallback: (any PlaceSearchSource)?, fallbackBelow: Int, limit: Int,
                               patience: Duration, fallbackPatience: Duration, query: PlaceSearchQuery,
                               yield: @Sendable (PlaceSearchResponse) -> Void) async throws {
        try await withThrowingTaskGroup(of: Event.self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { .answered(index, try await Self.ask(source, query)) }
            }
            group.addTask { try await Task.sleep(for: patience); return .patience }
            if fallback != nil { group.addTask { try await Task.sleep(for: fallbackPatience); return .fallbackPatience } }
            var batches: [Int: PlaceSearchBatch] = [:], outstanding = Set(sources.indices)
            var patient = true, outOfPatience = false, fallbackState = FallbackState.undecided
            var fallbackBatch = PlaceSearchBatch()
            var shown: PlaceSearchResponse?
            func merged() -> PlaceSearchBatch {
                var all = PlaceSearchBatch()
                for index in sources.indices { if let batch = batches[index] { all.candidates += batch.candidates; all.notes.formUnion(batch.notes) } }
                return all
            }
            func response() -> PlaceSearchResponse {
                let local = merged()
                let loading = !outstanding.isEmpty
                return PlaceSearchResponse(results: PlaceSearchRanking.rank(local.candidates + fallbackBatch.candidates, query: query, limit: limit),
                                           notes: local.notes.union(fallbackBatch.notes), isFinal: !loading && fallbackState == .done,
                                           isLoading: loading, isSettled: fallbackState == .done)
            }
            // With no source to wait for, the first pass answers at once.
            var event: Event? = nil
            if !sources.isEmpty { event = try await group.next() }
            var first = true
            while first || event != nil {
                first = false
                switch event {
                case .answered(let index, let batch)?: batches[index] = batch; outstanding.remove(index)
                case .patience?: patient = false
                case .fallbackPatience?: outOfPatience = true
                case .fallback(let batch)?: fallbackBatch = batch; fallbackState = .done
                case nil: break
                }
                // Still waiting on the sources together: nothing is shown yet.
                if outstanding.isEmpty || !patient {
                    if fallbackState == .undecided {
                        // More places can only keep the count: enough now is enough for good.
                        if let fallback, PlaceSearchRanking.rank(merged().candidates, query: query, limit: limit).count < fallbackBelow {
                            if outstanding.isEmpty || outOfPatience {
                                fallbackState = .asking
                                group.addTask { .fallback(try await Self.ask(fallback, query)) }
                            }
                        } else { fallbackState = .done }
                    }
                    try Task.checkCancellation()
                    let answer = response()
                    if answer != shown { yield(answer); shown = answer }
                    if answer.isFinal { group.cancelAll(); return }
                }
                event = try await group.next()
            }
        }
    }

    /// One source's answer; a source that fails finds nothing, a cancellation stops them all.
    static func ask(_ source: any PlaceSearchSource, _ query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
        do { return try await source.candidates(for: query) }
        catch is CancellationError { throw CancellationError() }
        catch { return PlaceSearchBatch() }
    }
}

// MARK: - The question and the answer

/// Where the map looks and where the trip went: what "near" means for ranking.
public struct PlaceSearchContext: Sendable, Equatable {
    public var viewCenter: GeoCoordinate?
    /// The longer side of the visible map, in metres.
    public var viewSpanMetres: Double?
    /// A sample of the trip's photo spots (a few hundred at most).
    public var tripPoints: [GeoCoordinate]
    public init(viewCenter: GeoCoordinate? = nil, viewSpanMetres: Double? = nil, tripPoints: [GeoCoordinate] = []) {
        self.viewCenter = viewCenter; self.viewSpanMetres = viewSpanMetres; self.tripPoints = tripPoints
    }
}

public struct PlaceSearchQuery: Sendable, Equatable {
    public let text: String
    public let folded: PlaceSearchText.Folded
    public var context: PlaceSearchContext
    public init(_ text: String, context: PlaceSearchContext = PlaceSearchContext()) {
        self.text = text; self.folded = PlaceSearchText.Folded(text); self.context = context
    }
    /// Two letters or more, or one Hangul, kana or Han character (a whole word there).
    public var isSearchable: Bool {
        let count = folded.compact.count
        return count >= 2 || (count == 1 && folded.compact.unicodeScalars.allSatisfy(PlaceSearchText.isIdeographicOrSyllabic))
    }
}

/// What kind of place a result is.
public enum PlaceSearchKind: String, Sendable, Hashable, Codable {
    case landmark, settlement, station, airport
    /// A landmark the trip's photos were recognised at.
    case visit
    /// A spot the trip's photos were taken at, named at the last 다시 계산.
    case photoSpot
    /// A place the owner connected the trip's photos to.
    case tripPlace
    /// Found by Apple Maps.
    case apple

    public var isTripOwn: Bool { self == .visit || self == .photoSpot || self == .tripPlace }
}

/// A box in degrees: a place's footprint, for the camera to fit and for photos near it.
public struct PlaceSearchBounds: Hashable, Sendable, Codable {
    public var south: Double, west: Double, north: Double, east: Double
    public init(south: Double, west: Double, north: Double, east: Double) {
        self.south = south; self.west = west; self.north = north; self.east = east
    }
    /// Nil for a box that is a point (a place mapped as a node).
    public init?(_ box: E7Box) {
        guard box.north > box.south || box.east > box.west else { return nil }
        self.init(south: Double(box.south) / 1e7, west: Double(box.west) / 1e7, north: Double(box.north) / 1e7, east: Double(box.east) / 1e7)
    }
    public var corners: [GeoCoordinate] {
        [(south, west), (north, east)].compactMap { try? GeoCoordinate(latitude: $0.0, longitude: $0.1) }
    }
    /// Half the box's diagonal, in metres.
    public var radiusMetres: Double {
        guard let a = corners.first, let b = corners.last else { return 0 }
        return PlaceSearchRanking.metres(a, b) / 2
    }
    /// Within the box, or within `margin` metres of it.
    public func contains(_ coordinate: GeoCoordinate, margin: Double = 0) -> Bool {
        let dLat = margin / 111_320
        let dLon = margin / max(1, 111_320 * cos(coordinate.latitude * .pi / 180))
        return coordinate.latitude >= south - dLat && coordinate.latitude <= north + dLat
            && coordinate.longitude >= west - dLon && coordinate.longitude <= east + dLon
    }
}

/// One place a source found, before ranking.
public struct PlaceSearchCandidate: Identifiable, Equatable, Sendable {
    /// Stable across sources for one place: "place:<osm key>", "stop:<id>", "airport:<id>", "visit:<uuid>"…
    public var id: String
    /// Every name it goes by (local, Korean, English, codes); the query is matched against all.
    public var names: [String]
    /// The name shown: Korean when it has one, else English, else the local name.
    public var title: String
    public var kind: PlaceSearchKind
    public var placeClass: OfflinePlaceClass?
    public var coordinate: GeoCoordinate
    public var bounds: PlaceSearchBounds?
    /// 0–100: how well known it is.
    public var importance: Int
    /// The trip photos it stands for (a visit's or a spot's photos).
    public var photoIDs: [UUID]
    /// Shown after the kind (a ferry terminal, an airport's code).
    public var detail: String?
    /// The source matched it itself (Apple, by an address or another language): kept as a match inside
    /// the name when none of its names matches the query.
    public var answersQuery: Bool
    /// The place store's names for it by language, when the source has them: the local name is read
    /// beside `title` in a list (`OfflineNames.original`). `title` and `names` stay what is shown and matched.
    public var placeNames: OfflineNames?

    public init(id: String, names: [String], title: String, kind: PlaceSearchKind, placeClass: OfflinePlaceClass? = nil,
                coordinate: GeoCoordinate, bounds: PlaceSearchBounds? = nil, importance: Int = 0, photoIDs: [UUID] = [], detail: String? = nil,
                answersQuery: Bool = false, placeNames: OfflineNames? = nil) {
        self.id = id; self.names = names; self.title = title; self.kind = kind; self.placeClass = placeClass
        self.coordinate = coordinate; self.bounds = bounds; self.importance = importance; self.photoIDs = photoIDs; self.detail = detail
        self.answersQuery = answersQuery; self.placeNames = placeNames
    }

    /// How far around it a photo counts as taken there: its footprint and 80 m, else a reach by kind.
    public var reachMetres: Double {
        if let bounds { return max(80, bounds.radiusMetres) }
        switch kind {
        case .airport: return 2_500
        case .station: return 300
        case .settlement: return placeClass?.settlementRadius ?? 2_000
        case .photoSpot: return 150
        case .landmark, .visit, .tripPlace, .apple: return 250
        }
    }
    /// Whether a photo taken at `coordinate` is near this place.
    public func isNear(_ point: GeoCoordinate) -> Bool {
        if let bounds { return bounds.contains(point, margin: 80) }
        return PlaceSearchRanking.metres(coordinate, point) <= reachMetres
    }
    /// How much the map shows around it when it has no footprint to fit.
    public var cameraRadiusMetres: Double {
        switch kind {
        case .airport: 3_000
        case .station: 500
        case .settlement: min(8_000, placeClass?.settlementRadius ?? 2_000)
        case .photoSpot: 300
        case .landmark, .visit, .tripPlace, .apple: 400
        }
    }
}

public enum PlaceSearchNote: String, Sendable, Hashable {
    /// The place store is not connected (its drive unplugged) or cannot be read.
    case placeStoreMissing
    /// The drive holding the place store is there but macOS has not allowed this app to read it.
    case placeStoreDenied
    /// The store's name list (made by the build tool) is not beside it, or was made from another build:
    /// only places near the map and the trip are found.
    case placeSearchListMissing
}

/// One source's answer.
public struct PlaceSearchBatch: Sendable {
    public var candidates: [PlaceSearchCandidate]
    public var notes: Set<PlaceSearchNote>
    public init(candidates: [PlaceSearchCandidate] = [], notes: Set<PlaceSearchNote> = []) { self.candidates = candidates; self.notes = notes }
}

public struct PlaceSearchResult: Identifiable, Equatable, Sendable {
    public var place: PlaceSearchCandidate
    public var match: PlaceSearchText.Match
    /// The name the query matched, when it is not the title (an English or local name).
    public var matchedName: String?
    public var score: Double
    public var id: String { place.id }
    /// "궁전", "역", "다녀간 명소"…
    public var kindLabel: String { PlaceSearchText.kindLabel(place.kind, placeClass: place.placeClass) }
}

public struct PlaceSearchResponse: Sendable, Equatable {
    public var results: [PlaceSearchResult]
    public var notes: Set<PlaceSearchNote>
    /// Nothing more will come: every source, and the fallback when asked, has answered.
    public var isFinal: Bool
    /// A source that took longer than the search's patience is still being asked; its places join
    /// a later answer.
    public var isLoading = false
    /// The fallback is decided and, when asked, has answered: only a late source's places can still
    /// join the list.
    public var isSettled = true
}

/// Anything that finds places by name.
public protocol PlaceSearchSource: Sendable {
    func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch
}

/// Places held in memory (the trip's own names): those any of whose names match.
public struct PlaceSearchListSource: PlaceSearchSource {
    public let places: [PlaceSearchCandidate]
    public init(_ places: [PlaceSearchCandidate]) { self.places = places }
    public func candidates(for query: PlaceSearchQuery) async throws -> PlaceSearchBatch {
        var found: [PlaceSearchCandidate] = []
        for (index, place) in places.enumerated() {
            if index % 512 == 0 { try Task.checkCancellation() }
            if PlaceSearchText.match(query.folded, names: place.names) != nil { found.append(place) }
        }
        return PlaceSearchBatch(candidates: found)
    }
}

// MARK: - Names

public enum PlaceSearchText {
    /// A name as compared: lower case, without accents, full-width letters made plain, ligatures spelt
    /// out, and anything that is not a letter, digit or mark a single space. Any script.
    public static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        var out = String.UnicodeScalarView()
        var gap = false
        for scalar in folded.unicodeScalars {
            if let spelt = spelling[scalar] {
                if gap, !out.isEmpty { out.append(" ") }; gap = false
                out.append(contentsOf: spelt.unicodeScalars); continue
            }
            if isWordScalar(scalar) {
                if gap, !out.isEmpty { out.append(" ") }; gap = false
                out.append(scalar)
            } else { gap = true }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    /// Letters the folding above keeps as they are, spelt the way they are typed without them.
    static let spelling: [Unicode.Scalar: String] = [
        "æ": "ae", "œ": "oe", "ø": "o", "đ": "d", "ð": "d", "ł": "l", "þ": "th", "ı": "i", "ħ": "h", "ŧ": "t", "ŋ": "ng",
    ]

    static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber, .letterNumber, .otherNumber: return true
        default: return false
        }
    }

    /// Hangul, kana and Han: one character is already a word.
    public static func isIdeographicOrSyllabic(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xAC00...0xD7A3, 0x1100...0x11FF, 0x3130...0x318F, // Hangul
             0x3040...0x30FF, 0x31F0...0x31FF,                     // kana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }

    /// A text folded once, with its words and its letters run together.
    public struct Folded: Sendable, Equatable, Hashable {
        public let text: String
        public let words: [String]
        /// The words without the spaces between them: "해돋이 탑" and "해돋이탑" are one name.
        public let compact: String
        public init(_ raw: String) {
            text = PlaceSearchText.fold(raw)
            words = text.split(separator: " ").map(String.init)
            compact = words.joined()
        }
    }

    /// How well a name answers a query, best last.
    public enum Match: Int, Comparable, Sendable, Hashable {
        /// The query is inside the name ("탑" in "해돋이탑").
        case contains = 1
        /// Every word of the query starts a word of the name ("tower eiffel").
        case words
        /// The name starts with the query ("전망" for "전망대").
        case prefix
        /// The name is the query.
        case exact
        public static func < (a: Match, b: Match) -> Bool { a.rawValue < b.rawValue }
        /// Its share of a result's score.
        var weight: Double {
            switch self { case .exact: 1; case .prefix: 0.8; case .words: 0.65; case .contains: 0.45 }
        }
    }

    public static func match(_ query: Folded, name: String) -> Match? {
        match(query, Folded(name))
    }
    static func match(_ query: Folded, _ name: Folded) -> Match? {
        guard !query.compact.isEmpty, !name.compact.isEmpty else { return nil }
        if name.compact == query.compact { return .exact }
        if name.compact.hasPrefix(query.compact) { return .prefix }
        if query.words.allSatisfy({ word in name.words.contains { $0.hasPrefix(word) } }) { return .words }
        if query.compact.count >= 2, name.compact.contains(query.compact) { return .contains }
        return nil
    }
    /// The best match among names, and the name that gave it.
    public static func match(_ query: Folded, names: [String]) -> (match: Match, name: String)? {
        var best: (match: Match, name: String)?
        for name in names {
            guard let match = match(query, name: name) else { continue }
            if best == nil || match > best!.match { best = (match, name) }
            if match == .exact { break }
        }
        return best
    }

    /// The kind in the owner's words.
    public static func kindLabel(_ kind: PlaceSearchKind, placeClass: OfflinePlaceClass?) -> String {
        switch kind {
        case .visit: return String(localized: "다녀간 명소")
        case .photoSpot: return String(localized: "사진 찍은 곳")
        case .tripPlace: return String(localized: "여행 장소")
        case .apple: return String(localized: "Apple 지도")
        case .airport: return String(localized: "공항")
        case .station: return String(localized: "역")
        case .landmark, .settlement: return placeClass.map(classLabel) ?? (kind == .landmark ? String(localized: "명소") : String(localized: "지명"))
        }
    }
    static func classLabel(_ placeClass: OfflinePlaceClass) -> String {
        switch placeClass {
        case .city, .town: String(localized: "도시")
        case .village, .hamlet: String(localized: "마을")
        case .borough: String(localized: "구")
        case .suburb, .quarter, .neighbourhood: String(localized: "동네")
        case .locality: String(localized: "지명")
        case .square: String(localized: "광장")
        case .island, .islet, .archipelago: String(localized: "섬")
        case .protectedArea: String(localized: "보호구역")
        case .adminArea: String(localized: "행정구역")
        case .aerodrome: String(localized: "공항")
        case .attraction: String(localized: "명소")
        case .museum: String(localized: "박물관")
        case .viewpoint: String(localized: "전망대")
        case .themePark: String(localized: "테마파크")
        case .zoo: String(localized: "동물원")
        case .aquarium: String(localized: "수족관")
        case .gallery: String(localized: "미술관")
        case .artwork: String(localized: "예술 작품")
        case .historic, .ruins, .archaeologicalSite: String(localized: "유적")
        case .castle: String(localized: "성")
        case .monument, .memorial, .obelisk: String(localized: "기념물")
        case .park: String(localized: "공원")
        case .garden: String(localized: "정원")
        case .stadium: String(localized: "경기장")
        case .waterPark: String(localized: "워터파크")
        case .placeOfWorship, .temple, .shrine: String(localized: "사원")
        case .theatre: String(localized: "극장")
        case .artsCentre: String(localized: "문화 시설")
        case .marketplace: String(localized: "시장")
        case .tower: String(localized: "탑")
        case .lighthouse: String(localized: "등대")
        case .observatory: String(localized: "천문대")
        case .cathedral: String(localized: "대성당")
        case .church: String(localized: "교회")
        case .mosque: String(localized: "모스크")
        case .synagogue: String(localized: "회당")
        case .palace: String(localized: "궁전")
        case .peak: String(localized: "산")
        case .volcano: String(localized: "화산")
        case .waterfall: String(localized: "폭포")
        }
    }
}

// MARK: - Ranking

public enum PlaceSearchRanking {
    /// Best first: how well a name matches, then closeness to the map's view and to the trip, then how
    /// well known the place is; the trip's own places a little ahead. Two finds of one place (the same
    /// name within 500 m, from two sources) are one result, keeping the better one's footprint and photos.
    /// Ties: nearer the view first, then by title and id, so the order never depends on the sources'.
    public static func rank(_ candidates: [PlaceSearchCandidate], query: PlaceSearchQuery, limit: Int = 10) -> [PlaceSearchResult] {
        let context = query.context
        let viewScale = max(5_000, context.viewSpanMetres ?? 0)
        var scored: [(result: PlaceSearchResult, viewDistance: Double)] = []
        var seen = Set<String>()
        for candidate in candidates where seen.insert(candidate.id).inserted {
            guard let found = PlaceSearchText.match(query.folded, names: candidate.names)
                    ?? (candidate.answersQuery ? (.contains, candidate.title) : nil) else { continue }
            let viewDistance = context.viewCenter.map { metres($0, candidate.coordinate) } ?? .infinity
            let nearView = viewDistance.isFinite ? 1 / (1 + viewDistance / viewScale) : 0
            let tripDistance = context.tripPoints.lazy.map { metres($0, candidate.coordinate) }.min()
            let nearTrip = tripDistance.map { 1 / (1 + $0 / 30_000) } ?? 0
            let importance = Double(max(0, min(100, candidate.importance))) / 100
            let score = 0.5 * found.match.weight + 0.15 * nearView + 0.15 * nearTrip + 0.2 * importance + (candidate.kind.isTripOwn ? 0.08 : 0)
            let matched = PlaceSearchText.fold(found.name) == PlaceSearchText.fold(candidate.title) ? nil : found.name
            scored.append((PlaceSearchResult(place: candidate, match: found.match, matchedName: matched, score: score), viewDistance))
        }
        scored.sort { a, b in
            if a.result.score != b.result.score { return a.result.score > b.result.score }
            if a.viewDistance != b.viewDistance { return a.viewDistance < b.viewDistance }
            if a.result.place.title != b.result.place.title { return a.result.place.title < b.result.place.title }
            return a.result.id < b.result.id
        }
        var kept: [PlaceSearchResult] = []
        for (result, _) in scored {
            let key = PlaceSearchText.Folded(result.place.title).compact
            if let index = kept.firstIndex(where: { PlaceSearchText.Folded($0.place.title).compact == key
                    && metres($0.place.coordinate, result.place.coordinate) <= 500 }) {
                if kept[index].place.bounds == nil { kept[index].place.bounds = result.place.bounds }
                let photos = Set(kept[index].place.photoIDs)
                kept[index].place.photoIDs += result.place.photoIDs.filter { !photos.contains($0) }
                continue
            }
            guard kept.count < limit else { continue }
            kept.append(result)
        }
        return kept
    }

    /// Great-circle metres.
    public static func metres(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
        let radians = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * radians, dLon = (b.longitude - a.longitude) * radians
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_008.8 * asin(min(1, sqrt(h)))
    }
}
