#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
@testable import JourneyCore

/// The context the app computes for a photo, closed questions to a mock local model, and the
/// checks built on them. No real model, place store or photo is used.
struct LocalAIContextTests {
    let start = TripTests.start   // 2026-06-14 00:00 UTC
    func at(_ hours: Double) -> Date { start.addingTimeInterval(hours * 3_600) }

    func moment(_ hours: Double, _ lat: Double?, _ lon: Double?) throws -> TripPhotoMoment { try moment(UUID(), hours, lat, lon) }
    func moment(_ id: UUID, _ hours: Double, _ lat: Double?, _ lon: Double?, basis: TripPhotoMoment.LocationBasis = .embedded) throws -> TripPhotoMoment {
        let coordinate = try lat.flatMap { lat in try lon.map { try GeoCoordinate(latitude: lat, longitude: $0) } }
        return TripPhotoMoment(photoID: id, time: at(hours), coordinate: coordinate, locationBasis: coordinate == nil ? .unknown : basis,
            clockRevisionID: nil, locationRevisionID: nil)
    }

    func workspace(_ photos: [TripPhotoMoment], flights: [(Double, Double)] = []) -> TripWorkspace {
        let trip = TravelTrip(id: UUID(), title: "Synthetic", start: at(-24), end: at(72), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let movements = flights.map { MovementCandidate(id: UUID(), sourceID: UUID(), start: at($0.0), end: at($0.1), pointIDs: [],
            kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [.flight], method: "test") }
        let analysis = TripAnalysis(id: UUID(), tripRevisionID: revision.id, inputSignature: "", generatedAt: start, algorithm: "test",
            visits: [], movements: movements, photos: [], warnings: [], observationIDs: nil, providerIntervals: [])
        return TripWorkspace(revision: revision, analysis: analysis, isAnalysisStale: false, observations: [], photos: photos,
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
    }

    /// One day in Ardenvale's zone (UTC+1), covering the test's hours.
    var days: [TripRecallDay] {
        [TripRecallDay(id: "2026-06-14", number: 2, interval: DateInterval(start: at(-1), end: at(47)), localTimeZoneID: "Etc/GMT-1")]
    }

    /// A transport that answers `reply` and records what it was sent.
    final class Mock: @unchecked Sendable {
        var prompts: [String] = [], imageCounts: [Int] = []
        let reply: String
        init(_ reply: String) { self.reply = reply }
        var send: LocalAITransport {
            { [self] prompt, images, _ in prompts.append(prompt); imageCounts.append(images.count); return (Data(reply.utf8), "mock-model") }
        }
    }

    // MARK: Sun and context

    @Test func sunElevationFollowsTheInstantAndPlace() throws {
        // June solstice, solar noon on the equator at Greenwich: about 90 − 23.4°.
        let noon = try #require(ISO8601DateFormatter().date(from: "2024-06-20T12:02:00Z"))
        #expect(abs(SunPosition.elevation(at: noon, try GeoCoordinate(latitude: 0, longitude: 0)) - 66.6) < 1)
        // Ardenvale: midnight UTC is night, 13:00 UTC is high day.
        let ardenvale = try GeoCoordinate(latitude: 30.02, longitude: -12.00)
        #expect(SunPosition.elevation(at: at(0), ardenvale) < -20)
        #expect(SunPosition.elevation(at: at(13), ardenvale) > 60)
        #expect(PhotoContext.Sun(elevation: -3) == .twilight)
    }

    @Test func contextComesFromTheDayZoneTheNeighboursAndTheMoves() throws {
        let target = UUID()
        let photos = [try moment(-0.5, 30.0000, -12.0000), try moment(-0.1, 30.0010, -12.0000),
                      try moment(target, 13, 30.0020, -12.0000), try moment(13.0 + 2 / 3_600, 30.0020, -12.0000),
                      try moment(13.1, 30.0030, -12.0000)]
        let ws = workspace(photos.sorted { $0.time! < $1.time! })
        let context = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, scenes: [photos[1].id: "street"],
            devices: Dictionary(uniqueKeysWithValues: photos.map { ($0.id, "cam") })))
        #expect(context.time.zoneID == "Etc/GMT-1")          // the day's zone, not the trip's Asia/Seoul
        #expect(context.time.localText.hasSuffix("14:00"))
        #expect(context.time.sun == .daylight)
        #expect(context.time.dayNumber == 2)
        #expect(context.position.source == .gps)
        #expect(context.after.first.map { abs($0.offsetSeconds - 2) < 0.1 } == true)
        #expect(context.after.count == 2)                          // the burst-mate 2 s later and the photo 6 min later
        #expect(context.route.after.map { $0.kmh < 10 } == true)
        #expect(!context.route.inFlightWindow)
        // Lines only for the fields asked, never coordinates.
        let text = context.lines([.time, .sun, .route]).joined(separator: "\n")
        #expect(text.contains("Etc/GMT-1") && text.contains("daylight") && !text.contains("30.0"))
        #expect(!context.lines([.time]).joined().contains("elevation"))

        // Its own GPS in doubt: the position is estimated from the photos around it.
        let doubted = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, hidden: [target]))
        #expect(doubted.position.source == .estimate)

        // Neighbours are not worked out when they are not sent, and places (its own too) are asked only with .places.
        var asked = 0
        let lookup: (GeoCoordinate) -> PhotoContext.PlaceLookup? = { _ in asked += 1; return .init(settlement: "Ardenvale") }
        let bare = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, places: lookup, fields: [.time, .position]))
        #expect(bare.before.isEmpty && bare.after.isEmpty && asked == 0 && !bare.position.placesChecked)
        let placed = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, places: lookup, fields: [.position, .places]))
        #expect(placed.before.isEmpty && asked == 1 && placed.position.placesChecked)
        let unnamed = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, places: lookup, fields: [.neighbours]))
        #expect(!unnamed.after.isEmpty && unnamed.after.allSatisfy { $0.place == nil })
        #expect(!unnamed.lines([.neighbours]).joined().contains("Ardenvale"))
        let named = try #require(PhotoContext.build(photoID: target, workspace: ws, days: days, places: lookup))
        #expect(named.lines([.neighbours, .places]).joined().contains("Ardenvale"))
    }

    @Test func contextTextStopsAt1200Characters() throws {
        // Six neighbours with long place names make far more than 1,200 characters.
        let target = UUID()
        let photos = try (0..<7).map { try moment($0 == 3 ? target : UUID(), 13 + Double($0) * 0.1, 30.00 + Double($0) * 0.001, -12.00) }
        let long: (GeoCoordinate) -> PhotoContext.PlaceLookup? = { _ in .init(places: [.init(key: 1, name: String(repeating: "Plaza ", count: 30), kind: .square)]) }
        let scenes = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, "aircraft_cabin_in_flight") })
        let devices = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, "cam") })
        let context = try #require(PhotoContext.build(photoID: target, workspace: workspace(photos), days: days, places: long,
            scenes: scenes, devices: devices))
        let lines = context.lines(.all)
        #expect(context.before.count == 3 && context.after.count == 3)
        #expect(lines.reduce(0) { $0 + $1.count + 1 } <= 1_200)
        #expect(lines.count < 3 + 3 + 6)                           // time, sun, position; three of route; six photos: some left out
        #expect(lines.first?.hasPrefix("Time:") == true)           // in order: the first parts are kept
    }

    // MARK: Closed questions

    func question(_ choices: [LocalAIChoice], several: Bool = false) -> LocalAIQuestion {
        .init(task: "test", question: "Which?", choices: choices, allowsSeveral: several, images: [Data([1]), Data([2])])
    }

    @Test func aPickOutsideTheChoicesIsUnreadable() async throws {
        let choices = [LocalAIChoice(id: "c1", label: "Alpha"), LocalAIChoice(id: "c2", label: "Beta")]
        let mock = Mock(#"{"choice": "c2", "confidence": 0.9, "reason": "the sign says Beta"}"#)
        guard case .answered(let verdict) = try await LocalAIAsk.choose(question(choices), send: mock.send) else { Issue.record("no answer"); return }
        #expect(verdict.choice == "c2" && verdict.model == "mock-model" && verdict.confidence == 0.9)
        #expect(verdict.input.task == "test" && verdict.input.choices == ["c1=Alpha", "c2=Beta"] && verdict.input.imageCount == 2)
        #expect(mock.prompts[0].contains("- c1: Alpha") && mock.prompts[0].contains("- none:"))
        #expect(mock.imageCounts == [2])

        let invented = Mock(#"{"choice": "Ardenvale Minster", "confidence": 1}"#)
        guard case .invalid(let raw, _) = try await LocalAIAsk.choose(question(choices), send: invented.send) else { Issue.record("read"); return }
        #expect(raw.contains("Ardenvale Minster"))

        let none = Mock(#"{"choice": "none", "confidence": 0.4, "reason": "none fits"}"#)
        guard case .answered(let nothing) = try await LocalAIAsk.choose(question(choices), send: none.send) else { Issue.record("none"); return }
        #expect(nothing.choice == nil && nothing.choices.isEmpty)
    }

    @Test func severalPicksAreReadOnlyWhenEveryIdWasOffered() async throws {
        let lines = (1...3).map { LocalAIChoice(id: "l\($0)", label: "line \($0)") }
        let mock = Mock(#"{"choices": ["l3", "l1", "l3"], "confidence": 0.6}"#)
        guard case .answered(let verdict) = try await LocalAIAsk.choose(question(lines, several: true), send: mock.send) else { Issue.record("no"); return }
        #expect(verdict.choices == ["l3", "l1"])
        // One made-up id beside offered ones makes the whole answer unreadable, as for a single choice.
        let partly = Mock(#"{"choices": ["l3", "l9", "l1"], "confidence": 0.6}"#)
        guard case .invalid = try await LocalAIAsk.choose(question(lines, several: true), send: partly.send) else { Issue.record("partly"); return }
        let made = Mock(#"{"choices": ["l9"]}"#)
        guard case .invalid = try await LocalAIAsk.choose(question(lines, several: true), send: made.send) else { Issue.record("read"); return }
    }

    @Test func nothingIsSentWithoutAModel() async throws {
        let unreachable: LocalAITransport = { _, _, _ in throw LocalPhotoPlaceJudge.JudgeError.unavailable }
        guard case .notSent = try await LocalAIAsk.choose(question([.init(id: "a", label: "a")]), send: unreachable) else { Issue.record("sent"); return }
        let lost: LocalAITransport = { _, _, _ in throw LocalPhotoPlaceJudge.JudgeError.answerLost }
        let answer = try await LocalAIAsk.choose(question([.init(id: "a", label: "a")]), send: lost)
        guard case .answerLost = answer else { Issue.record("lost"); return }
        #expect(LocalAIReading(answer, task: "t", photoIDs: [UUID()], input: question([]).inputSummary)?.status == .resultUnconfirmed)
        #expect(LocalAIReading(.notSent, task: "t", photoIDs: [UUID()], input: question([]).inputSummary) == nil)
    }

    @Test func candidatesMergeOnePlaceAndHideTheRanking() {
        let (choices, keys) = LocalAIChoice.candidates([
            .init(key: "9", names: ["Ardenvale Hall", "A. Hall"]),
            .init(key: "2", names: ["Harrow Obelisk"]),
            .init(key: "5", names: ["a. hall"]),
        ])
        #expect(choices.map(\.label) == ["Ardenvale Hall / A. Hall", "Harrow Obelisk"])
        #expect(keys["c1"] == ["9", "5"] && keys["c2"] == ["2"])
    }

    @Test func promptStaysBoundedAndShowsEveryChoiceItAccepts() throws {
        let many = (1...60).map { LocalAIChoice(id: "l\($0)", label: String(repeating: "x", count: 400)) }
        let target = UUID()
        let photos = try (0..<7).map { try moment($0 == 3 ? target : UUID(), 13 + Double($0) * 0.1, 30.00 + Double($0) * 0.001, -12.00) }
        let context = PhotoContext.build(photoID: target, workspace: workspace(photos), days: days, places: { _ in .init(settlement: "Ardenvale") })
        let question = LocalAIQuestion(task: "t", question: "Which sign\nline\r\nnames it?", choices: many, allowsSeveral: true,
            context: context, fields: .all, images: [Data([1]), Data([2])])
        let lines = question.prompt.split(separator: "\n", omittingEmptySubsequences: false)
        #expect(lines.count <= 60 && lines.allSatisfy { $0.count <= 600 })
        #expect(lines.first == "Which sign line names it?")
        #expect(question.choices.count == 40 && question.inputSummary.choices.count == 40)
        // Every id the answer may name is in the prompt, and the answer format closes it.
        for choice in question.choices { #expect(lines.contains { $0.hasPrefix("- \(choice.id): ") }) }
        #expect(lines.last?.hasPrefix("Answer with JSON only") == true)
        #expect(!question.prompt.contains("reliable"))
    }

    // MARK: Clock check by light

    func reading(_ id: UUID, _ light: String) -> LocalAIReading {
        let q = PhotoClockLight.question(image: Data([0]))
        let verdict = LocalAIVerdict(choice: light, choices: [light], confidence: 1, reason: "", model: "mock", raw: "", input: q.inputSummary, readAt: start)
        return LocalAIReading(.answered(verdict), task: PhotoClockLight.task, photoIDs: [id], input: q.inputSummary)!
    }

    @Test func aCameraWhoseLightDisagreesWithTheSunIsFlagged() throws {
        // Midnight UTC in Ardenvale is night; the photos show daylight: a clock left nine hours out.
        let off = try (0..<4).map { try moment(Double($0) * 0.5, 30.02, -12.00) }
        let fine = try (0..<4).map { try moment(13 + Double($0) * 0.5, 30.02, -12.00) }
        let ws = workspace(off + fine)
        let devices = Dictionary(uniqueKeysWithValues: off.map { ($0.id, "offCam") } + fine.map { ($0.id, "goodCam") })
        let contexts = PhotoContext.build(photoIDs: ws.photos.map(\.id), workspace: ws, days: days, devices: devices)
        let readings = off.map { reading($0.id, "daylight") } + fine.map { reading($0.id, "daylight") }
        let flags = PhotoClockLight.flags(contexts: contexts, photos: ws.photos, devices: devices, readings: readings)
        #expect(flags.map(\.camera) == ["offCam"])
        #expect(flags.first?.photoIDs == Set(off.map(\.id)))
        #expect(flags.first.map { $0.mismatched == 4 && $0.readable == 4 } == true)
        #expect(flags.first?.suggestedHours.map { abs($0) >= 5 } == true)   // dark until about 05 UTC: at least that far out
        #expect(flags.first?.line.hasPrefix("추정:") == true)

        // Too few readings, or "cannot tell": nothing.
        #expect(PhotoClockLight.flags(contexts: contexts, photos: ws.photos, devices: devices, readings: Array(readings.prefix(2))).isEmpty)
        #expect(PhotoClockLight.flags(contexts: contexts, photos: ws.photos, devices: devices,
            readings: off.map { reading($0.id, "cannot_tell") }).isEmpty)
        // The owner set that clock: the owner's answer stands.
        #expect(PhotoClockLight.flags(contexts: contexts, photos: ws.photos, devices: devices, readings: readings,
            ownerTimed: [off[0].id]).isEmpty)
    }

    @Test func clockCandidatesSpreadOverClearSunAndSkipIndoorAndRead() throws {
        let photos = try (0..<30).map { try moment(Double($0) * 0.25, 30.02, -12.00) }   // 00:00–07:15 UTC
        let ws = workspace(photos)
        let devices = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, "cam") })
        let contexts = PhotoContext.build(photoIDs: photos.map(\.id), workspace: ws, days: days)
        let scenes = [photos[0].id: "indoor"]
        let chosen = PhotoClockLight.candidates(contexts: contexts, photos: photos, devices: devices, scenes: scenes, read: [photos[29].id])
        #expect(chosen.count == 4)                       // five per camera, one already read
        #expect(!chosen.contains(photos[0].id))
        #expect(chosen.allSatisfy { abs(contexts[$0]!.time.sunElevation!) >= PhotoClockLight.clearElevation })
        #expect(PhotoClockLight.question(image: Data([0])).fields.isEmpty)   // the model sees no context
    }

    // MARK: Scene with context

    /// A place store that knows nothing at any point.
    var emptyStore: (GeoCoordinate) -> PhotoContext.PlaceLookup? { { _ in nil } }

    @Test func walkingSpeedOutsideFlightRulesOutTheCabin() throws {
        let target = UUID()
        let walk = [try moment(12.9, 30.0000, -12.0000), try moment(target, 13, 30.0008, -12.0000), try moment(13.1, 30.0016, -12.0000)]
        let walking = try #require(PhotoContext.build(photoID: target, workspace: workspace(walk), days: days, places: emptyStore))
        #expect(PhotoSceneContext.rulesOutCabin(walking))
        // Without a place store there is no airport test: nothing is ruled out.
        #expect(!PhotoSceneContext.rulesOutCabin(try #require(PhotoContext.build(photoID: target, workspace: workspace(walk), days: days))))
        // Inside an airport footprint the cabin stays a choice.
        let airport: (GeoCoordinate) -> PhotoContext.PlaceLookup? = { _ in .init(airport: "Ardenvale") }
        #expect(!PhotoSceneContext.rulesOutCabin(try #require(PhotoContext.build(photoID: target, workspace: workspace(walk), days: days, places: airport))))
        let question = PhotoSceneContext.question(context: walking, image: Data([0]))
        #expect(!question.choices.map(\.id).contains("aircraft_cabin_in_flight"))
        #expect(question.prompt.contains("km/h") && question.inputSummary.fields.contains("route"))

        // During a flight move, or with no movement known, the cabin stays a choice.
        let flying = try #require(PhotoContext.build(photoID: target, workspace: workspace(walk, flights: [(12, 14)]), days: days, places: emptyStore))
        #expect(!PhotoSceneContext.rulesOutCabin(flying))
        let alone = try #require(PhotoContext.build(photoID: target, workspace: workspace([walk[1]]), days: days, places: emptyStore))
        #expect(!PhotoSceneContext.rulesOutCabin(alone))
        #expect(PhotoSceneContext.question(context: alone, image: Data([0])).choices.map(\.id).contains("aircraft_cabin_in_flight"))

        let verdict = LocalAIVerdict(choice: "street", choices: ["street"], confidence: 0.8, reason: "", model: "mock", raw: "{}",
            input: question.inputSummary, readAt: start)
        let scene = PhotoSceneContext.reading(verdict)
        #expect(scene.setting == "street" && scene.inputSummary?.contains("앞뒤 이동 속도") == true)
    }

    @Test func aFixHeldThroughAFlightDoesNotRuleOutTheCabin() throws {
        // The phone kept the gate's fix: photos 10 and 20 minutes apart give one coordinate, 0 km/h,
        // and the landing is hours away. Standing still is not shown by a fix that never moved.
        let target = UUID()
        let held = [try moment(9.8, 30.0000, -12.0000), try moment(target, 10, 30.0000, -12.0000), try moment(10.15, 30.0000, -12.0000),
                    try moment(16, 55.30, -12.00)]
        let context = try #require(PhotoContext.build(photoID: target, workspace: workspace(held), days: days, places: emptyStore))
        #expect(context.route.before.map { $0.kmh == 0 } == true)
        #expect(!PhotoSceneContext.rulesOutCabin(context))
        #expect(PhotoSceneContext.question(context: context, image: Data([0])).choices.map(\.id).contains("aircraft_cabin_in_flight"))
    }

    // MARK: Held GPS fix

    @Test func aFixHeldWhileMovingIsFlaggedButAWalkBackIsNot() throws {
        // A bus at about 60 km/h: the camera repeats one position 1.5 km behind for three photos.
        let held = try (0..<3).map { try moment(10 + 1.5 / 60 + Double($0) * 3 / 3_600, 30.0135, -12.0000) }
        let photos = [try moment(10, 30.0000, -12.0000)] + held + [try moment(10 + 6 / 60.0, 29.9900, -12.0000)]
        let devices = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, "cam") })
        let flags = PhotoFixRepeat.flags(photos: photos, devices: devices)
        #expect(Set(flags.keys) == Set(held.map(\.id)))
        #expect(flags[held[0].id].map { $0.detourMeters > 2_000 } == true)

        // A walk to a place 1.2 km away and back over 40 minutes: not a held fix.
        let there = try (0..<3).map { try moment(10.3 + Double($0) * 3 / 3_600, 30.0108, -12.0000) }
        let walk = [try moment(10, 30.0000, -12.0000)] + there + [try moment(10.45, 30.0000, -12.0000)]
        #expect(PhotoFixRepeat.flags(photos: walk, devices: [:]).isEmpty)
        // Another camera's photos in between do not break one camera's run.
        let other = try moment(10 + 2 / 60.0, 30.0050, -12.0000)
        #expect(PhotoFixRepeat.flags(photos: photos + [other], devices: devices.merging([other.id: "other"]) { a, _ in a }).count == 3)
    }

    // MARK: Whose clock

    @Test func onlyTheOwnersClockCountsAsTheOwners() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for name in ["a", "b", "c", "d", "e"] { _ = try f.photo("\(name).jpg", camera: "Phone", wallTime: "2026:06:14 10:00:00") }
        let library = try LibrarySession.create(at: f.library, title: "Clocks")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let ids = try await library.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id)
        let reasons = ["Generated owner correction", LibrarySession.assumedZoneReason + " UTC+9의 시각으로 읽었습니다.",
                       LibrarySession.sharedPhotoTimeReason + " 같은 시각의 사진으로.", LibrarySession.placeholderTimeReason]
        var moments: [TripPhotoMoment] = []
        for (index, reason) in reasons.enumerated() {
            let revision = try #require(try await library.correctClock(photoIDs: [ids[index]], parameters: ClockParameters(offsetSeconds: 60), reason: reason).first)
            #expect(revision.isOwnerCorrection == (index == 0))
            moments.append(TripPhotoMoment(photoID: ids[index], time: at(Double(index)), coordinate: nil, locationBasis: .unknown,
                clockRevisionID: revision.id, locationRevisionID: nil))
        }
        moments.append(TripPhotoMoment(photoID: ids[4], time: at(5), coordinate: nil, locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil))
        #expect(try await library.ownerTimedPhotos(moments) == [ids[0]])
        // An estimate kept as parameters is the app's, whatever the reason says.
        let estimate = ClockRevision(id: UUID(), photoID: ids[4], parameters: ClockParameters(estimatedCaptureTime: start), createdAt: start,
            reason: "Generated", supersedesID: nil)
        #expect(estimate.parameters?.isEstimate == true && !estimate.isOwnerCorrection)
    }

    // MARK: Runs against a library, with a mock model

    /// A library of `count` imported synthetic photos (with thumbnails) and a trip of them walking
    /// through Ardenvale at about 5 km/h, one photo every 6 minutes from 13:00 UTC.
    func walkingLibrary(_ f: ArchiveFixture, count: Int = 4) async throws -> (LibrarySession, TripWorkspace, [UUID]) {
        for index in 0..<count { _ = try f.photo("p\(index).jpg", camera: "Phone", wallTime: "2026:06:14 1\(index):00:00") }
        let library = try LibrarySession.create(at: f.library, title: "Mock model")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let ids = try await library.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id)
        let moments = try ids.enumerated().map { try moment($1, 13 + Double($0) * 0.1, 30.0000 + Double($0) * 0.0045, -12.0000) }
        return (library, workspace(moments), ids)
    }

    /// Counts how often a run asked to go on, and what progress it reported.
    final class Gate: @unchecked Sendable {
        var opened = 0
        var progress: [(Int, Int)] = []
        @discardableResult func open() -> Int { opened += 1; return opened }
    }

    final class Asked: @unchecked Sendable {
        var questions: [LocalAIQuestion] = []
        let answer: (LocalAIQuestion) -> LocalAIAnswer<LocalAIVerdict>
        init(_ answer: @escaping (LocalAIQuestion) -> LocalAIAnswer<LocalAIVerdict>) { self.answer = answer }
        var ask: @Sendable (LocalAIQuestion) async -> LocalAIAnswer<LocalAIVerdict> { { [self] in questions.append($0); return answer($0) } }
    }
    func picks(_ id: String) -> (LocalAIQuestion) -> LocalAIAnswer<LocalAIVerdict> {
        { q in .answered(LocalAIVerdict(choice: id, choices: [id], confidence: 0.7, reason: "mock", model: "mock", raw: "{}", input: q.inputSummary, readAt: self.start)) }
    }

    @Test func aContradictedCabinSceneIsReplacedOnceAndNothingChangesWhenNothingIsSent() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f)
        try await library.recordPhotoScene(photoID: ids[1], setting: "aircraft_cabin_in_flight", model: "old")
        try await library.recordPhotoScene(photoID: ids[2], setting: "street", model: "old")
        #expect(try await library.cabinScenesRuledOut(workspace: ws, days: days, lookup: emptyStore) == [ids[1]])
        // No place store: nothing is asked or written.
        let none = Asked(picks("street"))
        #expect(try await library.rereadRuledOutScenes(workspace: ws, days: days, places: nil, ask: none.ask) == (0, 0))
        #expect(none.questions.isEmpty)
        // Switch off or no model: nothing is sent, and the scene and readings stay as they were.
        let off = Asked { _ in .notSent }
        #expect(try await library.rereadRuledOutScenes(workspace: ws, days: days, lookup: emptyStore, ask: off.ask) == (0, 0))
        #expect(try await library.photoScenes(ids: [ids[1]]) == [ids[1]: "aircraft_cabin_in_flight"])
        #expect(try await library.localAIReadings(task: PhotoSceneContext.task).isEmpty)
        // Answered: the new scene replaces the old one, with what was sent, and is kept as one reading.
        let on = Asked(picks("street"))
        #expect(try await library.rereadRuledOutScenes(workspace: ws, days: days, lookup: emptyStore, ask: on.ask) == (1, 0))
        #expect(on.questions.count == 1 && !on.questions[0].choices.map(\.id).contains("aircraft_cabin_in_flight"))
        #expect(on.questions[0].inputSummary.fields == ["time", "sun", "position", "places", "route", "neighbours"])
        #expect(on.questions[0].version == PhotoSceneContext.version && on.questions[0].prompt.contains("Photo "))
        #expect(try await library.photoScenes(ids: [ids[1], ids[2]]) == [ids[1]: "street", ids[2]: "street"])
        #expect(try await library.photoSceneRecords(ids: [ids[1]])[ids[1]]?.version == PhotoSceneContext.version)
        // Not asked again.
        let again = Asked(picks("indoor"))
        #expect(try await library.rereadRuledOutScenes(workspace: ws, days: days, lookup: emptyStore, ask: again.ask) == (0, 0))
        #expect(again.questions.isEmpty)
    }

    @Test func clockLightReadsAFewPerCameraOnceAndNothingWhenNothingIsSent() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 6)
        let off = Asked { _ in .notSent }
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 4, ask: off.ask) == 0)
        #expect(off.questions.count == 3)                                   // three unsent at the start, then it stops
        #expect(try await library.localAIReadings(task: PhotoClockLight.task).isEmpty)
        let on = Asked(picks("daylight"))
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 4, ask: on.ask) == 4)
        // Never the time or the sun the answer is checked against.
        #expect(on.questions.allSatisfy { $0.images.count == 1 && $0.fields.isDisjoint(with: [.time, .sun]) && $0.version == PhotoClockLight.version })
        #expect(on.questions.allSatisfy { !$0.prompt.contains("Sun at that time") && !$0.prompt.contains("Time: ") })
        let kept = try await library.localAIReadings(task: PhotoClockLight.task)
        #expect(kept.count == 4 && Set(kept.flatMap(\.photoIDs)).isSubset(of: Set(ids)))
        let again = Asked(picks("night"))
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 4, ask: again.ask) == 0)
        #expect(again.questions.isEmpty)
        // Daylight at 14:00 in Ardenvale fits the sun: no camera is flagged.
        #expect(try await library.clockLightFlags(workspace: ws, days: days).isEmpty)
    }

    @Test func aFlaggedCameraIsOneSuggestionTheOwnerCanTurnDownAndBringBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 6)
        // Night read at 14:00 in Ardenvale: the light disagrees with the clock on four photos of the one camera.
        let night = Asked(picks("night"))
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 4, ask: night.ask) == 4)
        let flagged = try await library.clockLightFlags(workspace: ws, days: days)
        #expect(flagged.count == 1 && flagged[0].mismatched == 4)
        // Shown once, on the first day with that camera's photos, at its first photo.
        let place = try #require(PhotoClockLight.place(of: flagged[0], photos: ws.photos, days: days))
        let firstTime = try #require(ws.photos.first { $0.id == ids[0] }?.time)
        #expect(place.photoID == ids[0] && place.day.contains(firstTime))
        // The owner says the clock is right: it is gone, and stays gone.
        let tripID = ws.revision.trip.id
        try await library.dismissClockDoubt(camera: flagged[0].camera, tripID: UUID())   // another trip's answer
        #expect(try await library.clockLightFlags(workspace: ws, days: days) == flagged)
        try await library.dismissClockDoubt(camera: flagged[0].camera, tripID: tripID)
        #expect(try await library.clockLightFlags(workspace: ws, days: days).isEmpty)
        // Both answers are kept; the latest one stands: undone, it is offered again.
        try await library.reopenClockDoubt(camera: flagged[0].camera, tripID: tripID)
        #expect(try await library.clockLightFlags(workspace: ws, days: days) == flagged)
    }

    @Test func readingsAreKeptOnePerTaskAndPhoto() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI readings")
        let id = UUID()
        try await library.recordLocalAIReading(reading(id, "night"))
        try await library.recordLocalAIReading(reading(id, "daylight"))
        let kept = try await library.localAIReadings(task: PhotoClockLight.task, photoIDs: [id])
        #expect(kept.count == 1 && kept.first?.verdict?.choice == "daylight")
        #expect(try await library.localAIReadings(task: "other").isEmpty)
    }

    @Test func answersToAnOlderQuestionStandUntilAskedAgainAFewAtATime() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 6)
        // Scenes read before questions had versions: all to be asked again, those that decide moves first, a few at a time.
        for (index, id) in ids.enumerated() { try await library.recordPhotoScene(photoID: id, setting: index == 3 ? "vehicle" : "street", model: "old") }
        #expect(try await library.staleScenePhotos(workspace: ws, limit: 3) == [ids[3], ids[0], ids[1]])
        // Asked under the current question, a photo is no longer among them.
        let scene = PhotoSceneContext.question(context: nil, image: Data([1]))
        guard case .answered(let indoor) = picks("indoor")(scene) else { Issue.record("no pick"); return }
        try await library.recordPhotoScene(photoID: ids[3], reading: PhotoSceneContext.reading(indoor))
        #expect(try await library.staleScenePhotos(workspace: ws, limit: 10) == [ids[0], ids[1], ids[2], ids[4], ids[5]])

        // A light reading of the first question still counts, and is asked again after the photos never read.
        let old = LocalAIInput(task: PhotoClockLight.task, fields: [], imageCount: 1, choices: [], promptSHA256: "")
        let verdict = LocalAIVerdict(choice: "daylight", choices: ["daylight"], confidence: 1, reason: "", model: "old", raw: "{}", input: old, readAt: start)
        try await library.recordLocalAIReading(try #require(LocalAIReading(.answered(verdict), task: PhotoClockLight.task, photoIDs: [ids[0]], input: old)))
        #expect(try await library.localAIReadings(task: PhotoClockLight.task).first?.version == 1)
        let on = Asked(picks("daylight"))
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 3, ask: on.ask) == 3)
        #expect(on.questions.count == 3 && on.questions.allSatisfy { $0.version == PhotoClockLight.version })
        let kept = try await library.localAIReadings(task: PhotoClockLight.task)
        #expect(kept.count == 3 && kept.allSatisfy { $0.version == PhotoClockLight.version } && kept.contains { $0.photoIDs == [ids[0]] })
    }

    @Test func theScenesOfPhotosThatDecideAMoveAreAskedAgainBeforeTheRest() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, plain, ids) = try await walkingLibrary(f, count: 8)
        for (index, id) in ids.enumerated() { try await library.recordPhotoScene(photoID: id, setting: index == 1 ? "vehicle" : "street", model: "old") }
        // A move faster than a walk between the sixth and seventh photo (1 km in six minutes).
        let source = UUID()
        func fix(_ photo: Int) throws -> TrackObservation {
            try TrackObservation(sourceID: source, segmentID: "s", timestamp: plain.photos[photo].time!,
                coordinate: GeoCoordinate(latitude: 30.0 + Double(photo) * 0.009, longitude: -12.00), accuracyMeters: 10, origin: .photoGPS, sourcePath: "synthetic")
        }
        let from = try fix(5), to = try fix(6)
        let move = MovementCandidate(id: UUID(), sourceID: source, start: from.timestamp, end: to.timestamp, pointIDs: [from.id, to.id],
            kind: .movement, minimumDistanceMeters: nil, modeAlternatives: [.unknown], method: "test")
        let analysis = TripAnalysis(id: UUID(), tripRevisionID: plain.revision.id, inputSignature: "", generatedAt: start, algorithm: "test",
            visits: [], movements: [move], photos: [], warnings: [], observationIDs: nil, providerIntervals: [])
        let ws = TripWorkspace(revision: plain.revision, analysis: analysis, isAnalysisStale: false, observations: [from, to], photos: plain.photos,
            photoNeighborIDs: [:], intervals: [], isHistorical: false)
        // Both ends of the move, then the old "vehicle" scene, then the rest by time: not time order alone.
        let first = try await library.staleScenePhotos(workspace: ws, limit: 8)
        #expect(first == [ids[5], ids[6], ids[1], ids[0], ids[2], ids[3], ids[4], ids[7]])
        // Those already tried in this run are left out, so a run always ends.
        #expect(try await library.staleScenePhotos(workspace: ws, limit: 8, excluding: Set(first.prefix(7))) == [first[7]])
        #expect(try await library.staleScenePhotos(workspace: ws, limit: 8, excluding: Set(first)).isEmpty)
    }

    @Test func anOlderAnswerAskedAgainStandsWhenTheNewAnswerIsLostOrUnreadable() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 6)
        // Light read under the first question, for every photo the check wants.
        let old = LocalAIInput(task: PhotoClockLight.task, fields: [], imageCount: 1, choices: [], promptSHA256: "")
        for id in ids {
            let verdict = LocalAIVerdict(choice: "night", choices: ["night"], confidence: 1, reason: "", model: "old", raw: "{}", input: old, readAt: start)
            try await library.recordLocalAIReading(try #require(LocalAIReading(.answered(verdict), task: PhotoClockLight.task, photoIDs: [id], input: old)))
        }
        // Asked again, and the answers are lost (the model was still loading).
        let lost = Asked { _ in .answerLost(model: "gemma4:12b") }
        #expect(try await library.readClockLight(workspace: ws, days: days, perCamera: 3, ask: lost.ask) > 0)
        let readings = try await library.localAIReadings(task: PhotoClockLight.task)
        let asked = Set(readings.filter { $0.status == .resultUnconfirmed }.flatMap(\.photoIDs))
        #expect(!asked.isEmpty)
        // Every old answer still counts, beside the lost ask...
        for id in asked {
            let mine = readings.filter { $0.photoIDs == [id] }
            #expect(mine.count == 2 && mine.contains { $0.status == .answered && $0.version == 1 && PhotoClockLight.light($0) == .night })
        }
        // ...and a photo asked under the current question is not asked again on its own.
        let again = Asked(picks("daylight"))
        _ = try await library.readClockLight(workspace: ws, days: days, perCamera: 3, ask: again.ask)
        #expect(again.questions.count == ids.count - asked.count)
        // An unreadable answer over an answer does not replace it either; an answer that comes does, and clears the attempt.
        let question = PhotoClockLight.question(image: Data([1]))
        let id = try #require(asked.first)
        try await library.recordLocalAIReading(try #require(LocalAIReading(.invalid(raw: "dark?", model: "m"), task: PhotoClockLight.task, photoIDs: [id],
            input: question.inputSummary)))
        #expect(try await library.localAIReadings(task: PhotoClockLight.task, photoIDs: [id]).contains { PhotoClockLight.light($0) == .night })
        guard case .answered(let day) = picks("daylight")(question) else { Issue.record("no pick"); return }
        try await library.recordLocalAIReading(try #require(LocalAIReading(.answered(day), task: PhotoClockLight.task, photoIDs: [id], input: question.inputSummary)))
        let now = try await library.localAIReadings(task: PhotoClockLight.task, photoIDs: [id])
        #expect(now.count == 1 && PhotoClockLight.light(now[0]) == .daylight)
    }

    @Test func theRunThatAsksStaleScenesAgainGoesInBatchesAndEndsWhereItShould() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 7)
        for id in ids { try await library.recordPhotoScene(photoID: id, setting: "street", model: "old") }
        let current = PhotoSceneContext.version
        // Answered: every stale scene is asked once, three at a time, and kept under the current question.
        let on = Asked(picks("indoor"))
        let gate = Gate()
        let run = try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, batch: 3, ask: on.ask, workspaceNow: { _ in ws },
            proceed: { gate.open() > 0 }, progress: { gate.progress.append(($0, $1)) })
        let gates = gate.opened, seen = gate.progress
        #expect(run.read == 7 && run.unanswered == 0 && run.skipped == 0 && run.end == .finished)
        #expect(on.questions.count == 7 && gates == 3 && seen.map(\.0) == [0, 3, 6] && seen.allSatisfy { $0.1 == 7 })
        #expect(try await library.photoSceneRecords(ids: Set(ids)).values.allSatisfy { $0.version == current && $0.setting == "indoor" })
        // Nothing is stale any more: nothing is asked.
        let none = Asked(picks("street"))
        #expect(try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, ask: none.ask, workspaceNow: { _ in ws }).end == .finished && none.questions.isEmpty)
    }

    @Test func theRunThatAsksStaleScenesAgainStopsOnProceedStallAndNoModel() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 8)
        for id in ids { try await library.recordPhotoScene(photoID: id, setting: "street", model: "old") }
        // `proceed` says stop after the first batch: only that batch was asked.
        let on = Asked(picks("indoor"))
        let gate = Gate()
        let stopped = try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, batch: 3, ask: on.ask, workspaceNow: { _ in ws }, proceed: { gate.open() == 1 })
        #expect(stopped.end == .stopped && stopped.read == 3 && on.questions.count == 3)
        // No model running: nothing is sent, nothing changes, the run ends at once.
        let off = Asked { _ in .notSent }
        let none = try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, batch: 3, ask: off.ask, workspaceNow: { _ in ws })
        #expect(none.end == .noModel && none.read == 0 && off.questions.count == 3)
        #expect(try await library.photoSceneRecords(ids: Set(ids)).values.filter { $0.version == PhotoSceneContext.version }.count == 3)
        // The model stops answering: three lost answers in a row end the run, the old scenes stand.
        let lost = Asked { _ in .answerLost(model: "gemma4:12b") }
        let stalled = try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, batch: 5, ask: lost.ask, workspaceNow: { _ in ws })
        #expect(stalled.end == .stalled && stalled.unanswered == 3 && lost.questions.count == 3)
        #expect(try await library.photoScenes(ids: Set(ids)).values.allSatisfy { $0 == "street" || $0 == "indoor" })
    }

    @Test func aPhotoWithoutAPreviewIsPassedOverAndDoesNotEndTheRun() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 6)
        for id in ids { try await library.recordPhotoScene(photoID: id, setting: "street", model: "old") }
        // The first batch has no previews at all; the photos after it are still asked.
        for id in ids.prefix(3) { try FileManager.default.removeItem(at: library.thumbnailURL(id)) }
        let on = Asked(picks("indoor"))
        let run = try await library.rereadStaleScenes(workspace: ws, days: days, places: nil, batch: 3, ask: on.ask, workspaceNow: { _ in ws })
        #expect(run.end == .finished && run.skipped == 3 && run.read == 3 && on.questions.count == 3)
    }

    @Test func aSceneWhoseRequestCameBackUnreadIsNotHeldAmongTheOnesToAskAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, ws, ids) = try await walkingLibrary(f, count: 3)
        for id in ids { try await library.recordPhotoScene(photoID: id, setting: "street", model: "old") }
        // A request once lost for the first photo: the reader never sends it on its own, so it is not offered.
        try await library.recordAIRequestOutcome(photoID: ids[0], feature: .sceneReading, status: .resultUnconfirmed, rawText: "", model: "old")
        #expect(try await library.staleScenePhotos(workspace: ws, limit: 1) == [ids[1]])
    }

    /// One real question through the shipped client to the Ollama model on this Mac, with a synthetic
    /// picture (a flat grey and a green band: no owner photo). Skipped where Ollama is not running or
    /// has not got the model. A lost or unreadable answer is the model's and is only printed; an answer
    /// naming a setting that was not offered, or one that was never sent, fails.
    @Test(.enabled(if: LocalAIContextTests.ollamaIsUp)) func oneRealQuestionGoesThroughTheShippedClient() async throws {
        let question = PhotoSceneContext.question(context: nil, image: try Self.syntheticJPEG())
        let answer = try await LocalAIAsk.choose(question)
        switch answer {
        case .answered(let verdict):
            #expect(verdict.input.task == PhotoSceneContext.task && verdict.input.version == PhotoSceneContext.version)
            #expect(verdict.choices.allSatisfy { id in PhotoSceneContext.settings.contains(id) })
            #expect(!verdict.model.isEmpty && !verdict.raw.isEmpty)
        case .answerLost(let model): print("real question: answer lost from \(model)")
        case .invalid(let raw, let model): print("real question: unreadable answer from \(model): \(raw.prefix(120))")
        case .notSent: Issue.record("nothing was sent although Ollama has the model")
        }
    }

    static let ollamaIsUp: Bool = {
        guard let url = URL(string: "http://127.0.0.1:11434/api/tags") else { return false }
        var request = URLRequest(url: url); request.timeoutInterval = 2
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var up = false
        URLSession.shared.dataTask(with: request) { data, response, _ in
            up = (response as? HTTPURLResponse)?.statusCode == 200 && String(decoding: data ?? Data(), as: UTF8.self).contains(LocalPhotoPlaceJudge.defaultModel)
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 3)
        return up
    }()

    static func syntheticJPEG() throws -> Data {
        let size = 256
        let context = try #require(CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.6, green: 0.65, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.2, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: size, height: size / 3))
        let image = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
