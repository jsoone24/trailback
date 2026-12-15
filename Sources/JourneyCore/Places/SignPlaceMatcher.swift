import Foundation

/// A named thing of the offline place store a photo's sign text may name: a station, an airport, a
/// landmark or sight, or a settlement (only through a hashtag such as "#inArdenvale").
public struct SignPlaceCandidate: Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case airport, station, landmark, settlement }
    public let key: Int64
    public let kind: Kind
    public let names: OfflineNames
    public let point: E7Point
    /// How far the place reaches around its point, in metres (a settlement's reach, a footprint's size).
    public let radiusMeters: Double
    public init(key: Int64, kind: Kind, names: OfflineNames, point: E7Point, radiusMeters: Double) {
        self.key = key; self.kind = kind; self.names = names; self.point = point; self.radiusMeters = radiusMeters
    }
}

/// Where a photo can have been taken, from the trusted positions just before and after it: no farther
/// from each than a generous ground speed covers in the time between. Purely physical: no region data.
public struct SignPlaceArea: Equatable, Sendable {
    public struct Reach: Equatable, Sendable {
        public let centre: GeoCoordinate
        public let meters: Double
    }
    public let reaches: [Reach]
    /// The point a match is compared to when two places share a name: the app's estimate, else the nearest reach.
    public let expected: GeoCoordinate

    /// Generous on purpose: a fast train or a motorway, not a walk. A flight leaves no sign photo between its ends.
    public static let speedMetersPerSecond = 150_000.0 / 3600
    public static let minimumMeters = 2_000.0
    public static let maximumMeters = 150_000.0

    public static func reach(_ seconds: TimeInterval) -> Double {
        min(maximumMeters, max(minimumMeters, abs(seconds) * speedMetersPerSecond))
    }

    /// Trusted positions this close in time on both sides that stand this close together: the
    /// traveller was at that spot just before and just after, so the photo was taken within a walk of
    /// it (`returnSpeedMetersPerSecond` over the nearer of the two times, at least `returnMinimumMeters`).
    /// A departure board names where trains go; this keeps such a name from passing for the place.
    public static let returnWindow: TimeInterval = 30 * 60
    public static let returnAgreeMeters = 1_000.0
    public static let returnSpeedMetersPerSecond = 1.5
    public static let returnMinimumMeters = 1_500.0

    /// Nil when no trusted position is known within `window` on either side. `trusted` is in time order.
    public static func around(_ time: Date, trusted: [(time: Date, coordinate: GeoCoordinate)], estimate: GeoCoordinate?,
        window: TimeInterval = 12 * 3600) -> SignPlaceArea? {
        var low = 0, high = trusted.count   // the first trusted position after `time`
        while low < high { let middle = (low + high) / 2; if trusted[middle].time <= time { low = middle + 1 } else { high = middle } }
        let before = low > 0 && time.timeIntervalSince(trusted[low - 1].time) <= window ? trusted[low - 1] : nil
        let after = low < trusted.count && trusted[low].time.timeIntervalSince(time) <= window ? trusted[low] : nil
        var reaches = [before, after].compactMap { $0 }.map { Reach(centre: $0.coordinate, meters: reach($0.time.timeIntervalSince(time))) }
        guard let nearest = reaches.min(by: { $0.meters < $1.meters }) else { return nil }
        if let before, let after {
            let since = time.timeIntervalSince(before.time), until = after.time.timeIntervalSince(time)
            if since <= returnWindow, until <= returnWindow, GeoMath.distance(before.coordinate, after.coordinate) <= returnAgreeMeters,
               let middle = GeoMath.interpolate(before.coordinate, after.coordinate, fraction: 0.5) {
                reaches.append(Reach(centre: middle, meters: max(returnMinimumMeters, min(since, until) * returnSpeedMetersPerSecond)))
            }
        }
        return SignPlaceArea(reaches: reaches, expected: estimate ?? nearest.centre)
    }

    public func contains(_ coordinate: GeoCoordinate) -> Bool {
        reaches.allSatisfy { GeoMath.distance($0.centre, coordinate) <= $0.meters }
    }

    /// The box the store is asked about: the smallest reach's box (every match must lie inside it).
    public var box: E7Box {
        let smallest = reaches.min { $0.meters < $1.meters }!
        return OfflinePlaceGeometry.box(around: E7Point(latitude: smallest.centre.latitude, longitude: smallest.centre.longitude), metres: smallest.meters)
    }
}

/// Text read in a photo, reduced to what compares across scripts: compatibility forms, no case, no
/// accents, no punctuation. Hashtags are split at their capitals ("#inArdenvale" reads "in ardenvale").
public enum SignPlaceText {
    public static func normalized(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
            .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = "", space = true
        for scalar in folded.unicodeScalars {
            if CharacterSet.letters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar) {
                out.unicodeScalars.append(scalar); space = false
            } else if !space { out.append(" "); space = true }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }
    public static func tokens(_ text: String) -> [String] { normalized(text).split(separator: " ").map(String.init) }
    public static func compact(_ text: String) -> String { normalized(text).replacingOccurrences(of: " ", with: "") }

    /// The words of every hashtag in `text`, split where a small letter meets a capital, with a
    /// leading "in", "at" or "visit" dropped: "#inArdenvale" → ["ardenvale"], "#VisitHarrow" → ["harrow"].
    public static func hashtags(_ text: String) -> [String] {
        var result: [String] = []
        for word in text.split(whereSeparator: { $0.isWhitespace }) where word.hasPrefix("#") {
            var parts: [String] = [], current = ""
            for character in word.dropFirst() {
                guard character.isLetter || character.isNumber else { if !current.isEmpty { parts.append(current); current = "" }; continue }
                if character.isUppercase, let last = current.last, last.isLowercase { parts.append(current); current = "" }
                current.append(character)
            }
            if !current.isEmpty { parts.append(current) }
            var words = parts.map(normalized).filter { !$0.isEmpty }
            if let first = words.first, ["in", "at", "visit"].contains(first), words.count > 1 { words.removeFirst() }
            if !words.isEmpty { result.append(words.joined(separator: " ")) }
        }
        return result
    }

    /// A line with a clock time in it ("R12 15:17 Ardenvale"): a departure board or a timetable
    /// names where one goes, not where the photo was taken.
    public static func isTimetable(_ text: String) -> Bool {
        text.range(of: #"(^|[^0-9])([01]?[0-9]|2[0-3]):[0-5][0-9]([^0-9]|$)"#, options: .regularExpression) != nil
    }

    /// Whether the text holds no Latin letter: Hangul, kana, Han and the like, compared without spaces.
    static func isUnspaced(_ normalized: String) -> Bool {
        !normalized.unicodeScalars.contains { $0.isASCII && CharacterSet.letters.contains($0) }
            && normalized.unicodeScalars.contains { $0.properties.isIdeographic || (0xAC00...0xD7A3).contains($0.value) || (0x3040...0x30FF).contains($0.value) }
    }

    /// Words that name a kind of place, not a place: a name made only of these says nothing.
    static let generic: Set<String> = ["station", "estacion", "estacao", "gare", "bahnhof", "stazione", "airport", "aeropuerto", "aeroporto",
        "aeroport", "flughafen", "terminal", "museum", "museo", "musee", "museu", "park", "parque", "parc", "garden", "jardin", "jardim",
        "plaza", "praca", "place", "square", "piazza", "platz", "church", "iglesia", "igreja", "eglise", "kirche", "chiesa", "cathedral",
        "catedral", "temple", "palace", "palacio", "palais", "castle", "castillo", "castelo", "tower", "torre", "centro", "centre",
        "center", "city", "town", "old", "new", "north", "south", "east", "west", "main", "central", "street", "avenue", "avenida",
        "rua", "calle", "via", "road", "bridge", "puente", "ponte", "market", "mercado", "beach", "playa", "praia", "port", "puerto",
        "porto", "hotel", "hostel", "restaurant", "cafe", "bar", "shop", "store", "mall", "university", "school", "hospital", "police",
        "exit", "entrance", "information", "tourist", "the", "of", "de", "la", "el", "le", "del", "do", "da", "dos", "das", "san", "santa",
        "santo", "sao", "saint", "st", "ste", "monument", "memorial", "viewpoint", "mirador", "miradouro", "observatory", "overlook",
        "lookout", "waterfront", "harbour", "harbor", "pier", "top", "welcome", "to", "from", "at", "and", "a", "an", "역", "공항", "박물관", "공원", "호텔"]
    /// Words that mark a lodging's sign (any language the store's names use), for the block-place work.
    static let lodging: Set<String> = ["hotel", "hostel", "motel", "inn", "resort", "suites", "pousada", "posada", "pension", "albergo",
        "auberge", "guesthouse", "lodge", "ryokan", "호텔", "호스텔", "모텔", "리조트", "게스트하우스", "ホテル", "旅館", "酒店", "宾馆", "飯店"]
    public static func isLodging(_ text: String) -> Bool {
        let words = tokens(text), joined = compact(text)
        return words.contains(where: lodging.contains) || lodging.contains { !$0.unicodeScalars.allSatisfy(\.isASCII) && joined.contains($0) }
    }
}

/// One way a photo's text names a place of the store.
public struct SignPlaceMatch: Codable, Equatable, Sendable {
    public let name: String
    public let kind: SignPlaceCandidate.Kind
    public let key: Int64
    public let latitude: Double
    public let longitude: Double
    public let radiusMeters: Double
    /// The words of the photo the name was found in, as read.
    public let phrase: String
    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: latitude, longitude: longitude) }
}

public enum SignPlaceMatcher {
    /// The phrases text is matched in: each line, each line joined to the next (a name on two lines),
    /// and each hashtag. `minimumConfidence` drops what the recogniser itself doubted; a timetable's
    /// line (`SignPlaceText.isTimetable`) is left out.
    public static func phrases(_ lines: [(text: String, confidence: Double)], minimumConfidence: Double = 0.3) -> [String] {
        let kept = lines.filter { $0.confidence >= minimumConfidence && !SignPlaceText.isTimetable($0.text) }.map(\.text)
        var result: [String] = []
        for (index, line) in kept.enumerated() {
            result.append(line)
            if index + 1 < kept.count { result.append(line + " " + kept[index + 1]) }
        }
        return result
    }

    /// A name or phrase as it is compared: its words, the words joined by one space, and no spaces at all.
    struct Form {
        let words: [String]
        let joined: String
        let compact: String
        let unspaced: Bool
        init(_ text: String) {
            words = SignPlaceText.tokens(text); joined = words.joined(separator: " "); compact = words.joined()
            unspaced = SignPlaceText.isUnspaced(joined)
        }
        /// A name that can say which place it is: not only kind words, and long enough.
        /// One word besides kind words ("Ardenvale", "Harrow Station"): such a word is often a brand or a
        /// destination too, so it must stand close to where the traveller is known to have been.
        var isOneWord: Bool { !unspaced && Set(words.filter { !SignPlaceText.generic.contains($0) }).count == 1 }
        var isDistinct: Bool {
            guard !words.isEmpty, !words.allSatisfy(SignPlaceText.generic.contains) else { return false }
            if unspaced { return compact.count >= 2 }
            return words.filter { !SignPlaceText.generic.contains($0) }.joined().count >= (words.count == 1 ? 5 : 4)
        }
    }
    /// Store names repeat across the photos of a trip: each is reduced once.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var forms: [String: Form?] = [:]
    static func form(_ name: String) -> Form? {
        lock.withLock {
            if let known = forms[name] { return known }
            if forms.count > 400_000 { forms.removeAll(keepingCapacity: true) }
            let made = Form(name), kept = made.isDistinct ? made : nil
            forms[name] = kept
            return kept
        }
    }

    /// Whether the name stands in the phrase distinctly enough to say the photo shows that place: its
    /// words in a row, not only kind words ("station", "museo"), and long enough to be a name.
    /// `fuzzy` allows one wrong letter in eight on a long name (recognition noise).
    static func found(_ name: Form, in phrase: Form, fuzzy: Bool) -> Bool {
        if name.unspaced {
            // Two characters name a place only when they are the whole line ("가람"); otherwise three or more.
            return name.compact.count >= 3 ? phrase.compact.contains(name.compact) : phrase.compact == name.compact
        }
        let count = name.words.count, words = phrase.words
        // A one-word name ("Ardenvale", "Harrow Station") must be the line's only word that is not a kind
        // word or a number: in a sentence, a menu or a brand line the same word names nothing.
        let distinct = Set(name.words.filter { !SignPlaceText.generic.contains($0) })
        if distinct.count == 1 {
            let others = words.filter { word in word.contains(where: \.isLetter) && !SignPlaceText.generic.contains(word) && !distinct.contains(word) }
            // The model's pick may hold the name misspelt by the recogniser, and nothing else.
            guard others.isEmpty || (fuzzy && others.allSatisfy { close(distinct.first!, $0) || close(name.compact, $0) }) else { return false }
        }
        if words.count >= count {
            for start in 0...(words.count - count) where Array(words[start..<start + count]) == name.words { return true }
        }
        guard fuzzy, name.joined.count >= 8, let first = name.compact.first else { return false }
        // Recognition noise on a long name the local model picked out: the whole phrase, or as many words.
        if phrase.compact.first == first, close(name.compact, phrase.compact) { return true }
        guard words.count >= count else { return false }
        for start in 0...(words.count - count) {
            let window = words[start..<start + count].joined()
            if window.first == first, close(name.compact, window) { return true }
        }
        return false
    }
    static func found(_ name: String, in phrase: String, fuzzy: Bool) -> Bool {
        guard let form = form(name) else { return false }
        return found(form, in: Form(phrase), fuzzy: fuzzy)
    }

    static func close(_ a: String, _ b: String) -> Bool {
        let x = Array(a), y = Array(b)
        guard x.count >= 8, !y.isEmpty, abs(x.count - y.count) <= x.count / 8 else { return false }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var previous = row[0]; row[0] = i
            for j in 1...y.count {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (x[i - 1] == y[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[y.count] <= x.count / 8
    }

    /// How far from a trusted position a one-word name may be.
    public static let oneWordMeters = 10_000.0

    static func weight(_ kind: SignPlaceCandidate.Kind) -> Int {
        switch kind { case .airport: 3; case .station: 2; case .landmark: 2; case .settlement: 0 }
    }

    /// The one place the phrases name within the area, or nil when none does or two different places
    /// do equally well. Settlements count only through hashtags (a road sign names towns one is not in).
    /// The longer the name found, the better; then airports, stations and landmarks; then the one
    /// nearer where the app expected the photo. Same-named rows within 1 km are one place. The place
    /// is named in `languages` (`OfflineNames.preferred`): the reader's language, else its own name.
    public static func match(phrases: [String], hashtags: [String], candidates: [SignPlaceCandidate], area: SignPlaceArea,
        fuzzy: Bool = false, languages: [String] = AppLanguage.placeNameLanguages) -> SignPlaceMatch? {
        var hits: [(score: Int, distance: Double, candidate: SignPlaceCandidate, name: String, phrase: String)] = []
        let phraseForms = phrases.map { ($0, Form($0)) }, tagForms = hashtags.map { ($0, Form($0)) }
        // A spaced name is looked at only when its first word is in the text (or the model's pick is fuzzy).
        let present = Set((phraseForms + tagForms).flatMap(\.1.words))
        let compacts = (phraseForms + tagForms).map(\.1.compact)
        for candidate in candidates {
            var best: (Int, String, String)?
            let near = candidate.point.coordinate.map { point in area.reaches.contains { GeoMath.distance($0.centre, point) <= oneWordMeters } } ?? false
            for name in [candidate.names.name, candidate.names.en, candidate.names.ko] {
                guard let name, !name.isEmpty, let form = form(name), near || !form.isOneWord else { continue }
                if form.unspaced { guard compacts.contains(where: { $0.contains(form.compact) }) else { continue } }
                else if !fuzzy { guard let first = form.words.first, present.contains(first) else { continue } }
                let sources = candidate.kind == .settlement ? tagForms : phraseForms + tagForms
                guard let phrase = sources.first(where: { found(form, in: $0.1, fuzzy: fuzzy) }) else { continue }
                if best == nil || form.compact.count > best!.0 { best = (form.compact.count, name, phrase.0) }
            }
            guard let (length, name, phrase) = best, let coordinate = candidate.point.coordinate, area.contains(coordinate) else { continue }
            hits.append((length * 10 + weight(candidate.kind), GeoMath.distance(area.expected, coordinate), candidate, name, phrase))
        }
        let ordered = hits.sorted { $0.score != $1.score ? $0.score > $1.score : $0.distance != $1.distance ? $0.distance < $1.distance : $0.candidate.key < $1.candidate.key }
        guard let top = ordered.first, let topPoint = top.candidate.point.coordinate else { return nil }
        // Another place as good, not the same one: unless the first is much nearer, the text does not say which.
        if let rival = ordered.dropFirst().first(where: { $0.score == top.score && ($0.candidate.point.coordinate.map { GeoMath.distance($0, topPoint) } ?? 0) > 1_000 }),
           top.distance > rival.distance * 0.5 { return nil }
        return SignPlaceMatch(name: top.candidate.names.preferred(languages) ?? top.name, kind: top.candidate.kind, key: top.candidate.key,
            latitude: topPoint.latitude, longitude: topPoint.longitude, radiusMeters: top.candidate.radiusMeters, phrase: top.phrase)
    }
}

extension OfflinePlaceStore.Reader {
    /// Every named station, airport, landmark and settlement in `box`, for matching sign text. A reader
    /// of a hosted pack, which holds no stops, gives no stations.
    public func signCandidates(in box: E7Box) throws -> [SignPlaceCandidate] {
        var result: [SignPlaceCandidate] = []
        let bounds = [box.east, box.west, box.north, box.south]
        // Everything but squares.
        try rows.places(meeting: box, OfflinePlaceKinds(settlements: true, islands: true, open: 0, landmarks: 0), details: false) { row in
            guard let placeClass = OfflinePlaceClass(rawValue: row.placeClass), !row.names.isEmpty else { return }
            let radius = placeClass.settlementRadius ?? max(100, min(2_000, Double(row.areaSquareMetres).squareRoot()))
            result.append(.init(key: row.key, kind: placeClass.isLandmark ? .landmark : .settlement, names: row.names,
                point: row.point, radiusMeters: radius))
        }
        let stations: Set<OfflineStopKind> = [.station, .halt, .ferryTerminal, .stopArea]
        if holdsTransit {
            try connection.rows("SELECT s.id, s.kind, s.lat, s.lon, s.name, s.name_ko, s.name_en FROM stop_box b JOIN stop s ON s.id = b.id WHERE b.min_lon <= ?1 AND b.max_lon >= ?2 AND b.min_lat <= ?3 AND b.max_lat >= ?4", bounds) { row in
                guard let kind = OfflineStopKind(rawValue: Int(row.int(1))), stations.contains(kind) else { return }
                let names = OfflineNames(name: row.text(4), ko: row.text(5), en: row.text(6))
                guard !names.isEmpty else { return }
                result.append(.init(key: row.int(0), kind: .station, names: names, point: E7Point(lat: Int32(row.int(2)), lon: Int32(row.int(3))), radiusMeters: 300))
            }
        }
        for airport in try airports(in: box) where !airport.names.isEmpty {
            result.append(.init(key: airport.id, kind: .airport, names: airport.names, point: airport.point,
                radiusMeters: max(500, min(3_000, Double(airport.areaSquareMetres).squareRoot()))))
        }
        return result
    }
}

/// One reader of the place store for a run of sign matching, asked from one task at a time.
public final class SignPlaceStoreLookup: @unchecked Sendable {
    private let lock = NSLock()
    private let store: OfflinePlaceStore
    private var reader: OfflinePlaceStore.Reader?
    public init(_ store: OfflinePlaceStore) { self.store = store }
    /// Nothing outside the area the store was built for: there it knows nothing.
    public func candidates(in box: E7Box) throws -> [SignPlaceCandidate] {
        try lock.withLock {
            guard store.covers(E7Point(lat: Int32(box.south), lon: Int32(box.west))), store.covers(E7Point(lat: Int32(box.north), lon: Int32(box.east))) else { return [] }
            if reader == nil { reader = try store.reader() }
            return try reader!.signCandidates(in: box)
        }
    }
}
