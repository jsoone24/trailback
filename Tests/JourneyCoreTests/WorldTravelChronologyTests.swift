import Foundation
import Compression
import Testing
@testable import JourneyCore

@Suite(.serialized)
struct WorldTravelChronologyTests {
    /// Public bundled geography, no user photos/tracks or network request.
    func index(_ fixture: ArchiveFixture) throws -> WorldTimeZoneIndex { try WorldTimeZoneIndex(url: indexFile(fixture)) }
    func indexFile(_ fixture: ArchiveFixture) throws -> URL {
        let resource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Journey/Resources/TimeZones")
        let compressed = try Data(contentsOf: resource.appendingPathComponent("WorldTimeZones.jtz.lzfse"))
        #expect(FileDigest.sha256(compressed) == "cabff60b7e49daee31199d2b968422cdc45c6963e79f690af6c0864d8479a0af")
        #expect(compressed.prefix(8) == Data("JTZLZF01".utf8))
        let payload = compressed.dropFirst(16)
        var decoded = Data(count: 57_945_374)
        let size = decoded.withUnsafeMutableBytes { output in
            payload.withUnsafeBytes { input in
                compression_decode_buffer(output.bindMemory(to: UInt8.self).baseAddress!, output.count,
                    input.bindMemory(to: UInt8.self).baseAddress!, input.count, nil, COMPRESSION_LZFSE)
            }
        }
        #expect(size == decoded.count)
        guard size == decoded.count else { throw LibraryError.temporal("Public timezone resource decoding failed") }
        let path = fixture.root.appendingPathComponent("Public-Timezones.jtz")
        try decoded.write(to: path, options: .withoutOverwriting)
        return path
    }
    func date(_ value: String) throws -> Date { try #require(ISO8601DateFormatter().date(from: value)) }
    func workspace(start: Date, end: Date, zone: String, points: [(Date, Double, Double)]) throws -> TripWorkspace {
        let source = UUID(), trip = TravelTrip(id: UUID(), title: "Authored timezone travel", start: start, end: end,
            timeZoneID: zone, photoIDs: [], evidenceSourceIDs: [source])
        let records = try points.map { time, lat, lon in
            TrackObservation(sourceID: source, segmentID: "synthetic-timezone", timestamp: time,
                coordinate: try .init(latitude: lat, longitude: lon), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "synthetic")
        }
        return .init(revision: .init(id: UUID(), trip: trip, createdAt: start, supersedesID: nil), analysis: nil,
            isAnalysisStale: false, observations: records, photos: [], photoNeighborIDs: [:], intervals: [], isHistorical: false)
    }
    @Test func bundledWorldIndexResolvesInlandPointsAndDateLineOceanPoints() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        for (latitude, longitude, expected) in [(36.2,138.0,"Asia/Tokyo"), (19.0,-72.4,"America/Port-au-Prince"),
            (10.0,8.0,"Africa/Lagos"), (46.0,2.0,"Europe/Paris"), (-23.5,134.0,"Australia/Darwin")] {
            #expect(try index.timeZoneIDs(at: .init(latitude: latitude, longitude: longitude)) == [expected])
        }
        #expect(try !index.timeZoneIDs(at: .init(latitude: 0, longitude: 179)).isEmpty)
        #expect(try !index.timeZoneIDs(at: .init(latitude: 0, longitude: -179)).isEmpty)
    }
    /// The lookup visits only the edges listed near a place's latitude. It must answer exactly as a check
    /// of every edge of every candidate polygon does, near borders, band edges, poles and the date line.
    @Test func timeZoneLookupMatchesAnExhaustiveCheckOfEveryEdge() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let url = try indexFile(fixture)
        let index = try WorldTimeZoneIndex(url: url), reference = try ExhaustiveTimeZones(url: url)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Double(state >> 11) / Double(1 << 53) }
        // Regions with many borders, and the date line; uncertainties from none to the largest allowed.
        let regions: [(ClosedRange<Double>, ClosedRange<Double>)] = [(35...60, -10...30), (30...45, 120...135), (25...50, -125...(-65)),
            (-50...70, 170...180), (-50...70, -180...(-170)), (-85...(-60), -180...180), (60...89, -180...180)]
        var places: [(Double, Double, Double)] = []
        for (latitudes, longitudes) in regions {
            for item in 0..<60 {
                var latitude = latitudes.lowerBound + next() * (latitudes.upperBound - latitudes.lowerBound)
                let longitude = longitudes.lowerBound + next() * (longitudes.upperBound - longitudes.lowerBound)
                // Some exactly on a band edge (1/64 degree) or on an index cell edge (2 degrees).
                if item % 5 == 0 { latitude = (latitude * 64).rounded() / 64 }
                if item % 7 == 0 { latitude = (latitude / 2).rounded() * 2 }
                places.append((min(90, max(-90, latitude)), longitude, [0, 25, 120, 1000][item % 4]))
            }
        }
        // Points on and beside known borders, where several zones may be returned.
        for (latitude, longitude) in [(50.75, 6.02), (48.97, 8.19), (42.52, 1.52), (41.9, 12.45), (54.80, 9.43), (51.44, 4.93)] {
            for uncertainty in [0.0, 25, 400, 1000] { places.append((latitude, longitude, uncertainty)) }
        }
        var multiple = 0
        for (latitude, longitude, uncertainty) in places {
            let coordinate = try GeoCoordinate(latitude: latitude, longitude: longitude)
            let found = try index.timeZoneIDs(at: coordinate, uncertaintyMeters: uncertainty)
            #expect(found == reference.timeZoneIDs(latitude: latitude, longitude: longitude, uncertaintyMeters: uncertainty),
                "\(latitude), \(longitude) ± \(uncertainty) m")
            if found.count > 1 { multiple += 1 }
        }
        #expect(multiple > 0)   // the border places did reach more than one zone
        // A second lookup after the edges were prepared answers the same.
        for (latitude, longitude, uncertainty) in places.prefix(40) {
            #expect(try index.timeZoneIDs(at: .init(latitude: latitude, longitude: longitude), uncertaintyMeters: uncertainty)
                == reference.timeZoneIDs(latitude: latitude, longitude: longitude, uncertaintyMeters: uncertainty))
        }
    }

    @Test func placesTheAppInferredTellTheLocalZoneWhereNothingMeasuredDoes() throws {
        // A trip with no measured position at all: a ticket's landing in another zone and a photo the app
        // placed there put the local time on that zone's clock from the landing on.
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let start = try date("2026-06-14T00:00:00Z"), landed = try date("2026-06-14T14:00:00Z")
        let home = try workspace(start: start, end: try date("2026-06-15T12:00:00Z"), zone: "Asia/Tokyo", points: [])
        let destination = try GeoCoordinate(latitude: 34.0, longitude: 109.35), origin = try GeoCoordinate(latitude: 36.2, longitude: 138.0)
        let inferred = [TripTravelChronology.InferredPlace(id: UUID(), time: start.addingTimeInterval(3600), coordinate: origin),
                        TripTravelChronology.InferredPlace(id: UUID(), time: landed, coordinate: destination),
                        TripTravelChronology.InferredPlace(id: UUID(), time: landed.addingTimeInterval(1800), coordinate: destination)]
        #expect(try TripTravelChronology.build(workspace: home, index: index).transitions.isEmpty)
        let chronology = try TripTravelChronology.build(workspace: home, index: index, inferred: inferred)
        #expect(chronology.transitions.map(\.toTimeZoneID) == ["Asia/Shanghai"])
        #expect(chronology.transitions.first?.time == landed)
        // A measured position half an hour away in another zone wins over the guess.
        let measured = try workspace(start: start, end: try date("2026-06-15T12:00:00Z"), zone: "Asia/Tokyo",
            points: [(landed.addingTimeInterval(600), 36.2, 138.0)])
        #expect(try TripTravelChronology.build(workspace: measured, index: index, inferred: Array(inferred.prefix(2))).transitions.isEmpty)
    }

    @Test func photosAcrossTheTripZoneMidnightRemainOneLocalDayWhereTheyWereTaken() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let before = try date("2026-05-20T14:50:00Z"), after = try date("2026-05-20T15:10:00Z")
        let workspace = try workspace(start: before, end: after, zone: "Asia/Tokyo",
            points: [(before,19.0,-72.4),(after,19.0,-72.4)])
        let chronology = try TripTravelChronology.build(workspace: workspace, index: index)
        #expect(chronology.days.count == 1)
        let day = try #require(chronology.days.first)
        #expect(day.contains(before) && day.contains(after) && day.civilDay == "2026-05-20")
        #expect(day.timeZoneID(fallback: "Asia/Tokyo") == "America/Port-au-Prince")
    }
    /// A new trip's zone is guessed from the nearest listed city, which can be a neighbouring country's.
    /// Hours into the trip, the first located evidence in a zone keeping the same clock is where the trip
    /// starts, with no move reported; a zone keeping another clock is still a move.
    @Test func aGuessedTripZoneWithTheSameClockAsTheFirstPlaceReportsNoMove() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let start = try date("2026-05-19T22:00:00Z"), first = try date("2026-05-20T07:00:00Z"), last = try date("2026-05-20T15:00:00Z")
        let same = try TripTravelChronology.build(workspace: try workspace(start: start, end: last, zone: "Europe/Berlin",
            points: [(first,46.0,2.0),(last,46.0,2.0)]), index: index)
        #expect(same.transitions.isEmpty && same.days.map(\.civilDay) == ["2026-05-20"])
        #expect(same.days.first?.timeZoneID(fallback: "Europe/Berlin") == "Europe/Paris")
        let other = try TripTravelChronology.build(workspace: try workspace(start: start, end: last, zone: "Europe/London",
            points: [(first,46.0,2.0),(last,46.0,2.0)]), index: index)
        #expect(other.transitions.map(\.fromTimeZoneID) == ["Europe/London"] && other.transitions.map(\.toTimeZoneID) == ["Europe/Paris"])
    }
    @Test func intercontinentalDayLineTravelKeepsUTCOrderAndTransitionProvenance() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let from = try date("2026-05-09T13:00:00Z"), to = try date("2026-05-10T02:00:00Z")
        let workspace = try workspace(start: from, end: to.addingTimeInterval(600), zone: "Asia/Tokyo",
            points: [(from,36.2,138.0),(to,19.1,-72.3)])
        let chronology = try TripTravelChronology.build(workspace: workspace, index: index)
        #expect(chronology.transitions.count == 1)
        let transition = try #require(chronology.transitions.first)
        #expect(transition.fromTimeZoneID == "Asia/Tokyo" && transition.toTimeZoneID == "America/Port-au-Prince" && transition.time == to)
        #expect(transition.observationIDs == [workspace.observations[1].id])
        #expect(zip(chronology.days, chronology.days.dropFirst()).allSatisfy { $0.interval.end == $1.interval.start })
        #expect(chronology.days.first { $0.contains(from) }?.id == chronology.days.first { $0.contains(to) }?.id)
    }
    @Test func theKeptExpandedIndexReadBesideItsDigestIsTheOneReadAfterIt() throws {
        let resource = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Journey/Resources/TimeZones")
        let compressed = resource.appendingPathComponent("WorldTimeZones.jtz.lzfse"), manifest = resource.appendingPathComponent("Manifest.json")
        // The first expands the asset and keeps it, if no earlier run did; both then read the kept file.
        _ = try WorldTimeZoneIndex.expanded(compressed: compressed, manifest: manifest, width: 1)
        let inTurn = try WorldTimeZoneIndex.expanded(compressed: compressed, manifest: manifest, width: 1)
        let sideBySide = try WorldTimeZoneIndex.expanded(compressed: compressed, manifest: manifest, width: 4)
        #expect(inTurn.version == sideBySide.version && inTurn.license == sideBySide.license)
        for (latitude, longitude) in [(46.0, 2.0), (-23.5, 134.0), (10.0, 8.0), (19.0, -72.4), (36.2, 138.0)] {
            let here = try GeoCoordinate(latitude: latitude, longitude: longitude)
            #expect(try inTurn.timeZoneIDs(at: here) == sideBySide.timeZoneIDs(at: here))
        }
    }
    @Test func positionsLookedUpSideBySideGiveTheSameChronologyAsInTurn() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let start = try date("2026-05-09T00:00:00Z")
        // More distinct positions than one run of lookups holds, crossing between two zones each day,
        // with every fifth position repeated so the lookups are shared.
        let points = (0..<300).map { step -> (Date, Double, Double) in
            let day = step / 48, jitter = Double(step % 5 == 0 ? 0 : step) * 0.0001
            return day.isMultiple(of: 2) ? (start.addingTimeInterval(Double(step) * 1800), 36.2 + jitter, 138.0)
                : (start.addingTimeInterval(Double(step) * 1800), 19.0 + jitter, -72.4)
        }
        let workspace = try workspace(start: start, end: start.addingTimeInterval(300 * 1800), zone: "Asia/Tokyo", points: points)
        let inTurn = try TripTravelChronology.build(workspace: workspace, index: index, width: 1)
        let sideBySide = try TripTravelChronology.build(workspace: workspace, index: index, width: 4)
        #expect(inTurn == sideBySide)
        #expect(inTurn.transitions.count >= 5)
    }
    @Test func localDSTDayUsesTwentyFiveHoursAndConflictingSimultaneousPlacesStayUnresolved() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let start = try date("2026-11-01T04:10:00Z"), end = try date("2026-11-02T04:50:00Z")
        let local = try workspace(start: start, end: end, zone: "Asia/Tokyo", points: [(start,19.0,-72.4),(end,19.0,-72.4)])
        let chronology = try TripTravelChronology.build(workspace: local, index: index)
        #expect(chronology.days.count == 1 && chronology.days.first?.interval.duration == 25 * 3600)
        let conflicting = try workspace(start: start, end: start.addingTimeInterval(600), zone: "UTC",
            points: [(start,19.0,-72.4),(start,36.2,138.0)])
        let unresolved = try TripTravelChronology.build(workspace: conflicting, index: index)
        #expect(unresolved.transitions.isEmpty && unresolved.warnings.contains { $0.contains("충돌") })
        #expect(unresolved.days.first?.timeZoneID(fallback: "UTC") == "UTC")
    }

    @Test func shortDepartureMidnightFollowedByRepeatedDestinationDateKeepsOneTravelDay() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        let midnight = try date("2026-09-12T15:00:00Z")
        let start = midnight.addingTimeInterval(-8 * 3600), origin = midnight.addingTimeInterval(12 * 60)
        let arrived = origin.addingTimeInterval(90), confirmation = arrived.addingTimeInterval(15 * 60)
        let nextLocalDay = try date("2026-09-13T04:00:00Z")
        let domestic = [(start,35.0,135.8), (origin,35.0,135.8)]
        let abroad = [(arrived,19.0,-72.4), (confirmation,19.0,-72.4)]
        func project(_ points: [(Date, Double, Double)]) throws -> TripTravelChronology {
            try .build(workspace: workspace(start: start, end: nextLocalDay.addingTimeInterval(300),
                zone: "Asia/Tokyo", points: points), index: index)
        }
        let result = try project(domestic + abroad)
        #expect(result.days.map(\.displayDate) == ["2026-09-12", "2026-09-13"])
        let first = try #require(result.days.first)
        #expect(first.contains(start) && first.contains(origin) && first.contains(confirmation))
        #expect(first.interval.end == nextLocalDay && result.days[1].contains(nextLocalDay))
        #expect(first.timeZoneID(at: origin, fallback: "UTC") == "Asia/Tokyo")
        #expect(first.timeZoneID(at: arrived, fallback: "UTC") == "America/Port-au-Prince")
        #expect(first.transitions.count == 1 && first.transitions.first?.time == arrived)
        // A single suspect fix or a return to the original region cannot erase a midnight.
        #expect(try project(domestic + [abroad[0]]).days[0].interval.end == midnight)
        #expect(try project(domestic + [abroad[0], (confirmation,35.0,135.8)]).days[0].interval.end == midnight)
        // A substantial stay on the new origin date still counts as the next day.
        let later = midnight.addingTimeInterval(3 * 3600)
        #expect(try project(domestic + [(later,19.0,-72.4), (later.addingTimeInterval(600),19.0,-72.4)]).days[0].interval.end == midnight)
    }

    @Test func flyingWestNeverShowsADateTwiceAndFlyingIntoALaterDateStartsItsDay() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        // Leaving just after midnight in the east and landing in the west while it is still the day before there.
        let late = try date("2026-02-13T14:00:00Z"), afterMidnight = try date("2026-02-13T15:30:00Z")
        let landed = try date("2026-02-13T19:00:00Z"), nextMorning = try date("2026-02-14T05:00:00Z")
        let west = try TripTravelChronology.build(workspace: workspace(start: late, end: try date("2026-02-15T02:00:00Z"), zone: "Asia/Tokyo",
            points: [(late,36.2,138.0),(afterMidnight,36.2,138.0),(landed,19.0,-72.4),(nextMorning,19.0,-72.4)]), index: index)
        let dates = west.days.map(\.displayDate)
        #expect(dates == Array(Set(dates)).sorted())
        #expect(west.days.first { $0.contains(afterMidnight) }?.id == west.days.first { $0.contains(landed) }?.id)
        // Leaving in the west in the afternoon and landing in the east the next local day: two days.
        let left = try date("2026-05-23T18:00:00Z"), arrived = try date("2026-05-24T09:00:00Z")
        let east = try TripTravelChronology.build(workspace: workspace(start: left, end: arrived.addingTimeInterval(3 * 3600), zone: "Asia/Tokyo",
            points: [(left,19.0,-72.4),(arrived,36.2,138.0)]), index: index)
        #expect(east.days.map(\.displayDate) == ["2026-05-23", "2026-05-24"])
        #expect(east.days.last?.contains(arrived) == true)
    }

    @Test func anArrivalStillOnTheShownDateKeepsTheDayPastTheOldZoneMidnight() throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }; let index = try index(fixture)
        // Leaving in the east one evening, landing in the west the next day after the east's next midnight.
        let left = try date("2026-02-12T11:00:00Z"), eastMidnight = try date("2026-02-13T15:00:00Z")
        let landed = try date("2026-02-13T15:30:00Z"), westMidnight = try date("2026-02-14T05:00:00Z")
        let later = westMidnight.addingTimeInterval(1800)
        func project(_ points: [(Date, Double, Double)]) throws -> TripTravelChronology {
            try .build(workspace: workspace(start: left, end: later.addingTimeInterval(3600), zone: "Asia/Tokyo", points: points), index: index)
        }
        let trip = try project([(left,36.2,138.0),(landed,19.0,-72.4),(later,19.0,-72.4)])
        #expect(trip.days.map(\.displayDate) == ["2026-02-12", "2026-02-13", "2026-02-14"])
        #expect(trip.days[1].contains(landed) && trip.days[1].interval.end == westMidnight)
        #expect(trip.days[2].contains(later))
        // A fix still in the east after its midnight keeps that midnight.
        let stayed = try project([(left,36.2,138.0),(eastMidnight.addingTimeInterval(600),36.2,138.0),(landed,19.0,-72.4),(later,19.0,-72.4)])
        #expect(stayed.days[1].interval.end == eastMidnight)
    }
}

/// Reads the same index file on its own and checks every edge of each candidate polygon, with the same
/// arithmetic as `WorldTimeZoneIndex`, for comparing answers.
private final class ExhaustiveTimeZones {
    struct Polygon { let zone: Int; let minX, minY, maxX, maxY: Double; let rings: [[(Double, Double)]] }
    let data: Data
    let zones: [String]
    let cells: [[Int]]
    let offsets: [Int]
    let polygonStart: Int
    private var parsed: [Int: Polygon] = [:]

    init(url: URL) throws {
        let data = try Data(contentsOf: url)
        var cursor = 8
        func read<T: FixedWidthInteger>(_ type: T.Type) -> T {
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: T.self) }
            cursor += MemoryLayout<T>.size; return T(littleEndian: value)
        }
        let length = Int(read(UInt32.self))
        struct Metadata: Decodable { let zones: [String] }
        zones = try JSONDecoder().decode(Metadata.self, from: data[cursor..<(cursor + length)]).zones
        cursor += length
        _ = read(UInt32.self)
        cells = (0..<16_200).map { _ in (0..<Int(read(UInt32.self))).map { _ in Int(read(UInt32.self)) } }
        let count = Int(read(UInt32.self))
        offsets = (0...count).map { _ in Int(read(UInt64.self)) }
        polygonStart = cursor
        self.data = data
    }

    func polygon(_ index: Int) -> Polygon {
        if let polygon = parsed[index] { return polygon }
        var cursor = polygonStart + offsets[index]
        func read<T: FixedWidthInteger>(_ type: T.Type) -> T {
            let value = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: T.self) }
            cursor += MemoryLayout<T>.size; return T(littleEndian: value)
        }
        let zone = Int(read(UInt16.self)), ringCount = Int(read(UInt16.self))
        func scalar() -> Double { Double(read(Int32.self)) / 1_000_000 }
        let minX = scalar(), minY = scalar(), maxX = scalar(), maxY = scalar()
        let rings = (0..<ringCount).map { _ -> [(Double, Double)] in
            var x: Int64 = 0, y: Int64 = 0
            return (0..<Int(read(UInt32.self))).map { _ in
                x += Int64(read(Int32.self)); y += Int64(read(Int32.self))
                return (Double(Int32(x)) / 1_000_000, Double(Int32(y)) / 1_000_000)
            }
        }
        let polygon = Polygon(zone: zone, minX: minX, minY: minY, maxX: maxX, maxY: maxY, rings: rings)
        parsed[index] = polygon
        return polygon
    }

    func timeZoneIDs(latitude: Double, longitude coordinateLongitude: Double, uncertaintyMeters: Double) -> [String] {
        let latitudeDelta = (uncertaintyMeters + 0.1) / 110_000
        let longitudeDelta = min(180, latitudeDelta / max(0.000001, cos(latitude * .pi / 180)))
        var longitudes = [coordinateLongitude]
        if coordinateLongitude + longitudeDelta >= 180 { longitudes.append(coordinateLongitude - 360) }
        if coordinateLongitude - longitudeDelta <= -180 { longitudes.append(coordinateLongitude + 360) }
        var result = Set<String>()
        for longitude in longitudes {
            let lowerY = min(89, max(0, Int(floor((latitude - latitudeDelta + 90) / 2))))
            let upperY = min(89, max(0, Int(floor((latitude + latitudeDelta + 90) / 2))))
            let lowerX = Int(floor((longitude - longitudeDelta + 180) / 2)), upperX = Int(floor((longitude + longitudeDelta + 180) / 2))
            var candidates = Set<Int>()
            for y in lowerY...upperY { for rawX in lowerX...upperX { candidates.formUnion(cells[y * 180 + (((rawX % 180) + 180) % 180)]) } }
            for index in candidates {
                let shape = polygon(index)
                if contains(shape, longitude: longitude, latitude: latitude, uncertaintyMeters: uncertaintyMeters + 0.1) { result.insert(zones[shape.zone]) }
            }
        }
        return result.sorted()
    }

    private func contains(_ polygon: Polygon, longitude: Double, latitude: Double, uncertaintyMeters: Double) -> Bool {
        let latitudeDelta = uncertaintyMeters / 110_000
        let longitudeDelta = min(180, latitudeDelta / max(0.000001, cos(latitude * .pi / 180)))
        guard longitude >= polygon.minX - longitudeDelta, longitude <= polygon.maxX + longitudeDelta,
              latitude >= polygon.minY - latitudeDelta, latitude <= polygon.maxY + latitudeDelta else { return false }
        var inside = false
        let scaleX = 111_195 * cos(latitude * .pi / 180), scaleY = 111_195.0
        for ring in polygon.rings {
            for (previous, point) in zip(ring, ring.dropFirst()) {
                let (previousX, previousY) = previous, (x, y) = point
                let ax = (previousX - longitude) * scaleX, ay = (previousY - latitude) * scaleY
                let bx = (x - longitude) * scaleX, by = (y - latitude) * scaleY
                let dx = bx - ax, dy = by - ay, squared = dx * dx + dy * dy
                let fraction = squared > 0 ? min(1, max(0, -(ax * dx + ay * dy) / squared)) : 0
                if hypot(ax + fraction * dx, ay + fraction * dy) <= uncertaintyMeters { return true }
                if (y > latitude) != (previousY > latitude),
                   longitude < (previousX - x) * (latitude - y) / (previousY - y) + x { inside.toggle() }
            }
        }
        return inside
    }
}
