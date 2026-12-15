import Foundation

/// Local geographic candidates, not proof that the person entered an airport.
public struct AirportCatalog: Sendable {
    public struct Nearby: Sendable {
        public let airport: AirportPlace
        /// To the airport's footprint when it has one (zero inside), else to its reference point.
        public let distanceMeters: Double
        /// The point is inside the airport's footprint or within `footprintReach` of it.
        public var withinFootprint = false
    }
    /// How far outside an aerodrome's footprint a position still counts as that airport.
    public static let footprintReach = 300.0
    public internal(set) var sourceDigest: String
    public internal(set) var iataCodes: Set<String>
    private var cells: [String: [AirportPlace]]
    /// The farthest any footprint reaches from its airport's reference point, so a search finds it.
    private var footprintSpan = 0.0
    public var airports: [AirportPlace] { cells.values.joined().sorted { $0.id < $1.id } }
    init(airports: [AirportPlace], sourceDigest: String) {
        iataCodes = Set(airports.compactMap(\.iata))
        cells = Dictionary(grouping: airports) { Self.cell(x: Self.x($0.coordinate.longitude), y: Self.y($0.coordinate.latitude)) }
        self.sourceDigest = sourceDigest
        footprintSpan = min(30_000, airports.reduce(0.0) { span, airport in
            guard let footprint = airport.footprint else { return span }
            let centre = E7Point(latitude: airport.coordinate.latitude, longitude: airport.coordinate.longitude)
            return footprint.reduce(span) { max($0, $1.points.reduce(0.0) { max($0, OfflinePlaceGeometry.metres(centre, $1)) }) }
        })
    }
    public init(data: Data) throws {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "공항 위치 자료의 크기를 확인하세요.")) }
        let airports = try JSONDecoder().decode([AirportPlace].self, from: data)
        guard airports.count <= 50_000, Set(airports.map(\.id)).count == airports.count else { throw LibraryError.temporal(String(localized: "공항 위치 자료가 중복되거나 너무 큽니다.")) }
        for airport in airports { _ = try GeoCoordinate(latitude: airport.coordinate.latitude, longitude: airport.coordinate.longitude) }
        iataCodes = Set(airports.compactMap(\.iata))
        cells = Dictionary(grouping: airports) { Self.cell(x: Self.x($0.coordinate.longitude), y: Self.y($0.coordinate.latitude)) }
        sourceDigest = FileDigest.sha256(data)
    }
    /// The airports within `radius` of a point, nearest first. An airport with a footprint is near only
    /// within `footprintReach` of that footprint, whatever the radius, and comes before the ones without.
    public func nearby(_ coordinate: GeoCoordinate, radius: Double = 5000, limit: Int = 3) throws -> [Nearby] {
        guard radius.isFinite, (0...50_000).contains(radius), (1...8).contains(limit) else { throw LibraryError.temporal(String(localized: "공항 검색 범위를 확인하세요.")) }
        return Array(try around(coordinate, pointRadius: radius, footprintRadius: Self.footprintReach)
            .sorted { a, b in
                if a.withinFootprint != b.withinFootprint { return a.withinFootprint }
                return a.distanceMeters == b.distanceMeters ? a.airport.id < b.airport.id : a.distanceMeters < b.distanceMeters
            }.prefix(limit))
    }
    /// The nearest of `nearby`'s answer when it is clearly the one: alone, the only one whose footprint
    /// holds the point (or reaches it), or more than a kilometre nearer than the next. Nil leaves it open.
    public static func unambiguous(_ near: [Nearby]) -> Nearby? {
        guard let first = near.first else { return nil }
        guard near.count > 1 else { return first }
        if first.withinFootprint, !near[1].withinFootprint || (first.distanceMeters == 0 && near[1].distanceMeters > 0) { return first }
        return near[1].distanceMeters - first.distanceMeters > 1000 ? first : nil
    }
    /// Every airport whose footprint lies within `footprintRadius` of the point, or, without one, whose
    /// reference point lies within `pointRadius`; unsorted.
    func around(_ coordinate: GeoCoordinate, pointRadius: Double, footprintRadius: Double) throws -> [Nearby] {
        let radius = max(pointRadius, footprintRadius + footprintSpan)
        let latitudeDelta = radius / 110_000
        let longitudeDelta = min(180, latitudeDelta / max(0.001, cos(coordinate.latitude * .pi / 180)))
        var result: [Nearby] = [], visited = Set<String>()
        let point = E7Point(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let minY = Self.y(max(-90, coordinate.latitude - latitudeDelta)), maxY = Self.y(min(90, coordinate.latitude + latitudeDelta))
        let lower = Int(floor((coordinate.longitude - longitudeDelta + 180) / 2))
        let upper = Int(floor((coordinate.longitude + longitudeDelta + 180) / 2))
        for y in minY...maxY {
            for rawX in lower...upper {
                let x = ((rawX % 180) + 180) % 180, key = Self.cell(x: x, y: y)
                guard visited.insert(key).inserted else { continue }
                for airport in cells[key] ?? [] {
                    if let footprint = airport.footprint {
                        let distance = OfflinePlaceGeometry.distance(from: point, to: footprint)
                        if distance <= footprintRadius {
                            result.append(.init(airport: airport, distanceMeters: distance, withinFootprint: distance <= Self.footprintReach))
                        }
                    } else {
                        let distance = GeoMath.distance(coordinate, airport.coordinate)
                        if distance <= pointRadius { result.append(.init(airport: airport, distanceMeters: distance)) }
                    }
                }
            }
        }
        return result
    }
    public func search(_ query: String, limit: Int = 12) throws -> [AirportPlace] {
        guard query.count <= 120, (1...30).contains(limit) else { throw LibraryError.temporal(String(localized: "공항 이름·코드는120자 이내로 검색하세요.")) }
        func normalized(_ value: String) -> String {
            value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        }
        let key = normalized(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let tokens = key.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        return Array(cells.values.joined().filter { airport in
            let text = normalized([airport.name, airport.names?.ko ?? "", airport.id, airport.iata ?? "", airport.country].joined(separator: " "))
            return tokens.allSatisfy(text.contains)
        }.sorted { a, b in
            let aExact = normalized(a.iata ?? a.id) == key, bExact = normalized(b.iata ?? b.id) == key
            return aExact == bExact ? a.name < b.name : aExact
        }.prefix(limit))
    }
    private static func x(_ longitude: Double) -> Int { min(179, max(0, Int(floor((longitude + 180) / 2)))) }
    private static func y(_ latitude: Double) -> Int { min(89, max(0, Int(floor((latitude + 90) / 2)))) }
    private static func cell(x: Int, y: Int) -> String { "\(x):\(y)" }
}

/// The airports a trip's hops start and end at, for telling a flight between two airports from a ground
/// hop and for leading the ground leg of a flight to its airport. The app builds it from its bundled
/// catalog merged with the trip's offline aerodromes (`AirportCatalog.flightAirports`); core holds no
/// airport data of its own, and without one only a hop's length and speed make it a flight.
public struct FlightAirports: Sendable {
    /// Names the airports these answers come from.
    public let digest: String
    /// The airport a position on the ground is at, when one clearly is.
    public let at: @Sendable (GeoCoordinate) -> AirportPlace?
    /// The airports with an IATA code within `radius` metres of a position, nearest first.
    public let near: @Sendable (GeoCoordinate, Double) -> [AirportPlace]
    public init(digest: String, at: @escaping @Sendable (GeoCoordinate) -> AirportPlace?,
                near: @escaping @Sendable (GeoCoordinate, Double) -> [AirportPlace]) {
        self.digest = digest; self.at = at; self.near = near
    }
}

extension AirportCatalog {
    /// How far from its reference point an airport known by that point alone still holds a position.
    public static let referenceReach = 5_000.0

    /// This catalog's answers for a trip's flights.
    public var flightAirports: FlightAirports {
        let catalog = self
        return FlightAirports(digest: sourceDigest, at: { catalog.airport(at: $0) }, near: { catalog.coded(near: $0, radius: $1) })
    }

    /// The airport a position on the ground is at: the one `flightEnd` names from the footprints, else,
    /// where no footprint reaches the position, the one airport with scheduled service and an IATA code
    /// whose reference point lies within `referenceReach`, or clearly the nearest of several. The same
    /// answer in every region: a trip without the offline aerodromes still knows its airports.
    public func airport(at coordinate: GeoCoordinate) -> AirportPlace? {
        if let end = flightEnd(coordinate) { return end }
        guard let near = try? nearby(coordinate, radius: Self.referenceReach, limit: 8),
              !near.contains(where: \.withinFootprint) else { return nil }
        return Self.unambiguous(near.filter { $0.airport.footprint == nil && $0.airport.iata != nil && $0.airport.scheduledService })?.airport
    }

    /// The airports with an IATA code whose footprint, or else reference point, lies within `radius`, nearest first.
    public func coded(near coordinate: GeoCoordinate, radius: Double) -> [AirportPlace] {
        guard radius.isFinite, radius >= 0 else { return [] }
        let found = (try? around(coordinate, pointRadius: radius, footprintRadius: radius)) ?? []
        return found.filter { $0.airport.iata != nil }
            .sorted { $0.distanceMeters == $1.distanceMeters ? $0.airport.id < $1.airport.id : $0.distanceMeters < $1.distanceMeters }
            .map(\.airport)
    }
}
