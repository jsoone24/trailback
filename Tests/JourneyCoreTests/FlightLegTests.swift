import Foundation
import Testing

@testable import JourneyCore

/// The legs a flight has at its ends: drawn as the flight, never as a faint "미확인" line, and no ground
/// trip turned into one. Synthetic positions only.
struct FlightLegTests {
    private func point(_ minutes: Double, _ latitude: Double, _ longitude: Double = 10) throws -> RecallConnectorBuilder.Point {
        .init(time: Date(timeIntervalSince1970: 1_000_000 + minutes * 60), coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude))
    }

    @Test func aFirstLegTooSlowToBeAFlightAloneStaysPartOfTheFlight() throws {
        // 430 km in 112 minutes is 230 km/h: under the pace `kind` reads as a flight. It leaves the airfield,
        // joins an 82 km leg (164 km/h) and then the cruise, with no stop between: all of it is the flight.
        let points = [try point(0, 10.0), try point(112, 13.87), try point(142, 14.61), try point(262, 28.05)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.map(\.kind) == [.flight])
        #expect(lines[0].start == points[0].time && lines[0].end == points[3].time)
        // The same legs, seen as movements: the plan reads them all as the flight.
        let ids = (0..<3).map { _ in UUID() }
        let flying = TaxiHops.flying(zip(ids, [Array(points[0...1]), Array(points[1...2]), Array(points[2...3])]).map { ($0, $1) })
        #expect(flying == [true, true, true])
    }


    @Test func aFlightHopAtAHeldFixSaysNoDistance() {
        // 1.9 km in 107 minutes aboard is a fix the phone held, not how far the aircraft flew.
        #expect(TaxiHops.heldInAir(meters: 1_900, seconds: 107 * 60))
        // A taxi of a few kilometres in a quarter of an hour, and a hop that really moved, keep their distance.
        #expect(!TaxiHops.heldInAir(meters: 3_000, seconds: 15 * 60))
        #expect(!TaxiHops.heldInAir(meters: 96_000, seconds: 9 * 60))
        #expect(!TaxiHops.heldInAir(meters: 1_400_000, seconds: 107 * 60))
    }

    @Test func movesHeldAtAFrozenFixBetweenTwoFlightsAreThatFlight() throws {
        // A climb and cruise to 25.0, then the phone keeps that fix: a move 2 km on at it 107 minutes later and a
        // few photos there seconds apart, then the next fix 1,000 km on twelve seconds later and the cruise
        // after it. The moves at the held fix are the flight, not a walk at it.
        let cruise = [try point(0, 20.0), try point(18, 25.0)]
        let held = [cruise[1], try point(125, 25.018)]
        let repeated = [held[1], try point(125.2, 25.018)]
        let jump = [repeated[1], try point(125.4, 34.0)]
        let after = [jump[1], try point(180, 36.7)]
        let moves = [cruise, held, repeated, jump, after].map { (UUID(), $0) }
        #expect(TaxiHops.flying(moves) == [true, true, true, true, true])
        // A stop between two flights that the next flight leaves at an aircraft's pace is a stopover: it stays on the ground.
        let stopover = [cruise[1], try point(125, 25.018)]
        let departure = [stopover[1], try point(200, 34.0)]
        #expect(TaxiHops.flying([cruise, stopover, departure].map { (UUID(), $0) }) == [true, false, true])
    }

    @Test func groundTravelBetweenTwoFlightsStaysOnTheGroundWhateverTheNextFlightLooksLike() throws {
        // Days in town after a landing, joined end to end, then a gate photo whose fix the phone holds aboard
        // and a jump on faster than any aircraft: the days in town are on the ground, and so is all that is joined to them.
        let landing = [try point(0, 20.0), try point(60, 25.0)]
        let ride = [landing[1], try point(1_500, 25.2)]
        let gate = [ride[1], try point(2_900, 25.2)]
        let held = [gate[1], try point(3_080, 25.201)]
        let jump = [held[1], try point(3_080.2, 34.0)]
        let moves = [landing, ride, gate, held, jump].map { (UUID(), $0) }
        #expect(TaxiHops.flying(moves) == [true, false, false, false, true])
        // A layover whose next flight only looks too fast, from a photo whose clock is off by an hour or two
        // (1,000 km in 40 minutes), stays a stopover.
        let stopover = [landing[1], try point(180, 25.018)]
        let departure = [stopover[1], try point(220, 34.0)]
        #expect(TaxiHops.flying([landing, stopover, departure].map { (UUID(), $0) }) == [true, false, true])
    }

    @Test func theSameFirstLegWithASlowSecondLegIsStillOneFlightOnTheMap() throws {
        // A slow second leg (82 km in 49 minutes) still joins the flight.
        let points = [try point(0, 10.0), try point(112, 13.87), try point(161, 14.61), try point(281, 28.05)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.map(\.kind) == [.flight])
    }

    @Test func aStubBeyondATaxiStepBesideTheCruiseIsTheFlightAndTheTaxiStepStaysTaxi() throws {
        // The roll in 26 s (4 km), a kilometre of taxiing at 46 km/h, the climb, then the cruise: the stub is joined
        // to the cruise only through the taxi step, which is no flight sample itself.
        let stub = [try point(0, 10.0, 20.0), try point(0.43, 10.03, 19.98)]
        let taxi = [stub[1], try point(1.73, 10.04, 19.98)]
        let climb = [taxi[1], try point(2.9, 10.09, 19.94)]
        let cruise = [climb[1], try point(13, 10.88, 19.07)]
        let moves = [(UUID(), stub), (UUID(), taxi), (UUID(), climb), (UUID(), cruise)]
        #expect(TaxiHops.flying(moves) == [true, false, true, true])
        // The taxi step is the aircraft taxiing at the flight's ground end, as before: no road is looked up for it.
        #expect(TaxiHops.movements(moves.map { (id: $0.0, points: $0.1) }) == [moves[1].0])
        // Without the cruise the same stub and taxi step are two ground moves, never a flight.
        #expect(TaxiHops.flying(Array(moves.prefix(2))) == [false, false])
    }

    @Test func taxiPacedMovesDrivingAwayFromTheAirfieldDoNotBridgeToAStubInTown() throws {
        // The cruise, then n movements of a kilometre at 46 km/h going back from where it began, then a stub at
        // aircraft timing. Within 4 km of the flight's ground end they are taxi steps and the stub is the flight;
        // a run of them that drives further than that is a drive, and the stub beyond it is not.
        func chain(taxiSteps count: Int) throws -> [Bool] {
            var moves: [(UUID, [RecallConnectorBuilder.Point])] = []
            let cruise = [try point(100, 43.70), try point(110, 44.8)]
            var next = cruise[0], taxi: [(UUID, [RecallConnectorBuilder.Point])] = []
            for step in 1...count {
                let from = try point(100 - 1.3 * Double(step), 43.70 - 0.009 * Double(step))
                taxi.append((UUID(), [from, next])); next = from
            }
            let stub = [try point(next.time.timeIntervalSince(try point(0, 0).time) / 60 - 0.43, next.coordinate.latitude - 0.0325), next]
            moves = [(UUID(), stub)] + taxi.reversed() + [(UUID(), cruise)]
            return TaxiHops.flying(moves)
        }
        #expect(try chain(taxiSteps: 2) == [true, false, false, true])
        #expect(try chain(taxiSteps: 6) == [false, false, false, false, false, false, false, true])
    }

    @Test func aTaxiStepWithNothingFlyingBeyondItBridgesNothing() throws {
        // A ground leg at 200 km/h behind a taxi-paced step and no flight: it stays on the ground.
        let taxi = [try point(0, 10.0, 20.0), try point(1.3, 10.009, 20.0)]
        let fast = [taxi[1], try point(10, 10.2794, 20.0)]
        #expect(TaxiHops.flying([(UUID(), taxi), (UUID(), fast)]) == [false, false])
    }

    @Test func cabinPhotosThatStayPutBetweenSamplesAreTheFlightButNotAtItsEnd() throws {
        // cruise, a cabin pause of two photos at one place, a cabin step, then the cruise again; a pause after the last sample stays out.
        let cruise = UUID(), pauseA = UUID(), step = UUID(), tail = UUID()
        let a = try point(0, 40), b = try point(120, 50), c = try point(121, 50.0001), d = try point(125, 50.4), e = try point(126, 50.4001)
        let flying = TaxiHops.flying([(cruise, [a, b]), (pauseA, [b, c]), (step, [c, d]), (tail, [d, e])])
        #expect(flying == [true, true, true, false])
    }

    @Test func aStubAtAircraftTimingBesideAFlightIsTheFlightAndAloneItIsUnknown() throws {
        // 4 km in 26 s and then 1 km in 14 s are the roll and the climb; the cruise follows at once.
        let climb = [try point(0, 10.0, 20.0), try point(0.43, 10.03, 19.98), try point(0.67, 10.04, 19.97), try point(115, 18.27, 19.23)]
        #expect(RecallConnectorBuilder.connectors(points: climb, covered: []).map(\.kind) == [.flight])
        // Alone, the same 4 km in 26 s is one wrong position: unknown, as before.
        let lone = [try point(0, 10.0, 20.0), try point(0.43, 10.03, 19.98)]
        #expect(RecallConnectorBuilder.connectors(points: lone, covered: []).map(\.kind) == [.unknown])
    }

    @Test func aFastTrainIntoTheAirportBeforeAWaitStaysOnTheGround() throws {
        // 90 km in 23 minutes is 235 km/h, a high-speed train. It arrives at the airport and waits 90 minutes
        // before the flight: a ground stop between, so the train is no leg of the flight.
        let points = [try point(0, 10.05), try point(23, 10.85, 10), try point(113, 10.85, 10), try point(233, 24.55)]
        let lines = RecallConnectorBuilder.connectors(points: points, covered: [])
        #expect(lines.first?.kind == .photoOrder && lines.first.map { $0.end <= points[2].time } == true)
        #expect(lines.last?.kind == .flight && lines.last?.start == points[2].time)
        #expect(lines.filter { $0.kind == .flight }.count == 1)
        // As movements: the train movement is no flight, the one before the flight's end at the airport is not either.
        let train = UUID(), flight = UUID()
        let flying = TaxiHops.flying([(train, [points[0], points[1]]), (flight, [points[2], points[3]])])
        #expect(flying == [false, true])
    }

    @Test func aFastLegWithNoFlightBesideItIsNotAFlight() throws {
        // 430 km at 230 km/h and nothing in the air: a long unknown jump, never a flight on pace alone.
        let points = [try point(0, 10.0), try point(112, 13.87)]
        #expect(RecallConnectorBuilder.connectors(points: points, covered: []).map(\.kind) == [.unknown])
        let flying = TaxiHops.flying([(UUID(), points)])
        #expect(flying == [false])
    }

    @Test func aFlightRowWithNoNamedEndReadsAsTheFlight() {
        #expect(RecallHopPlaces.flown(RecallHopPlaces.text(from: nil, to: nil)) == "비행")
        #expect(RecallHopPlaces.flown(RecallHopPlaces.text(from: "아든공항", to: nil)) == "아든공항 → 장소 미확인")
        #expect(RecallHopPlaces.flown(RecallHopPlaces.text(from: "아든공항", to: "벨모어")) == "아든공항 → 벨모어")
    }
}
