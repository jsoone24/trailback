import Foundation

/// The kinds of public-transport line the place store keeps, numbered as stored.
public enum OfflineTransitMode: Int, CaseIterable, Sendable, Codable {
    case subway = 1, train, lightRail, tram, monorail, bus, trolleybus, ferry

    /// The `route=*` value of an OpenStreetMap route relation.
    public init?(osm value: String) {
        switch value {
        case "subway": self = .subway
        case "train": self = .train
        case "light_rail": self = .lightRail
        case "tram": self = .tram
        case "monorail": self = .monorail
        case "bus": self = .bus
        case "trolleybus": self = .trolleybus
        case "ferry": self = .ferry
        default: return nil
        }
    }
    public var set: TransitModeSet { TransitModeSet(rawValue: 1 << rawValue) }
    /// Rail and ferry lines keep their own geometry; bus lines only their ways and stops.
    public var hasGeometry: Bool { self != .bus && self != .trolleybus }
}

public struct TransitModeSet: OptionSet, Sendable, Hashable, Codable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let subway = OfflineTransitMode.subway.set, train = OfflineTransitMode.train.set
    public static let lightRail = OfflineTransitMode.lightRail.set, tram = OfflineTransitMode.tram.set
    public static let monorail = OfflineTransitMode.monorail.set, bus = OfflineTransitMode.bus.set
    public static let trolleybus = OfflineTransitMode.trolleybus.set, ferry = OfflineTransitMode.ferry.set
    public static let rail: TransitModeSet = [.subway, .train, .lightRail, .tram, .monorail]
    public static let road: TransitModeSet = [.bus, .trolleybus]
    public static let all: TransitModeSet = [.rail, .road, .ferry]
    public var modes: [OfflineTransitMode] { OfflineTransitMode.allCases.filter { contains($0.set) } }
}

/// What a stop row is, numbered as stored.
public enum OfflineStopKind: Int, Sendable, Codable {
    case station = 1, halt, tramStop, subwayEntrance, stopPosition, platform, busStop, ferryTerminal
    /// A `public_transport=stop_area` relation: the station that names the stops in it.
    case stopArea
    /// A route member with no stop tag of its own.
    case member
}

/// What a place row is, numbered as stored. 1–15 are settlements and other named areas, the rest
/// landmarks and sights. A protected area (a national park, a nature reserve), an archipelago and an
/// administrative area (from admin level 3: a state, a county, a municipality) are areas that name
/// what lies inside their outline, never settlements; `aerodrome` is an airport's area as the airport
/// table holds it, never a place row.
public enum OfflinePlaceClass: Int, Sendable, Codable, CaseIterable {
    case city = 1, town, village, hamlet, borough, suburb, quarter, neighbourhood, locality, square, island, islet
    case protectedArea, archipelago, adminArea, aerodrome
    case attraction = 20, museum, viewpoint, themePark, zoo, aquarium, gallery, artwork
    case historic = 30, castle, monument, memorial, ruins, archaeologicalSite
    case park = 40, garden, stadium, waterPark
    case placeOfWorship = 50, theatre, artsCentre, marketplace
    case tower = 60, lighthouse, obelisk, observatory
    case cathedral = 70, church, temple, mosque, shrine, synagogue, palace
    case peak = 80, volcano, waterfall

    public var isSettlement: Bool { rawValue < 20 && self != .square && !isBoundedArea }
    public var isLandmark: Bool { rawValue >= 20 }
    /// An area that names a spot only by holding it in its outline: a protected area, an archipelago,
    /// an administrative area or an airport.
    public var isBoundedArea: Bool { (Self.protectedArea.rawValue...Self.aerodrome.rawValue).contains(rawValue) }
    /// The classes a containing-area row is stored with: islands, islets and the bounded areas.
    public static let areaClasses = island.rawValue...adminArea.rawValue

    /// The class of an object of the area stage of a build (an outline from an administrative or
    /// protected-area boundary, or an island, islet or archipelago), from its tags; nil for anything
    /// else, an administrative area of level 1 or 2 (a whole country or more) or one with no level
    /// included. Never a settlement or a landmark, whatever else the object is tagged.
    public static func area(_ tag: (String) -> String?) -> OfflinePlaceClass? {
        switch tag("place") {
        case "island": return .island
        case "islet": return .islet
        case "archipelago": return .archipelago
        default: break
        }
        if ["protected_area", "national_park"].contains(tag("boundary") ?? "") || tag("leisure") == "nature_reserve" { return .protectedArea }
        if tag("boundary") == "administrative", let level = tag("admin_level").flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }), level >= 3 {
            return .adminArea
        }
        return nil
    }

    /// How far a settlement's name reaches from its node, in metres; nil for anything else. A locality
    /// is a named spot with nobody living there (a crossroads, a pub corner, a field): it names only
    /// what is close to it, and only where no neighbourhood, quarter, suburb or village takes the point in.
    public var settlementRadius: Double? {
        switch self {
        case .locality: 300
        case .neighbourhood: 600
        case .quarter, .hamlet: 1_000
        case .suburb, .village, .borough: 2_000
        case .town: 6_000
        case .city: 15_000
        default: nil
        }
    }
    /// The more specific a settlement, the smaller this; places of one level compare by distance.
    public var settlementLevel: Int? {
        switch self {
        case .neighbourhood: 0
        case .quarter, .hamlet: 1
        case .suburb, .village, .borough: 2
        case .locality: 3
        case .town: 4
        case .city: 5
        default: nil
        }
    }

    /// The class of an object from its tags, the most specific tag first; nil when it is none of these.
    public static func of(_ tag: (String) -> String?) -> OfflinePlaceClass? {
        switch tag("tourism") {
        case "museum": return .museum
        case "zoo": return .zoo
        case "aquarium": return .aquarium
        case "theme_park": return .themePark
        case "gallery": return .gallery
        case "viewpoint": return .viewpoint
        default: break
        }
        switch tag("historic") {
        case "castle", "fort": return .castle
        case "palace": return .palace
        case "monument": return .monument
        case "memorial": return .memorial
        case "ruins": return .ruins
        case "archaeological_site": return .archaeologicalSite
        default: break
        }
        switch tag("building") {
        case "cathedral": return .cathedral
        case "church": return .church
        case "temple": return .temple
        case "mosque": return .mosque
        case "shrine": return .shrine
        case "synagogue": return .synagogue
        case "castle": return .castle
        case "palace": return .palace
        default: break
        }
        switch tag("man_made") {
        case "tower": return .tower
        case "lighthouse": return .lighthouse
        case "obelisk": return .obelisk
        case "observatory": return .observatory
        default: break
        }
        switch tag("amenity") {
        case "place_of_worship": return .placeOfWorship
        case "theatre": return .theatre
        case "arts_centre": return .artsCentre
        case "marketplace": return .marketplace
        default: break
        }
        switch tag("tourism") {
        case "attraction": return .attraction
        case "artwork": return .artwork
        default: break
        }
        if let historic = tag("historic"), !historic.isEmpty, historic != "no" { return .historic }
        switch tag("leisure") {
        case "park": return .park
        case "garden": return .garden
        case "stadium": return .stadium
        case "water_park": return .waterPark
        default: break
        }
        switch tag("natural") {
        case "peak": return .peak
        case "volcano": return .volcano
        case "waterfall": return .waterfall
        default: break
        }
        switch tag("place") {
        case "city": return .city
        case "town": return .town
        case "village": return .village
        case "hamlet": return .hamlet
        case "borough": return .borough
        case "suburb": return .suburb
        case "quarter": return .quarter
        case "neighbourhood": return .neighbourhood
        case "locality": return .locality
        case "square": return .square
        case "island": return .island
        case "islet": return .islet
        default: return nil
        }
    }
}

/// Names in the languages the store keeps.
public struct OfflineNames: Hashable, Sendable, Codable {
    public var name: String?, ko: String?, en: String?
    /// Names in other languages (`otherLanguages`), by lowercase code: only those a question asked for,
    /// nil when there are none, so a Korean or English reader's names are as they always were.
    public var other: [String: String]?
    public init(name: String? = nil, ko: String? = nil, en: String? = nil, other: [String: String]? = nil) {
        self.name = name; self.ko = ko; self.en = en; self.other = other.flatMap { $0.isEmpty ? nil : $0 }
    }
    /// No name in any language held, the reader's own among them.
    public var isEmpty: Bool { name == nil && ko == nil && en == nil && (other?.isEmpty ?? true) }
    /// The first name in the languages asked for ("ko", "en", another language's code, or "local" for the
    /// local name), then the local name.
    public func preferred(_ languages: [String] = ["ko", "en"]) -> String? {
        for language in languages {
            switch language {
            case "ko": if let ko { return ko }
            case "en": if let en { return en }
            case "local": if let name { return name }
            default:
                if Self.otherLanguages.contains(language) {
                    if let value = other?[language] { return value }
                } else if let name { return name }
            }
        }
        return name ?? en ?? ko
    }
    /// The name in the app's language (`AppLanguage.placeNameLanguages`).
    public var shown: String? { preferred(AppLanguage.placeNameLanguages) }
    /// The place's own (local) name, to be read beside `shown`, the name on screen: only when `shown` is
    /// one of these names (never beside a name from elsewhere, such as one the owner typed),
    /// and only when the two differ in more than case, spaces, punctuation, width or accents. A local name
    /// that only adds words to the shown one, or lacks some of them, is the same name said longer or
    /// shorter in one language, and is not read twice.
    public func original(beside shown: String) -> String? {
        guard all.contains(shown),
              let local = name?.trimmingCharacters(in: .whitespacesAndNewlines), !local.isEmpty else { return nil }
        let own = PlaceSearchText.Folded(local).compact, seen = PlaceSearchText.Folded(shown).compact
        guard !own.isEmpty, !seen.isEmpty, !own.contains(seen), !seen.contains(own) else { return nil }
        return local
    }
    /// Every name held: the local one, Korean, English, then the others in code order.
    public var all: [String] {
        [name, ko, en].compactMap { $0 } + (other ?? [:]).sorted { $0.key < $1.key }.map(\.value)
    }
    /// Sets a name in a language: "ko", "en", or one of `otherLanguages` (any other code is left out).
    public mutating func set(_ value: String?, language: String) {
        switch language {
        case "ko": ko = value
        case "en": en = value
        default:
            guard Self.otherLanguages.contains(language) else { return }
            var names = other ?? [:]
            names[language] = value
            other = names.isEmpty ? nil : names
        }
    }
    /// The name in a language as held: "ko", "en" or another language's code; nil for the local name's own slot.
    public func named(_ language: String) -> String? {
        switch language {
        case "ko": ko
        case "en": en
        default: other?[language]
        }
    }

    /// The languages besides Korean and English the store keeps names in, by the lowercase code of the
    /// OpenStreetMap `name:<code>` tag: the languages a Mac can be set to. A capped list, so that a tag
    /// such as `name:prefix` or a reading such as `name:ja-Hira` is never taken for a language, and the
    /// names a library keeps stay few. Norwegian is also kept under `no`, the key most Norwegian names have.
    public static let otherLanguages: Set<String> = [
        "ar", "ca", "cs", "da", "de", "el", "es", "fi", "fr", "he", "hi", "hr", "hu", "id", "it", "ja", "ms", "nb", "nl",
        "no", "pl", "pt", "ro", "ru", "sk", "sv", "th", "tr", "uk", "vi", "zh", "zh-hans", "zh-hant",
    ]
    /// The language of an OpenStreetMap name key ("name:ja" → "ja", "name:zh-Hant" → "zh-hant") when it is
    /// one of `otherLanguages`.
    public static func language(ofKey key: String) -> String? {
        guard key.hasPrefix("name:") else { return nil }
        let code = key.dropFirst(5).lowercased()
        return otherLanguages.contains(code) ? code : nil
    }
    /// The names in `otherLanguages` among a feature's tags, the same whatever order the tags come in:
    /// where two keys differ only in case ("name:zh-Hant", "name:zh-hant"), the lowercase key's name,
    /// else that of the key first in code order.
    public static func otherNames(_ tags: some Sequence<(key: String, value: String)>) -> [String: String] {
        var names: [String: String] = [:]
        for (key, value) in tags.sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            guard let language = language(ofKey: key) else { continue }
            if names[language] == nil || key.dropFirst(5) == language { names[language] = value }
        }
        return names
    }
    /// The codes of `otherLanguages` a reader of a language (a BCP 47 identifier such as "ja-JP",
    /// "es-419" or "zh-Hant-TW") reads, closest first: language and script, then the language alone.
    public static func codes(for identifier: String) -> [String] {
        let language = Locale.Language(identifier: identifier)
        guard let base = language.languageCode?.identifier.lowercased() else { return [] }
        let script = (language.script ?? language.maximalIdentifier.split(separator: "-").dropFirst().first.flatMap { part in
            part.count == 4 ? Locale.Script(String(part)) : nil
        })?.identifier.lowercased()
        // A language whose names are mostly kept under a related code reads those next: Norwegian Bokmål
        // and Nynorsk under `no`, Cantonese under Chinese in the same script.
        var codes: [String] = []
        for code in [base] + (["nb": ["no"], "nn": ["no"], "yue": ["zh"]][base] ?? []) {
            if let script { codes.append("\(code)-\(script)") }
            codes.append(code)
        }
        return codes.filter(otherLanguages.contains)
    }
}

public struct OfflineStop: Hashable, Sendable {
    /// OpenStreetMap id × 4 + type (0 node, 1 way, 2 relation).
    public var id: Int64
    public var kind: OfflineStopKind
    public var modes: TransitModeSet
    /// The stop area (a stop row of kind `stopArea`) this stop belongs to.
    public var station: Int64?
    public var point: E7Point
    public var names: OfflineNames
}

public struct OfflineLineStop: Hashable, Sendable {
    public var seq: Int
    public var stop: OfflineStop
    /// True for a member whose role is `platform*` (used only when the line has no `stop*` members).
    public var isPlatform: Bool
    /// Which part of the geometry it lies on, and its metres along the parts end to end; nil for bus lines.
    public var part: Int?, along: Double?
}

public struct OfflineLine: Hashable, Sendable {
    public var id: Int64
    public var mode: OfflineTransitMode
    public var master: Int64?
    public var ref: String?
    public var names: OfflineNames, masterNames: OfflineNames
    public var from: String?, to: String?
    public var colour: String?, network: String?, `operator`: String?
    public var lengthMetres: Int?
    /// The line's track in member order, a part per unbroken stretch; nil for bus and trolleybus lines.
    public var geometry: [[E7Point]]?
    public var stops: [OfflineLineStop]
}

public struct OfflineAirport: Hashable, Sendable {
    public var id: Int64
    public var point: E7Point
    public var iata: String?, icao: String?
    public var names: OfflineNames
    /// `aerodrome:type` (international, regional, military…), when tagged.
    public var kind: String?
    public var areaSquareMetres: Int
    public var footprint: [E7Part]?
}

public struct LandmarkFootprint: Hashable, Sendable {
    /// The place row's OpenStreetMap key: id × 4 + type; stable between builds of the same data.
    public var key: Int64
    public var placeClass: OfflinePlaceClass
    /// 0–100: how well known the place is (wikidata, translations, tourism tag, size).
    public var rank: Int
    public var point: E7Point
    public var areaSquareMetres: Int
    public var population: Int?
    public var wikidata: String?
    public var names: OfflineNames
    /// Larger than 10 km²: a name for the area, never a visit.
    public var isRegion: Bool
    /// The footprint; nil for a place mapped only as a point.
    public var footprint: [E7Part]?
}

/// A place or airport of the store found by its name (`OfflinePlaceStore.places(named:near:radius:)`).
public struct OfflinePlaceMatch: Hashable, Sendable {
    public var key: Int64
    public var names: OfflineNames
    /// Nil for an airport.
    public var placeClass: OfflinePlaceClass?
    /// The airport's IATA (else ICAO) code, for an airport.
    public var airportCode: String?
    public var rank: Int
    public var point: E7Point
    public var coordinate: GeoCoordinate? { try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude) }

    static func folded(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func startsWith(_ prefix: String) -> Bool {
        names.all.contains { Self.folded($0).hasPrefix(prefix) }
    }
}

public struct OfflinePlaceName: Hashable, Sendable {
    public var name: String
    /// The city or town around the point, for a day's title.
    public var settlement: String?
    /// Every name the store keeps for the place and for its town, so either can be shown in the app's language.
    public var names = OfflineNames()
    public var settlementNames: OfflineNames?
    /// The place row's key, and its class.
    public var key: Int64
    public var placeClass: OfflinePlaceClass
}
