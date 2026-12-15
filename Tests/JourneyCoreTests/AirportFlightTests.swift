import Foundation
import Testing

@testable import JourneyCore

/// Short flights between two airports, and the ground leg of a flight to its airport. Invented airports
/// near the equator, known by their reference points as the bundled catalog knows them; no owner data.
struct AirportFlightTests {
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double) throws -> RecallConnectorBuilder.Point {
        .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }
    private func airport(_ id: String, _ latitude: Double, _ longitude: Double, scheduled: Bool = true) throws -> AirportPlace {
        AirportPlace(id: id, iata: id, name: "Airport \(id)", coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude),
            country: "XX", type: "medium_airport", scheduledService: scheduled)
    }
    private func airports(_ places: [AirportPlace]) -> FlightAirports {
        AirportCatalog(airports: places, sourceDigest: "test").flightAirports
    }

    @Test func aShortHopBetweenTwoAirportsThatNoRoadExplainsIsAFlight() throws {
        // Two airports 220 km apart; the last photo at the first, the next at the second 49 minutes later.
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 0, 1.98)])
        let gate = try point(0, 0, 0.002), arrival = try point(49, 0, 1.978)
        #expect(TaxiHops.isAirportFlight(from: gate, to: arrival, airports: known))
        #expect(TaxiHops.isFlight(from: gate, to: arrival, airports: known))
        // Without the airports the hop is too short and slow to be a flight on its own: an unconfirmed line.
        #expect(!TaxiHops.isFlight(from: gate, to: arrival))
        let points = [try point(-30, 0, 0.0021), try point(-20, 0, 0.0023), gate, arrival, try point(55, 0, 1.9785)]
        #expect(RecallConnectorBuilder.connectors(points: points, covered: []).contains { $0.kind == .unknown })
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [], airports: known)
        let flight = try #require(lines.first { $0.kind == .flight })
        #expect(flight.start == gate.time && flight.end == arrival.time)
        #expect(!lines.contains { $0.kind == .unknown })
        // A trip the owner says had no flight draws none.
        #expect(!RecallConnectorBuilder.connectors(points: points, covered: [], infersFlights: false, airports: known).contains { $0.kind == .flight })
        // Both ends at the same airport, or one end away from any airport, is no such flight.
        #expect(!TaxiHops.isAirportFlight(from: gate, to: try point(49, 0, 1.0), airports: known))
    }

    /// A long flight from a town between a small city airfield with no scheduled flights (mapped by its
    /// footprint) and an airport with scheduled flights farther out: it leaves from the scheduled one.
    @Test func aLongFlightLeavesFromTheAirportWithScheduledFlights() throws {
        func square(_ latitude: Double, _ longitude: Double) -> [E7Part] {
            let d = 0.005
            let ring = [(latitude - d, longitude - d), (latitude - d, longitude + d), (latitude + d, longitude + d), (latitude + d, longitude - d), (latitude - d, longitude - d)]
                .map { E7Point(latitude: $0.0, longitude: $0.1) }
            return [E7Part(points: ring)]
        }
        var field = AirportPlace(id: "FLD", iata: "FLD", name: "City field", coordinate: try GeoCoordinate(latitude: 0, longitude: 0.02),
                                 country: "XX", type: "large_airport", scheduledService: false)
        field.footprint = square(0, 0.02)
        let hub = AirportPlace(id: "HUB", iata: "HUB", name: "Hub", coordinate: try GeoCoordinate(latitude: 0, longitude: 0.18),
                               country: "XX", type: "large_airport", scheduledService: true)
        let town = try point(0, 0, 0), far = try point(9 * 60, 0, -50)
        let (_, chosen) = try #require(RecallConnectorBuilder.gate(near: town, flyingTo: far, other: nil, points: [town, far], airports: airports([field, hub])))
        #expect(chosen.id == "HUB")
        // With only the airfield near, the flight still leaves from it.
        let (_, only) = try #require(RecallConnectorBuilder.gate(near: town, flyingTo: far, other: nil, points: [town, far], airports: airports([field])))
        #expect(only.id == "FLD")
    }

    @Test func aBusBetweenTwoTownsIsNotAFlight() throws {
        // 120 km at 100 km/h: the road explains it, airports or not.
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 0, 1.079)])
        let from = try point(0, 0, 0.001), to = try point(72, 0, 1.078)
        #expect(!TaxiHops.isAirportFlight(from: from, to: to, airports: known))
        let towns = [try point(0, 0.5, 0.0), try point(72, 0.5, 1.079)]
        #expect(!TaxiHops.isFlight(from: towns[0], to: towns[1], airports: known))
        #expect(!RecallConnectorBuilder.connectors(points: towns, covered: [], airports: known).contains { $0.kind == .flight })
        // Under 50 km two airports are a drive apart, however fast the photo times make the hop.
        let close = airports([try airport("AAA", 0, 0), try airport("CCC", 0, 0.40)])
        #expect(!TaxiHops.isAirportFlight(from: from, to: try point(8, 0, 0.399), airports: close))
    }

    @Test func theGroundLegBeforeAFlightRunsToTheAirportItLeftFrom() throws {
        // The last photo in town, 15 km east of airport AAA; a long flight; the first photo 20 km from airport BBB.
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 10, 40)])
        let town = try point(0, 0, 0.135), destination = try point(600, 10.18, 40)
        let lines = RecallConnectorBuilder.connectors(points: [try point(-60, 0, 0.14), town, destination], covered: [], airports: known)
        #expect(lines.map(\.kind) == [.photoOrder, .flight, .photoOrder])
        let flight = lines[1]
        // The flight starts at the airport (no photo there: its reference point) and comes down at the other.
        #expect(flight.parts.first?.first == known.at(try GeoCoordinate(latitude: 0, longitude: 0))?.coordinate)
        #expect(flight.parts.last?.last == known.at(try GeoCoordinate(latitude: 10, longitude: 40))?.coordinate)
        #expect(lines[0].end == flight.start && lines[0].parts.last?.last == flight.parts.first?.first)
        #expect(lines[2].start == flight.end && lines[2].parts.last?.last == destination.coordinate)
        #expect(lines.last?.end == destination.time)
        // Without airports the flight runs from the town photo, as before.
        let plain = RecallConnectorBuilder.connectors(points: [try point(-60, 0, 0.14), town, destination], covered: [])
        #expect(plain.last?.kind == .flight && plain.last?.parts.first?.first == town.coordinate)
    }

    @Test func aPhotoInTheClimbAndAStopBetweenTwoFlightsGetNoGroundLeg() throws {
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 10, 40), try airport("CCC", 20, 60)])
        // Photos at the gate, then one from the window 11 km out minutes later: the flight left from the gate.
        let gate = try point(-10, 0, 0.001), climbing = try point(-2, 0, 0.10)
        let climb = RecallConnectorBuilder.connectors(points: [try point(-20, 0, 0.001), gate, climbing, try point(600, 10, 40.001)],
            covered: [], airports: known)
        #expect(climb.map(\.kind) == [.flight] && climb[0].start == gate.time && climb[0].parts.first?.first == gate.coordinate)
        // Two flights two hours apart around a stop 55 km from an airport, its positions a kilometre apart:
        // the stop is drawn as the photos have it, with no leg to the airport and back.
        let stop = [try point(300, 10, 40.5), try point(420, 10, 40.51)]
        let layover = RecallConnectorBuilder.connectors(points: [try point(0, 0, 0.001)] + stop + [try point(700, 20, 60.001)],
            covered: [], airports: known)
        #expect(layover.map(\.kind) == [.flight, .photoOrder, .flight])
        #expect(layover[0].parts.last?.last == stop[0].coordinate && layover[2].parts.first?.first == stop[1].coordinate)
    }

    @Test func theDepartureAirportIsTheOneWhosePhotosAreNearestTheFlightTime() throws {
        // Two airports near the town: XXX 9 km west, YYY 28 km east. The trip came in through XXX days ago and
        // was at YYY this morning, with one wrong fix 2 km out among the photos there.
        let xxx = try airport("XXX", 0, -0.08), yyy = try airport("YYY", 0, 0.25)
        let known = airports([xxx, yyy, try airport("ZZZ", 12, 45)])
        let landing = [try point(-6000, 0, -0.0795), try point(-5990, 0, -0.079)]
        let morning = [try point(-300, 0.0030, 0.2510), try point(-290, 0.0031, 0.2511), try point(-285, 0.0185, 0.2511),
                       try point(-280, 0.0032, 0.2512)]
        let town = try point(0, 0, 0.0), destination = try point(420, 12.0, 45.001)
        let lines = RecallConnectorBuilder.connectors(points: landing + morning + [try point(-60, 0.001, 0.001), town, destination],
            covered: [], airports: known)
        let flight = try #require(lines.last { $0.kind == .flight })
        let start = try #require(flight.parts.first?.first)
        // From YYY, where the photos were taken nearest in time, at the middle of them, not the stray fix.
        #expect(start == morning[1].coordinate)
        // With no photo at either airport, the nearer one.
        let bare = RecallConnectorBuilder.connectors(points: [try point(-60, 0.001, 0.001), town, destination], covered: [], airports: known)
        #expect(bare.last { $0.kind == .flight }?.parts.first?.first == xxx.coordinate)
        // An airport the flight's time leaves no room to reach and fly on from is not it: 90 km out, with
        // twenty minutes to a landing 320 km away, the flight stays drawn from the town photo.
        let far = airports([try airport("WWW", 0, -0.81), try airport("UUU", 0, 2.88)])
        let quick = RecallConnectorBuilder.connectors(points: [try point(-60, 0.001, 0.001), town, try point(20, 0, 2.879)],
            covered: [], airports: far)
        #expect(quick.map(\.kind) == [.photoOrder, .flight] && quick[1].parts.first?.first == town.coordinate)
    }

    @Test func airportPhotosDaysBeforeTheFlightDoNotChooseItsAirport() throws {
        // FAR, 48 km west of the town, where the trip came in nine days ago; NEAR, 16 km east, without photos.
        // The last town photo, then 75 minutes later a photo at DST 445 km east: a short domestic flight.
        let far = try airport("FAR", 0, -0.43), near = try airport("NER", 0, 0.144)
        let known = airports([far, near, try airport("DST", 0, 4.0)])
        let town = try point(0, 0, 0), destination = try point(75, 0, 4.0005)
        let arrived = [try point(-12_960, 0.001, -0.4295), try point(-12_950, 0.0012, -0.4297)]
        let lines = RecallConnectorBuilder.connectors(points: arrived + [try point(-60, 0.001, 0.001), town, destination],
            covered: [], airports: known)
        let flight = try #require(lines.last { $0.kind == .flight })
        #expect(flight.parts.first?.first == near.coordinate)
        // Photos at FAR this afternoon do name it.
        let today = [try point(-180, 0.001, -0.4295), try point(-175, 0.0012, -0.4297)]
        let recent = RecallConnectorBuilder.connectors(points: today + [try point(-60, 0.001, 0.001), town, destination],
            covered: [], airports: known)
        #expect(recent.last { $0.kind == .flight }?.parts.first?.first == today[1].coordinate)
    }

    @Test func theGroundLegAfterALandingTakesItsTimeAtAGroundPace() throws {
        // A long flight whose last position in the air is 26 seconds before the first photo in town, 20 km
        // from airport BBB: the flight comes down at BBB as long before that photo as 20 km takes at the
        // ground leg's pace, and the position in the air from that time on is left off its line.
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 10, 40)])
        let gate = try point(0, 0, 0.001), cabin = try point(599.5667, 10.12, 40), town = try point(600, 10.18, 40)
        let hops: [RecallConnectorBuilder.Hop] = [(.flight, gate, cabin, true), (.flight, cabin, town, true)]
        let legs = RecallConnectorBuilder.airportLegs(hops, points: [gate, cabin, town], airports: known) { _ in false }
        #expect(legs.map(\.kind) == [.flight, .photoOrder])
        let landed = legs[0].to
        #expect(legs[0].from == gate && landed == legs[1].from && legs[1].to == town)
        let ground = GeoMath.distance(landed.coordinate, town.coordinate)
        #expect(abs(town.time.timeIntervalSince(landed.time) - ground / RecallConnectorBuilder.airportLegMetersPerSecond) < 1)
        // Leaving town the same way: the flight takes off as long after the town photo as the leg takes.
        let home = try point(0, 0, 0.135), climbing = try point(0.3333, 0, 0.30), arrival = try point(600, 10, 40.001)
        let out = RecallConnectorBuilder.airportLegs([(.flight, home, climbing, true), (.flight, climbing, arrival, true)],
            points: [home, climbing, arrival], airports: known) { _ in false }
        #expect(out.map(\.kind) == [.photoOrder, .flight] && out[1].to == arrival)
        #expect(abs(out[1].from.time.timeIntervalSince(home.time)
            - GeoMath.distance(home.coordinate, out[1].from.coordinate) / RecallConnectorBuilder.airportLegMetersPerSecond) < 1)
    }

    @Test func theTripDistancesCountAShortFlightBetweenTwoAirports() throws {
        let known = airports([try airport("AAA", 0, 0), try airport("BBB", 0, 1.98)])
        let start = Date(timeIntervalSince1970: 950_400)
        let trip = TravelTrip(id: UUID(), title: "합성 여행", start: start, end: start.addingTimeInterval(86_399), timeZoneID: "UTC",
            photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: trip)
        let photos = try [point(-30, 0, 0.0021), point(-20, 0, 0.0023), point(0, 0, 0.002), point(49, 0, 1.978), point(55, 0, 1.9785)]
            .map { TripPhotoMoment(photoID: UUID(), time: $0.time, coordinate: $0.coordinate, locationBasis: .embedded, clockRevisionID: nil,
                locationRevisionID: nil) }
        #expect(TripStatistics(photos: photos, days: days).metersByMode[.flight] == nil)
        let statistics = TripStatistics(photos: photos, days: days, airports: known)
        let flown = GeoMath.distance(try GeoCoordinate(latitude: 0, longitude: 0.002), try GeoCoordinate(latitude: 0, longitude: 1.978))
        #expect(abs((statistics.metersByMode[.flight] ?? 0) - flown) < 1)
        #expect(statistics.days[0].meters >= flown)
    }

    @Test func theRoadPlanReadsTheShortFlightAndTheAirLegScanFindsIt() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (index, minute) in [0, 5, 10, 15].enumerated() {
            _ = try helper.photo(fixture, "A\(index).jpg", time: String(format: "2026:06:14 01:%02d:00", minute), coordinate: (0, 0.001 + Double(index) * 0.0003))
        }
        for (index, minute) in [4, 9, 14].enumerated() {
            _ = try helper.photo(fixture, "B\(index).jpg", time: String(format: "2026:06:14 02:%02d:00", minute), coordinate: (0, 1.979 + Double(index) * 0.0003))
        }
        let (library, trip) = try await helper.trip(fixture)
        _ = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let analysis = try #require(workspace.analysis)
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let hop = try #require(analysis.movements.first { movement in
            let longitudes = movement.pointIDs.compactMap { byID[$0]?.coordinate.longitude }
            return longitudes.contains { $0 < 0.01 } && longitudes.contains { $0 > 1.9 }
        })
        #expect(try RecallRoadRoutingPlan(workspace: workspace).flying.isEmpty)
        let catalog = AirportCatalog(airports: [try airport("AAA", 0, 0), try airport("BBB", 0, 1.98)], sourceDigest: "test")
        await library.useAirports { catalog }
        let airports = try #require(try await library.flightAirports(tripID: trip.trip.id))
        let plan = try RecallRoadRoutingPlan(workspace: workspace, acceptedModes: [:], airports: airports)
        #expect(plan.flying == [hop.id])
        #expect(plan.skipped.contains { $0.movementID == hop.id && $0.reason == .roadTimeConflict })
        let legs = try RecallAirLegCandidate.candidates(workspace: workspace, catalog: catalog)
        #expect(legs.map { "\($0.from.id)>\($0.to.id)" } == ["AAA>BBB"])
        // Two airfields without scheduled flights are no airports for a short flight: the map draws no flight
        // between them, and the air-leg scan names none either.
        let fields = AirportCatalog(airports: [try airport("AAA", 0, 0, scheduled: false), try airport("BBB", 0, 1.98, scheduled: false)],
            sourceDigest: "fields")
        #expect(!TaxiHops.isAirportFlight(from: try point(0, 0, 0.002), to: try point(49, 0, 1.978), airports: fields.flightAirports))
        #expect(try RecallAirLegCandidate.candidates(workspace: workspace, catalog: fields).isEmpty)
    }
}
