import Foundation
import Testing
@testable import JourneyCore

/// 위치 (places without a photo) and 제안 행 worked out from synthetic positions, airports and places
/// written in the test: no owner data. Distances are metres north and east of 10° N, 20° E.
struct TripPlaceStopTests {
    static let start = Date(timeIntervalSince1970: 1_781_434_800)
    static func time(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    static func at(_ north: Double, _ east: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: 10 + north / 111_195, longitude: 20 + east / (111_195 * cos(10 * .pi / 180)))
    }
    static func stop(_ name: String, minutes: Double, trip: UUID = UUID(), id: UUID = UUID(), decided: Double = 0) -> TripPlaceStop {
        TripPlaceStop(id: id, tripID: trip, name: name, coordinate: at(0, 0), time: time(minutes), timeIsEstimate: true,
                      kind: .place, source: .mapPoint, decidedAt: time(decided))
    }

    @Test func theNewestRevisionOfEachStopWinsAndARemovedStopLeavesTheItinerary() {
        let trip = UUID()
        let a = Self.stop("호텔", minutes: 30, trip: trip, decided: 0)
        let b = Self.stop("터미널", minutes: 10, trip: trip, decided: 1)
        let renamed = a.revised(name: "호텔 로비", decidedAt: Self.time(2))
        #expect(TripPlaceStop.current([a, b, renamed]).map(\.name) == ["터미널", "호텔 로비"])
        let removed = b.revised(state: .removed, decidedAt: Self.time(3))
        #expect(TripPlaceStop.current([a, b, renamed, removed]).map(\.name) == ["호텔 로비"])
        // ⌘Z appends the revision before again: the stop is back as it was.
        let back = b.revised(state: .active, decidedAt: Self.time(4))
        #expect(TripPlaceStop.current([a, b, renamed, removed, back]).map(\.name) == ["터미널", "호텔 로비"])
        #expect(renamed.id == a.id && renamed.revisionID != a.revisionID)
    }

    @Test func aSuggestionAddedOrTurnedDownIsAnsweredUntilItIsTakenOutAgain() {
        let key = "airport:X:from:1"
        let id = TripPlaceStop.id(forSuggestion: key)
        #expect(id == TripPlaceStop.id(forSuggestion: key))
        let added = TripPlaceStop(id: id, tripID: UUID(), name: "공항", coordinate: Self.at(0, 0), time: Self.time(0), timeIsEstimate: true,
                                  kind: .airportTerminal, source: .airport(id: "X"), suggestionKey: key, decidedAt: Self.time(0))
        #expect(TripPlaceStop.answeredSuggestionKeys([added]) == [key])
        let out = added.revised(state: .removed, decidedAt: Self.time(1))
        #expect(TripPlaceStop.answeredSuggestionKeys([added, out]).isEmpty)
        let dismissed = out.revised(state: .dismissed, decidedAt: Self.time(2))
        #expect(TripPlaceStop.answeredSuggestionKeys([added, out, dismissed]) == [key])
        #expect(TripPlaceStop.current([added, out, dismissed]).isEmpty)
    }

    @Test func aStopPutInAGapStartsInItsMiddleOnTheLineBetweenItsNeighbours() {
        #expect(TripPlaceStop.slotTime(after: Self.time(0), before: Self.time(60)) == Self.time(30))
        #expect(TripPlaceStop.slotTime(after: Self.time(10), before: nil) == Self.time(11))
        #expect(TripPlaceStop.slotTime(after: nil, before: Self.time(10)) == Self.time(9))
        #expect(TripPlaceStop.slotTime(after: nil, before: nil) == nil)
        let middle = TripPlaceStop.slotCoordinate(at: Self.time(30), after: (Self.time(0), Self.at(0, 0)), before: (Self.time(60), Self.at(1000, 0)))
        #expect(abs(GeoMath.distance(middle!, Self.at(500, 0))) < 1)
        #expect(TripPlaceStop.slotCoordinate(at: Self.time(5), after: (Self.time(0), Self.at(0, 0)), before: nil) == Self.at(0, 0))
    }

    @Test func aStopIsAPositionTheRouteChainsWithThePhotosNearestInTime() throws {
        let source = UUID(), other = UUID()
        let photo = TrackObservation(sourceID: source, segmentID: "photo:folder:cam", timestamp: Self.time(0), coordinate: Self.at(0, 0),
                                     accuracyMeters: 5, origin: .photoGPS, sourcePath: "photos/\(UUID().uuidString)/embeddedGPS")
        let far = TrackObservation(sourceID: other, segmentID: "photo:folder:other", timestamp: Self.time(500), coordinate: Self.at(0, 0),
                                   accuracyMeters: 5, origin: .photoGPS, sourcePath: "photos/\(UUID().uuidString)/embeddedGPS")
        let track = TrackObservation(sourceID: UUID(), segmentID: "gpx", timestamp: Self.time(9), coordinate: Self.at(0, 0),
                                     accuracyMeters: 5, origin: .recordedTrack, sourcePath: "gpx")
        let stop = Self.stop("터미널", minutes: 10)
        let gone = Self.stop("뺀 곳", minutes: 12).revised(state: .removed)
        let points = TripPlaceStop.routeObservations([stop, gone], among: [photo, far, track])
        #expect(points.count == 1)
        let point = try #require(points.first)
        #expect(point.id == stop.id && point.sourceID == source && point.segmentID == "photo:folder:cam")
        #expect(point.origin == .humanPhotoPlace && point.accuracyMeters == nil && point.timestamp == stop.time)
        // Never a photo's GPS: it names the stop.
        #expect(point.recallPhotoID == nil && point.placeStopID == stop.id)
        // A trip with no photo position chains its stops on their own.
        let alone = TripPlaceStop.routeObservations([stop], among: [track])
        #expect(alone.first?.segmentID == "placeStop" && alone.first?.sourceID != track.sourceID)
    }

    // MARK: Landmark answers taken back

    static func visit(_ key: Int64, _ name: String, _ members: [UUID], confirmed: Bool = false) -> RecallLandmarkVisit {
        RecallLandmarkVisit(landmarkKey: key, names: OfflineNames(name: name, ko: name), placeClass: .monument, latitude: 10, longitude: 20,
            memberPhotoIDs: members, start: time(0), end: time(20), score: 70,
            evidence: .init(dwellSeconds: 1200, photos: members.count, insideFraction: 1, headingHits: 0, vision: nil),
            alternatives: [.init(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20, score: 50)], isConfirmed: confirmed)
    }

    @Test func anAddedLandmarkTakenBackIsAGuessAgain() {
        let photos = (0..<4).map { _ in UUID() }
        let guess = Self.visit(1, "기념탑", photos)
        let confirmed = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .confirmed, decidedAt: Self.time(0))
        let added = LandmarkVisitAnswer.apply([confirmed], to: [guess], photoTimes: [:])
        #expect(added.first?.isConfirmed == true)
        let cleared = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .cleared, decidedAt: Self.time(1))
        let back = LandmarkVisitAnswer.apply([confirmed, cleared], to: added, photoTimes: [:], restoring: guess)
        #expect(back.count == 1 && back[0].isConfirmed == false && back[0].title == "기념탑" && back[0].id == guess.id)
        // The newest answer wins: the taken-back answer no longer keeps the visit when the trip is worked out again.
        #expect(LandmarkVisitAnswer.effective([confirmed, cleared]) == [cleared])
        #expect(LandmarkVisitAnswer.apply([confirmed, cleared], to: [], photoTimes: [:]).isEmpty)
        // Answered again after that, it is the owner's again.
        let again = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .confirmed, decidedAt: Self.time(2))
        #expect(LandmarkVisitAnswer.apply([confirmed, cleared, again], to: [guess], photoTimes: [:]).first?.isConfirmed == true)
    }

    @Test func aTurnedDownLandmarkTakenBackIsOfferedAgainAndStaysOffered() {
        let photos = (0..<4).map { _ in UUID() }
        let guess = Self.visit(1, "기념탑", photos)
        let rejected = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .rejected, decidedAt: Self.time(0))
        let gone = LandmarkVisitAnswer.apply([rejected], to: [guess], photoTimes: [:])
        #expect(gone.isEmpty)
        let cleared = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .cleared, decidedAt: Self.time(1))
        let back = LandmarkVisitAnswer.apply([rejected, cleared], to: gone, photoTimes: [:], restoring: guess)
        #expect(back.map(\.landmarkKey) == [1] && back[0].isConfirmed == false)
        // Worked out again, the recogniser's guess is no longer held down by the old rejection.
        #expect(LandmarkVisitAnswer.apply([rejected, cleared], to: [guess], photoTimes: [:]).map(\.landmarkKey) == [1])
        #expect(LandmarkVisitAnswer.rejections([rejected, cleared]).isEmpty)
    }

    @Test func aLandmarkReplacedAndTakenBackNamesTheFirstGuessAgain() {
        let photos = (0..<4).map { _ in UUID() }
        let guess = Self.visit(1, "기념탑", photos)
        let chose = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .chose(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20),
                                        decidedAt: Self.time(0))
        let named = LandmarkVisitAnswer.apply([chose], to: [guess], photoTimes: [:])
        #expect(named.first?.landmarkKey == 9)
        let cleared = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .cleared, decidedAt: Self.time(1))
        let back = LandmarkVisitAnswer.apply([chose, cleared], to: named, photoTimes: [:], restoring: guess)
        #expect(back.count == 1 && back[0].landmarkKey == 1 && !back[0].isConfirmed && back[0].title == "기념탑")
    }

    @Test func anAddedLandmarkReplacedAndTakenBackIsAddedAgain() {
        let photos = (0..<4).map { _ in UUID() }
        let guess = Self.visit(1, "기념탑", photos)
        let confirmed = LandmarkVisitAnswer(tripID: UUID(), visit: guess, decision: .confirmed, decidedAt: Self.time(0))
        let added = LandmarkVisitAnswer.apply([confirmed], to: [guess], photoTimes: [:])
        let chose = LandmarkVisitAnswer(tripID: UUID(), visit: added[0], decision: .chose(key: 9, name: "옆 성당", latitude: 10.001, longitude: 20),
                                        decidedAt: Self.time(1))
        let replaced = LandmarkVisitAnswer.apply([confirmed, chose], to: added, photoTimes: [:])
        #expect(replaced.first?.landmarkKey == 9)
        // ⌘Z gives the answer before again, newest of all: the added landmark, not a guess.
        let again = confirmed.renewed(decidedAt: Self.time(2))
        #expect(again.id != confirmed.id && again.decision == .confirmed)
        let back = LandmarkVisitAnswer.apply([confirmed, chose, again], to: replaced, photoTimes: [:])
        #expect(back.count == 1 && back[0].landmarkKey == 1 && back[0].isConfirmed && back[0].title == "기념탑")
        // And it stays added when the trip is worked out again.
        #expect(LandmarkVisitAnswer.apply([confirmed, chose, again], to: [guess], photoTimes: [:]).first?.isConfirmed == true)
    }

    @Test func onlyUnansweredLandmarksAreSuggestions() {
        let photos = (0..<4).map { _ in UUID() }, others = (0..<4).map { _ in UUID() }
        let set = RecallLandmarkVisitSet(tripID: UUID(), analysisID: nil, storeBuildID: "",
            visits: [Self.visit(1, "기념탑", photos), Self.visit(2, "성당", others, confirmed: true)])
        let suggestions = RecallPlaceSuggestions.landmarks(set)
        #expect(suggestions.map(\.title) == ["기념탑"] && suggestions[0].isLandmark && suggestions[0].photoIDs == photos)
    }

    // MARK: Airports

    /// A square footprint `half` metres each way around (north, east), as an airport of the catalog.
    static func airport(_ id: String, _ name: String, north: Double, east: Double, half: Double, scheduled: Bool = true) -> AirportPlace {
        let ring = [at(north - half, east - half), at(north - half, east + half), at(north + half, east + half),
                    at(north + half, east - half), at(north - half, east - half)].map { E7Point(latitude: $0.latitude, longitude: $0.longitude) }
        var place = AirportPlace(id: id, iata: id, name: name, coordinate: at(north, east), country: "", type: "large_airport",
                                 scheduledService: scheduled)
        place.footprint = [E7Part(points: ring)]
        return place
    }

    @Test func aFlightFromTownSuggestsTheAirportItLeftFromAndTheOneItReached() throws {
        // Home town at 0 km; its airport 30 km east, a small field 5 km north. The destination is 900 km
        // north, its airport 20 km west of the first photo there.
        let catalog = AirportCatalog(airports: [
            Self.airport("AAA", "출발 공항", north: 0, east: 30_000, half: 1_500),
            Self.airport("FLD", "작은 비행장", north: 5_000, east: 0, half: 300, scheduled: false),
            Self.airport("BBB", "도착 공항", north: 900_000, east: -20_000, half: 1_500),
        ], sourceDigest: "test")
        let points: [RecallConnectorBuilder.Point] = [
            .init(time: Self.time(0), coordinate: Self.at(0, 0)),
            .init(time: Self.time(150), coordinate: Self.at(900_000, 0)),
            .init(time: Self.time(170), coordinate: Self.at(900_100, 0)),
        ]
        let found = RecallPlaceSuggestions.airportsAndFlights(points: points, catalog: catalog)
        #expect(found.suggestions.map(\.title) == ["출발 공항", "도착 공항"])
        guard found.suggestions.count == 2 else { return }
        #expect(found.suggestions.map(\.kind) == [.airport(id: "AAA", departure: true), .airport(id: "BBB", departure: false)])
        #expect(found.flights == [DateInterval(start: Self.time(0), end: Self.time(150))])
        // Each is offered for that flight hop.
        #expect(found.suggestions.map(\.leg) == [found.flights[0], found.flights[0]])
        let departure = found.suggestions[0], arrival = found.suggestions[1]
        #expect(departure.time > Self.time(0) && departure.time < arrival.time && arrival.time < Self.time(150))
        // Once added (the stop is where the flight starts) or turned down, it is not offered again.
        let withStop = [RecallConnectorBuilder.Point(time: departure.time, coordinate: try #require(departure.coordinate), pinned: true)] + points
        #expect(RecallPlaceSuggestions.airports(points: withStop, catalog: catalog).map(\.title) == ["도착 공항"])
        #expect(RecallPlaceSuggestions.airports(points: points, catalog: catalog, answered: [arrival.id]).map(\.title) == ["출발 공항"])
    }

    @Test func aReadingTakenAboardIsNoAirportTheFlightLeftFromOrCameDownAt() {
        // An airport lies under the flight 600 km out; a cabin photo is placed there an hour after leaving.
        let catalog = AirportCatalog(airports: [
            Self.airport("AAA", "출발 공항", north: 0, east: 30_000, half: 1_500),
            Self.airport("MID", "지나친 공항", north: 600_000, east: 20_000, half: 1_500),
            Self.airport("BBB", "도착 공항", north: 3_000_000, east: -20_000, half: 1_500),
        ], sourceDigest: "test")
        // 90 minutes beyond cruise in all: no stopover, the reading was taken aboard.
        let aboard: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(0, 0)),
            .init(time: Self.time(60), coordinate: Self.at(600_000, 0)), .init(time: Self.time(290), coordinate: Self.at(3_000_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: aboard, catalog: catalog).map(\.title) == ["출발 공항", "도착 공항"])
        // Four hours at the same spot between two flights is a stopover, offered both ways.
        let stopover: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(0, 0)),
            .init(time: Self.time(60), coordinate: Self.at(600_000, 0)), .init(time: Self.time(300), coordinate: Self.at(600_000, 0)),
            .init(time: Self.time(530), coordinate: Self.at(3_000_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: stopover, catalog: catalog).map(\.title) == ["출발 공항", "지나친 공항", "지나친 공항", "도착 공항"])
    }

    @Test func aRunOfJoinedFlightsOffersOnlyItsOwnDepartureAndArrival() throws {
        func span(_ from: Double, _ to: Double) -> DateInterval { DateInterval(start: Self.time(from), end: Self.time(to)) }
        func airport(_ id: String, departure: Bool, leg: DateInterval?, east: Double = 20) -> RecallPlaceSuggestion {
            RecallPlaceSuggestion(id: "\(id):\(departure)", kind: .airport(id: id, departure: departure), title: id, latitude: 10, longitude: east,
                                  time: (leg?.start ?? Self.time(0)).addingTimeInterval(60), photoIDs: [], leg: leg)
        }
        // A run drawn as one flight from minute 10 to 290, from (10, 20) to (10, 30); readings taken aboard cut it
        // into three flight hops.
        let run = RecallPlaceSuggestions.FlownRun(span: span(10, 290), from: try GeoCoordinate(latitude: 10, longitude: 20),
                                                  to: try GeoCoordinate(latitude: 10, longitude: 30))
        let hops = [span(10, 100), span(100, 200), span(200, 290), span(400, 500)]
        let suggestions = [airport("DEP", departure: true, leg: hops[0]), airport("OVER1", departure: false, leg: hops[0]),
                           airport("OVER2", departure: true, leg: hops[1]), airport("OVER3", departure: false, leg: hops[1]),
                           airport("OVER4", departure: true, leg: hops[2]), airport("ARR", departure: false, leg: hops[2], east: 30),
                           airport("LATER", departure: true, leg: hops[3]), airport("TICKET", departure: true, leg: nil)]
        let kept = RecallPlaceSuggestions.withoutFlownOver(suggestions, joined: [run])
        #expect(kept.map(\.title) == ["DEP", "ARR", "LATER", "TICKET"])
        // The descent's readings were too close together to be flight hops: the last long pair of readings came
        // down in the air before the run ended. The run still offers an arrival at where it landed (5 km off)…
        let early = [airport("DEP", departure: true, leg: span(10, 100)), airport("OVER5", departure: false, leg: span(100, 200), east: 24),
                     airport("NEAR", departure: false, leg: span(200, 250), east: 29.95)]
        #expect(RecallPlaceSuggestions.withoutFlownOver(early, joined: [run]).map(\.title) == ["DEP", "NEAR"])
        // …but not the airport flown over last, 110 km short of it, though it is the nearest one offered.
        let short = [airport("DEP", departure: true, leg: span(10, 100)), airport("FLOWN", departure: false, leg: span(200, 250), east: 29)]
        #expect(RecallPlaceSuggestions.withoutFlownOver(short, joined: [run]).map(\.title) == ["DEP"])
        // Unless a boarding pass already offers the arrival at that end.
        let ticket = RecallPlaceSuggestion(id: "ticket", kind: .airport(id: "T", departure: false), title: "T", latitude: 10, longitude: 30,
                                           time: Self.time(410), photoIDs: [])
        #expect(RecallPlaceSuggestions.withoutFlownOver(early + [ticket], joined: [run]).map(\.title) == ["DEP", "T"])
        // Without a run every one stays.
        #expect(RecallPlaceSuggestions.withoutFlownOver(suggestions, joined: []).count == suggestions.count)
    }

    @Test func aBoardingPassOffersBothItsAirportsAtTheMomentsTheFlightLeftAndCameDown() throws {
        // No photo has a position: only the ticket says where the flight went.
        let catalog = AirportCatalog(airports: [Self.airport("AAA", "출발 공항", north: 0, east: 0, half: 1_500),
                                                Self.airport("BBB", "도착 공항", north: 900_000, east: 0, half: 1_500)], sourceDigest: "test")
        let ticket = FlightTicketLeg(photoID: UUID(), departure: Self.time(0), originCode: "AAA", destinationCode: "BBB",
                                     origin: Self.at(0, 0), destination: Self.at(900_000, 0))
        let flight = PhotoFixFusion.TicketPhases(ticket: ticket, landed: Self.time(80), tookOff: Self.time(10), phases: [:])
        let found = RecallPlaceSuggestions.airportsAndFlights(points: [], catalog: catalog, tickets: [flight])
        #expect(found.suggestions.map(\.kind) == [.airport(id: "AAA", departure: true), .airport(id: "BBB", departure: false)])
        #expect(found.suggestions.map(\.time) == [Self.time(10), Self.time(80)])
        #expect(found.flights == [DateInterval(start: Self.time(10), end: Self.time(80))])
        // Added or turned down, each is not offered again; without flights, none is.
        let answered = Set(found.suggestions.prefix(1).map(\.id))
        #expect(RecallPlaceSuggestions.airportsAndFlights(points: [], catalog: catalog, answered: answered, tickets: [flight]).suggestions.map(\.title) == ["도착 공항"])
        #expect(RecallPlaceSuggestions.airportsAndFlights(points: [], catalog: catalog, infersFlights: false, tickets: [flight]).suggestions.isEmpty)
    }

    @Test func noAirportIsSuggestedWhereThePhotoWasTakenAtItOrOnAGroundTrip() {
        let catalog = AirportCatalog(airports: [Self.airport("AAA", "출발 공항", north: 0, east: 0, half: 1_500),
                                                Self.airport("BBB", "도착 공항", north: 900_000, east: 0, half: 1_500)], sourceDigest: "test")
        // Taken inside both airports: the line already starts and ends there.
        let atAirports: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(0, 0)),
                                                         .init(time: Self.time(150), coordinate: Self.at(900_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: atAirports, catalog: catalog).isEmpty)
        // 40 km in an hour is a drive, not a flight.
        let drive: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(10_000, 0)),
                                                    .init(time: Self.time(60), coordinate: Self.at(50_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: drive, catalog: catalog).isEmpty)
    }

    @Test func theAirportTheTimeAllowsIsChosenOverALargerOneTheFlightCouldNotReach() throws {
        // A large airport 40 km away and a smaller scheduled one 10 km away, for a 5,000 km flight
        // (about 333 minutes in the air).
        let catalog = AirportCatalog(airports: [Self.airport("FAR", "먼 공항", north: 0, east: 40_000, half: 2_000),
                                                Self.airport("NEA", "가까운 공항", north: 0, east: -10_000, half: 600)], sourceDigest: "test")
        // It leaves 45 minutes after the photo: only the near one can be reached in time.
        let quick: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(0, 0)),
                                                    .init(time: Self.time(378), coordinate: Self.at(5_000_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: quick, catalog: catalog).first?.kind == .airport(id: "NEA", departure: true))
        // With hours to spare, the large airport is the likelier for so long a flight.
        let slow: [RecallConnectorBuilder.Point] = [.init(time: Self.time(0), coordinate: Self.at(0, 0)),
                                                   .init(time: Self.time(633), coordinate: Self.at(5_000_000, 0))]
        #expect(RecallPlaceSuggestions.airports(points: slow, catalog: catalog).first?.kind == .airport(id: "FAR", departure: true))
    }
}

/// 위치 through a real library: kept, read into the trip's workspace as a route position, and the
/// library copied before the first one.
struct TripPlaceStopLibraryTests {
    @Test func aStopIsKeptReadByTheRouteAndTheLibraryIsCopiedFirst() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["10:00:00", "10:20:00", "11:40:00"].enumerated() {
            _ = try fixture.photo("Stop\(index).jpg", wallTime: "2026:06:14 \(wall)", longitudeEast: 151.2 + Double(index) * 0.01)
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Stops")
        await library.setKeepsAutomaticCopies(true)
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Stops", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        #expect(try await library.tripWorkspace(tripID: tripID).isAnalysisStale == false)
        let times = try await library.tripWorkspace(tripID: tripID).photos.compactMap(\.time).sorted()
        let copies = library.snapshotsURL
        let before = (try? FileManager.default.contentsOfDirectory(atPath: copies.path).filter { $0.hasPrefix("Archive-") }) ?? []
        for name in before { try FileManager.default.removeItem(at: copies.appendingPathComponent(name)) }

        // Halfway between the second and third photos, wherever the fixture puts them.
        let placed = try await library.tripWorkspace(tripID: tripID).photos.filter { $0.time != nil }
            .sorted { $0.time! < $1.time! }.compactMap(\.coordinate)
        try #require(placed.count == 3)
        let coordinate = try GeoCoordinate(latitude: placed[1].latitude, longitude: (placed[1].longitude + placed[2].longitude) / 2)
        let time = try #require(TripPlaceStop.slotTime(after: times[1], before: times[2]))
        let stop = TripPlaceStop(tripID: tripID, name: "터미널", coordinate: coordinate, time: time, timeIsEstimate: true,
                                 kind: .airportTerminal, source: .airport(id: "TST"))
        let kept = try await library.savePlaceStops([stop])
        #expect(kept.map(\.name) == ["터미널"])
        // The first stop of this library copied it first; the next one does not need to.
        let after = try FileManager.default.contentsOfDirectory(atPath: copies.path).filter { $0.hasPrefix("Archive-") }
        #expect(after.count == 1)

        // The workspace has it as a position the route passes, so the route is out of date until worked out again.
        let workspace = try await library.tripWorkspace(tripID: tripID)
        #expect(workspace.placeStops.map(\.id) == [stop.id])
        let point = try #require(workspace.observations.first { $0.id == stop.id })
        #expect(point.origin == .humanPhotoPlace && point.placeStopID == stop.id && point.recallPhotoID == nil)
        #expect(workspace.isAnalysisStale)
        let again = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        #expect(again.id != analysis.id && again.observationIDs?.contains(stop.id) == true)

        // Taken out: gone from the itinerary and the route, its revisions kept.
        _ = try await library.savePlaceStops([stop.revised(state: .removed)])
        #expect(try await library.tripPlaceStops(tripID: tripID).isEmpty)
        #expect(try await library.tripPlaceStopRevisions(tripID: tripID).count == 2)
        #expect(try await library.tripWorkspace(tripID: tripID).observations.contains { $0.id == stop.id } == false)
        // Another trip's stop is refused.
        await #expect(throws: (any Error).self) { try await library.savePlaceStops([TripPlaceStopTests.stop("다른 여행", minutes: 0)]) }
    }

    @Test func aLandmarkTurnedDownAndTakenBackIsAGuessAgainInTheLibrary() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let tags = ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑", "wikidata": "Q1", "wikipedia": "en:Test",
                    "name:fr": "Monument", "name:de": "Denkmal", "name:ja": "記念塔", "name:es": "Monumento"]
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, tags, rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)
        let set = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store))
        let visit = try #require(set.visits.first)

        // The name field finds it in the store by any of its names, around a point.
        #expect(try store.places(named: "기념탑", near: spot, radius: 5_000).first?.names.ko == "시험 기념탑")
        #expect(try store.places(named: "test MONUMENT", near: spot, radius: 5_000).count == 1)
        #expect(try store.places(named: "없는 곳", near: spot, radius: 5_000).isEmpty)

        let rejected = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .rejected))
        #expect(rejected.visits.isEmpty)
        let back = try #require(try await library.clearLandmarkAnswer(tripID: tripID, restoring: visit))
        #expect(back.visits.map(\.id) == [visit.id] && back.visits.first?.isConfirmed == false)
        // And it stays a guess when the trip is worked out again.
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.first?.isConfirmed == false)
        // Added, then taken back: a guess again.
        _ = try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .confirmed)
        let unadded = try #require(try await library.clearLandmarkAnswer(tripID: tripID, restoring: visit, undoing: .confirmed))
        #expect(unadded.visits.first?.isConfirmed == false)

        // Added, then 일정에서 빼기, then ⌘Z: added again, and still added when worked out again.
        let added = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: visit.id, decision: .confirmed)?.visits.first)
        #expect(added.isConfirmed)
        let removed = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: added.id, decision: .rejected))
        #expect(removed.visits.isEmpty)
        let restored = try #require(try await library.clearLandmarkAnswer(tripID: tripID, restoring: added, undoing: .rejected))
        #expect(restored.visits.map(\.landmarkKey) == [visit.landmarkKey] && restored.visits.first?.isConfirmed == true)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.first?.isConfirmed == true)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: store)?.visits.first?.isConfirmed == true)
        // An answer taken back with none before it is kept apart from the answers an older build reads.
        let kinds = try await library.landmarkAnswerKindCounts()
        #expect(kinds.cleared == 2 && kinds.answers == 5)
    }

    @Test func anAnswerToAVisitWorkedOutAgainSinceLandsOnTheVisitOfTheSameLandmarkAndPhotos() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        for (index, wall) in ["23:15:30", "23:18:30", "23:21:30", "23:24:30", "23:27:30"].enumerated() {
            _ = try fixture.photo("Visit\(index).jpg", wallTime: "2026:06:14 \(wall)")
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start,
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        let spot = try #require(try await library.tripWorkspace(tripID: tripID).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let folder = try OfflinePlaceStoreTests.folder(); defer { try? FileManager.default.removeItem(at: folder) }
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, ["historic": "monument", "name": "Test Monument", "wikidata": "Q1", "wikipedia": "en:Test",
                "name:ko": "시험 기념탑", "name:fr": "Monument", "name:de": "Denkmal", "name:ja": "記念塔", "name:es": "Monumento"],
                rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)
        let current = try #require(try await library.recognizeLandmarkVisits(tripID: tripID, places: store)?.visits.first)
        let members = current.memberPhotoIDs
        #expect(members.count >= 2)

        // As the owner saw it before the visits were worked out again: one more photo first, so another id.
        let seen = RecallLandmarkVisit(landmarkKey: current.landmarkKey, names: current.names, placeClass: current.placeClass,
            latitude: current.latitude, longitude: current.longitude, memberPhotoIDs: [UUID()] + members, start: current.start,
            end: current.end, score: current.score, evidence: current.evidence, alternatives: current.alternatives, isConfirmed: false)
        #expect(seen.id != current.id)
        // Another landmark's visit of the same photos, and the same landmark's of other photos, stand for nothing here.
        let otherPlace = RecallLandmarkVisit(landmarkKey: current.landmarkKey + 1, names: current.names, placeClass: current.placeClass,
            latitude: current.latitude, longitude: current.longitude, memberPhotoIDs: [UUID()] + members, start: current.start,
            end: current.end, score: current.score, evidence: current.evidence, alternatives: [], isConfirmed: false)
        let otherPhotos = RecallLandmarkVisit(landmarkKey: current.landmarkKey, names: current.names, placeClass: current.placeClass,
            latitude: current.latitude, longitude: current.longitude, memberPhotoIDs: [UUID(), UUID()], start: current.start,
            end: current.end, score: current.score, evidence: current.evidence, alternatives: [], isConfirmed: false)
        #expect(try await library.answerLandmarkVisit(tripID: tripID, seen: otherPlace, decision: .confirmed) == nil)
        #expect(try await library.answerLandmarkVisit(tripID: tripID, seen: otherPhotos, decision: .confirmed) == nil)
        #expect(try await library.landmarkAnswerKindCounts().answers == 0)

        let kept = try #require(try await library.answerLandmarkVisit(tripID: tripID, seen: seen, decision: .confirmed))
        #expect(kept.visit.id == current.id)
        #expect(kept.set.visits.count == 1 && kept.set.visits.first?.isConfirmed == true)
        #expect(try await library.recallLandmarkVisits(tripID: tripID)?.visits.first?.isConfirmed == true)
    }
}

extension LibrarySession {
    /// The landmark answers kept, under the kind every build reads and under the taken-back kind.
    func landmarkAnswerKindCounts() throws -> (answers: Int, cleared: Int) {
        (try database.entities("landmarkVisitAnswer", as: LandmarkVisitAnswer.self).count,
         try database.entities(Self.clearedAnswerKind, as: LandmarkVisitAnswer.self).count)
    }
}
