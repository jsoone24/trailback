import Foundation
import Testing
@testable import JourneyCore

/// Sign text → place suggestions, on synthetic photos and a synthetic place list. The recogniser and
/// the local model are closures here; nothing reads a real photo or calls Ollama.
struct SignPlaceTests {
    static func point(_ latitude: Double, _ longitude: Double) -> E7Point { E7Point(latitude: latitude, longitude: longitude) }
    static func area(_ latitude: Double = 0, _ longitude: Double = 0.005) throws -> SignPlaceArea {
        try #require(SignPlaceArea.around(TripTests.start.addingTimeInterval(1200),
            trusted: [(TripTests.start, try GeoCoordinate(latitude: 0, longitude: 0)),
                      (TripTests.start.addingTimeInterval(2400), try GeoCoordinate(latitude: 0, longitude: 0.01))],
            estimate: try GeoCoordinate(latitude: latitude, longitude: longitude)))
    }
    static let station = SignPlaceCandidate(key: 1, kind: .station, names: .init(name: "Ardenvale Nova"), point: point(0, 0.006), radiusMeters: 300)

    @Test func textComparesWithoutCaseAccentsOrScriptWidth() {
        #expect(SignPlaceText.normalized("ESTAÇÃO  Ardenvale-Nova!") == "estacao ardenvale nova")
        #expect(SignPlaceText.compact("ＡＲＤＥＮＶＡＬＥ") == "ardenvale")
        #expect(SignPlaceText.hashtags("Sunset #inValdora #VisitPortoVerdel") == ["valdora", "porto verdel"])
        #expect(SignPlaceText.isLodging("H O T E L") == false)
        #expect(SignPlaceText.isLodging("Grand Hotel Solmarin"))
        #expect(SignPlaceText.isLodging("솔마린 호텔"))
    }

    @Test func aNameInReachIsMatchedAndTheSameNameOutOfReachIsNot() throws {
        let area = try Self.area()
        let far = SignPlaceCandidate(key: 2, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(3, 3), radiusMeters: 300)
        let match = try #require(SignPlaceMatcher.match(phrases: ["ESTACAO ARDENVALE NOVA", "Saidas"], hashtags: [], candidates: [far, Self.station], area: area))
        #expect(match.key == 1 && match.kind == .station && match.name == "Ardenvale Nova")
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [far], area: area) == nil)
    }

    @Test func kindWordsShortNamesAndRoadSignTownsSayNothing() throws {
        let area = try Self.area()
        let generic = SignPlaceCandidate(key: 3, kind: .landmark, names: .init(name: "Museum"), point: Self.point(0, 0.004), radiusMeters: 100)
        let short = SignPlaceCandidate(key: 4, kind: .landmark, names: .init(name: "Alfa"), point: Self.point(0, 0.004), radiusMeters: 100)
        let town = SignPlaceCandidate(key: 5, kind: .settlement, names: .init(name: "Valdora"), point: Self.point(0, 0.007), radiusMeters: 2_000)
        #expect(SignPlaceMatcher.match(phrases: ["MUSEUM", "ALFA"], hashtags: [], candidates: [generic, short], area: area) == nil)
        // A town on a sign is often where the road goes, not where one is; a hashtag is where one is.
        #expect(SignPlaceMatcher.match(phrases: ["VALDORA 12 km"], hashtags: [], candidates: [town], area: area) == nil)
        #expect(SignPlaceMatcher.match(phrases: [], hashtags: SignPlaceText.hashtags("#inValdora"), candidates: [town], area: area)?.key == 5)
        // One word in a sentence or a brand line names nothing; alone, it must be near a trusted position.
        let one = SignPlaceCandidate(key: 9, kind: .station, names: .init(name: "Corvel"), point: Self.point(0, 0.004), radiusMeters: 300)
        #expect(SignPlaceMatcher.match(phrases: ["Corvel"], hashtags: [], candidates: [one], area: area)?.key == 9)
        #expect(SignPlaceMatcher.match(phrases: ["Fresh Corvel lamb stew"], hashtags: [], candidates: [one], area: area) == nil)
        let wide = try #require(SignPlaceArea.around(TripTests.start, trusted: [(TripTests.start.addingTimeInterval(-3 * 3600), try GeoCoordinate(latitude: 0, longitude: 0))], estimate: nil))
        let remote = SignPlaceCandidate(key: 10, kind: .station, names: .init(name: "Corvel"), point: Self.point(0, 0.2), radiusMeters: 300)
        let remoteTwo = SignPlaceCandidate(key: 11, kind: .station, names: .init(name: "Corvel Alto"), point: Self.point(0, 0.2), radiusMeters: 300)
        #expect(SignPlaceMatcher.match(phrases: ["Corvel"], hashtags: [], candidates: [remote], area: wide) == nil)
        #expect(SignPlaceMatcher.match(phrases: ["Corvel Alto"], hashtags: [], candidates: [remoteTwo], area: wide)?.key == 11)
    }

    @Test func twoDifferentPlacesOfOneNameAreLeftUnsaidUnlessOneIsMuchNearer() throws {
        let twin = SignPlaceCandidate(key: 6, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0, 0.0), radiusMeters: 300)
        let even = SignPlaceCandidate(key: 7, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0, 0.01), radiusMeters: 300)
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [twin, even], area: try Self.area()) == nil)
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [twin, Self.station], area: try Self.area(0, 0.0059))?.key == 1)
    }

    @Test func theModelOnlyPicksLinesThatAreInTheText() async throws {
        let lines = ["Bem vindo", "SOLMARINPRAIA", "HOTEL SOLMARIN", "check in 14h", "SOLMARINPRAIA"]
        let question = LocalSignPhrasePicker.question(lines: lines)
        // The lines are the choices, each once; the photo is not sent.
        #expect(question.choices.map(\.label) == ["Bem vindo", "SOLMARINPRAIA", "HOTEL SOLMARIN", "check in 14h"] && question.images.isEmpty && question.allowsSeveral)
        func ask(_ answer: String) async throws -> LocalAIAnswer<LocalAIVerdict> {
            try await LocalAIAsk.choose(question, send: { _, _, _ in (Data(answer.utf8), "test-model") })
        }
        let answer = #"{"choices":["2",3],"confidence":0.8,"reason":"hotel sign"}"#
        guard case .answered(let verdict) = try await ask(answer) else { Issue.record("no answer"); return }
        let pick = LocalSignPhrasePicker.pick(verdict, question: question)
        #expect(pick.phrases == [.init(text: "SOLMARINPRAIA", kind: "other"), .init(text: "HOTEL SOLMARIN", kind: "hotel")]
            && pick.confidence == 0.8 && pick.answer == answer && pick.model == "test-model")
        // Any id the model made up, beside offered ones or alone: unreadable, as is text that is no answer.
        guard case .invalid = try await ask(#"{"choices":["2",3,9],"confidence":0.8}"#) else { Issue.record("partly made up"); return }
        guard case .invalid = try await ask(#"{"choices":["Hotel Ventorâl"]}"#) else { Issue.record("made up"); return }
        guard case .invalid = try await ask(#"{"choices":[2.5]}"#) else { Issue.record("not a whole number"); return }
        guard case .invalid = try await ask("not json") else { Issue.record("not json"); return }
        // A long name the recogniser ran together is still found in the model's pick, not in the raw text.
        let hotel = SignPlaceCandidate(key: 8, kind: .landmark, names: .init(name: "Solmarin Praia"), point: Self.point(0, 0.005), radiusMeters: 100)
        #expect(SignPlaceMatcher.match(phrases: SignPlaceMatcher.phrases(lines.map { ($0, 1.0) }), hashtags: [], candidates: [hotel], area: try Self.area()) == nil)
        #expect(SignPlaceMatcher.match(phrases: ["SOLMARINPRAIA"], hashtags: [], candidates: [hotel], area: try Self.area(), fuzzy: true)?.key == 8)
    }

    /// A stand-in model's pick of the lines with these labels.
    static func picking(_ labels: [String], in question: LocalAIQuestion) -> LocalAIAnswer<LocalAIVerdict> {
        let ids = question.choices.filter { labels.contains($0.label) }.map(\.id)
        return .answered(LocalAIVerdict(choice: ids.first, choices: ids, confidence: 0.7, reason: "", model: "test-model", raw: "{}",
            input: question.inputSummary, readAt: Date()))
    }

    typealias Shot = (name: String, time: String, coordinate: (Double, Double)?)
    /// Two located photos 40 minutes apart (off the null island) with three photos without GPS between them.
    static let around: [Shot] = [("A.jpg", "10:00:00", (0.5, 0.5)), ("S.jpg", "10:20:00", nil), ("T.jpg", "10:25:00", nil),
                                 ("P.jpg", "10:30:00", nil), ("B.jpg", "10:40:00", (0.5, 0.51))]
    func library(_ fixture: ArchiveFixture, _ shots: [Shot] = Self.around) async throws -> (LibrarySession, UUID, [String: UUID]) {
        let helper = PhotoGPSEvidenceTests()
        for shot in shots { _ = try helper.photo(fixture, shot.name, time: "2026:06:14 " + shot.time, coordinate: shot.coordinate) }
        let session = try LibrarySession.create(at: fixture.library, title: "Signs")
        _ = try await session.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let trip = try await session.saveTrip(title: "Signs", start: TripTests.start, end: TripTests.start.addingTimeInterval(86_400),
            timeZoneID: "UTC", photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        return (session, trip.trip.id, Dictionary(uniqueKeysWithValues: photos.map { ($0.filename, $0.id) }))
    }
    static let welcome: @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])? = { _, _ in
        ("test-ocr", [.init(text: "Welcome to nowhere", confidence: 1)])
    }

    @Test func aSignIsOfferedNotAppliedAndTheOwnersAnswerIsKept() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, tripID, ids) = try await library(fixture)
        let texts: [UUID: [String]] = [ids["S.jpg"]!: ["ESTACAO ARDENVALE NOVA"], ids["T.jpg"]!: ["11:02", "5G 81", "Ardenvale Nova"],
                                       ids["P.jpg"]!: ["SOLMARINPRAIA", "HOTEL"]]
        let hotel = SignPlaceCandidate(key: 8, kind: .landmark, names: .init(name: "Solmarin Praia"), point: Self.point(0.5, 0.507), radiusMeters: 120)
        let station = SignPlaceCandidate(key: 1, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0.5, 0.506), radiusMeters: 300)
        let asked = SignCounter()
        let ocr: @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])? = { id, _ in
            ("test-ocr", (texts[id] ?? []).map { .init(text: $0, confidence: 1) })
        }
        let candidates: @Sendable (E7Box) throws -> [SignPlaceCandidate] = { _ in [station, hotel] }
        // Without the local model (not running, or switched off) the plain text still matches by itself.
        let first = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: nil, candidates: candidates)
        #expect(first.read == 3 && first.suggested == 1 && first.modelCalls == 0)
        let questions = Questions()
        let pick: LocalAIAsker = { question in
            asked.add(); questions.add(question)
            return Self.picking(["SOLMARINPRAIA"], in: question)
        }
        let second = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: pick, candidates: candidates)
        // Only the hotel photo asks: the station matched by itself, and the screen's text is not a sign.
        #expect(second.read == 0 && second.modelCalls == 1 && asked.value == 1)
        // Asked with where the photos around it put it, not with a position of its own.
        let prompt = try #require(questions.all.first).prompt
        #expect(prompt.contains("Position held for this photo (estimated from the photos around it)") && prompt.contains("Movement before it"))
        let suggestions = try await session.signPlaceSuggestions(tripID: tripID)
        #expect(Set(suggestions.keys) == [ids["S.jpg"]!, ids["P.jpg"]!])
        let sign = try #require(suggestions[ids["S.jpg"]!])
        #expect(sign.label == "간판 글자로 추정: Ardenvale Nova" && sign.reading.matchedBy == "text" && sign.reading.ocrEngine == "test-ocr")
        let stay = try #require(suggestions[ids["P.jpg"]!])
        #expect(stay.reading.matchedBy == "model" && stay.reading.pick?.model == "test-model" && stay.reading.lodging)
        // What the model was sent is kept beside its answer.
        #expect(stay.reading.modelInput?.hasSuffix("v\(LocalSignPhrasePicker.promptVersion)") == true && stay.reading.modelLines == ["SOLMARINPRAIA", "HOTEL"])
        #expect(stay.block == [ids["S.jpg"]!, ids["T.jpg"]!, ids["P.jpg"]!])
        // Nothing moved on its own.
        let before = try await session.tripWorkspace(tripID: tripID)
        #expect(before.photos.allSatisfy { $0.locationBasis != .humanAnchor })
        // The owner takes one and dismisses the other; both answers stay, the suggestions go.
        try await session.acceptSignPlace(sign)
        try await session.dismissSignPlace(stay)
        let after = try await session.tripWorkspace(tripID: tripID)
        let placed = try #require(after.photos.first { $0.id == ids["S.jpg"]! })
        #expect(placed.locationBasis == .humanAnchor && placed.manualAnchor?.placeName == "Ardenvale Nova")
        #expect(placed.coordinate.map { GeoMath.distance($0, try! GeoCoordinate(latitude: 0.5, longitude: 0.506)) < 1 } == true)
        #expect(try await session.signPlaceSuggestions(tripID: tripID).isEmpty)
        #expect(try await session.signPlaceDecisions().map(\.decision) == [.accepted, .dismissed])
        // A third run reads and asks nothing again.
        let third = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: pick, candidates: candidates)
        #expect(third.read == 0 && third.modelCalls == 0 && asked.value == 1)
        // ⌘Z of the dismissal offers the suggestion again; the place it would write names every photo of the block.
        try await session.reopenSignPlace(stay)
        let reopened = try await session.signPlaceSuggestions(tripID: tripID)
        #expect(Set(reopened.keys) == [ids["P.jpg"]!])
        let settings = try await session.signPlaceSettings(stay, photoIDs: stay.block)
        #expect(Set(settings.keys) == Set(stay.block) && settings.values.allSatisfy { $0.anchor?.placeName == stay.match.name && $0.anchor?.isEstimate == false })
    }

    @Test func aLostModelAnswerIsKeptAndNotAskedAgain() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, tripID, _) = try await library(fixture)
        let ocr = Self.welcome
        let asked = SignCounter()
        let lost: LocalAIAsker = { _ in asked.add(); return .answerLost(model: "test-model") }
        _ = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: lost, candidates: { _ in [] })
        #expect(asked.value == 3)
        #expect(try await session.signPlaceReadings().values.allSatisfy { $0.modelOutcome == "결과 미확인" })
        _ = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: lost, candidates: { _ in [] })
        #expect(asked.value == 3)
        // Not running: nothing is kept as asked, and after three misses the rest is left for later.
        let fixture2 = try ArchiveFixture(); defer { fixture2.clean() }
        let (other, otherTrip, _) = try await library(fixture2)
        let missing = SignCounter()
        let notSent: LocalAIAsker = { _ in missing.add(); return .notSent }
        let run = try await other.readSignPlaces(tripID: otherTrip, ocr: ocr, pick: notSent, candidates: { _ in [] })
        #expect(run.modelCalls == 0 && missing.value == 3)
        #expect(try await other.signPlaceReadings().values.allSatisfy { $0.pick == nil && $0.modelOutcome == nil })
    }

    @Test func aDepartureBoardAndAPlaceAwayFromWhereTheTravellerStayedSayNothing() throws {
        #expect(SignPlaceText.isTimetable("CC65 15:17 Ardenvale Nord") && !SignPlaceText.isTimetable("Ardenvale Nova 2"))
        #expect(SignPlaceMatcher.match(phrases: SignPlaceMatcher.phrases([("IC 15:17 Ardenvale Nova", 1)]), hashtags: [],
            candidates: [Self.station], area: try Self.area()) == nil)
        // At one spot ten minutes before and fifteen after: the photo was taken within a walk of it.
        let start = TripTests.start, spot = try GeoCoordinate(latitude: 0, longitude: 0)
        let stayed = try #require(SignPlaceArea.around(start.addingTimeInterval(600), trusted: [(start, spot), (start.addingTimeInterval(1500), spot)], estimate: nil))
        let away = SignPlaceCandidate(key: 12, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0, 0.025), radiusMeters: 300)
        let near = SignPlaceCandidate(key: 13, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0, 0.01), radiusMeters: 300)
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [away], area: stayed) == nil)
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [near], area: stayed)?.key == 13)
        // Passing through (the two neighbours far apart), the same place stays in reach.
        let passing = try #require(SignPlaceArea.around(start.addingTimeInterval(600),
            trusted: [(start, spot), (start.addingTimeInterval(1500), try GeoCoordinate(latitude: 0, longitude: 0.03))], estimate: nil))
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [away], area: passing)?.key == 12)
    }

    @Test func photosNoPlaceCanBeFoundForDoNotHoldBackTheRest() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        // Four photos without GPS more than twelve hours from any located one, then one between two located ones.
        let shots: [Shot] = [("E1.jpg", "00:10:00", nil), ("E2.jpg", "00:11:00", nil), ("E3.jpg", "00:12:00", nil), ("E4.jpg", "00:13:00", nil),
                             ("A.jpg", "13:00:00", (0.5, 0.5)), ("S.jpg", "13:20:00", nil), ("B.jpg", "13:40:00", (0.5, 0.51))]
        let (session, tripID, ids) = try await library(fixture, shots)
        // Read without the model first, as with local AI off: the four early ones only.
        let first = try await session.readSignPlaces(tripID: tripID, ocr: Self.welcome, pick: nil, candidates: { _ in [] }, batch: 4)
        #expect(first.read == 4 && first.remaining)
        let asked = SignCounter()
        let pick: LocalAIAsker = { question in asked.add(); return Self.picking([], in: question) }
        // With the model, a small batch still goes past them: they have no area to ask about.
        let second = try await session.readSignPlaces(tripID: tripID, ocr: Self.welcome, pick: pick, candidates: { _ in [] }, batch: 2)
        #expect(second.read == 1 && second.modelCalls == 1 && !second.remaining && asked.value == 1)
        let readings = try await session.signPlaceReadings()
        #expect(readings.count == 5 && readings[ids["S.jpg"]!]?.pick != nil)
        #expect(readings.filter { $0.key != ids["S.jpg"]! }.values.allSatisfy { $0.pick == nil && $0.modelOutcome == nil })
    }

    @Test func aStalledModelIsAskedNoMoreAcrossBatches() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let shots: [Shot] = [("A.jpg", "10:00:00", (0.5, 0.5))] + (1...6).map { ("S\($0).jpg", "10:0\($0):00", nil) } + [("B.jpg", "10:40:00", (0.5, 0.51))]
        let (session, tripID, _) = try await library(fixture, shots)
        let asked = SignCounter()
        let lost: LocalAIAsker = { _ in asked.add(); return .answerLost(model: "test-model") }
        let plan = try await session.signPlacePlan(tripID: tripID)
        var previous: SignPlaceRun?, runs = 0
        repeat {
            previous = try await session.readSignPlaces(plan: plan, ocr: Self.welcome, pick: lost, candidates: { _ in [] }, batch: 1, after: previous)
            runs += 1
        } while previous?.continues == true && runs < 20
        #expect(asked.value == LibrarySession.lostAnswerLimit && previous?.stalled == true && previous?.remaining == false)
        // Every photo's text is still read; those not asked stay askable for a later run.
        let readings = try await session.signPlaceReadings()
        #expect(readings.count == 6 && readings.values.filter { $0.modelOutcome == "결과 미확인" }.count == LibrarySession.lostAnswerLimit)
    }

    @Test func anEstimateTheOwnerConfirmedIsNotAskedAboutNorTakenIntoABlock() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (session, tripID, ids) = try await library(fixture)
        try await session.choosePhotoPlacement(tripID: tripID, photoID: ids["S.jpg"]!, choice: .confirmed)
        let texts: [UUID: [String]] = [ids["S.jpg"]!: ["ESTACAO ARDENVALE NOVA"], ids["T.jpg"]!: ["Welcome"], ids["P.jpg"]!: ["SOLMARIN PRAIA HOTEL"]]
        let ocr: @Sendable (UUID, Data) async -> (engine: String, lines: [SignPlaceReading.Line])? = { id, _ in
            ("test-ocr", (texts[id] ?? []).map { .init(text: $0, confidence: 1) })
        }
        let hotel = SignPlaceCandidate(key: 8, kind: .landmark, names: .init(name: "Solmarin Praia"), point: Self.point(0.5, 0.507), radiusMeters: 120)
        let station = SignPlaceCandidate(key: 1, kind: .station, names: .init(name: "Ardenvale Nova"), point: Self.point(0.5, 0.506), radiusMeters: 300)
        let run = try await session.readSignPlaces(tripID: tripID, ocr: ocr, pick: nil, candidates: { _ in [station, hotel] })
        #expect(run.read == 2)
        #expect(try await session.signPlaceReadings()[ids["S.jpg"]!] == nil)
        let suggestions = try await session.signPlaceSuggestions(tripID: tripID)
        let stay = try #require(suggestions[ids["P.jpg"]!])
        #expect(Set(suggestions.keys) == [ids["P.jpg"]!] && stay.reading.lodging && stay.block == [ids["T.jpg"]!, ids["P.jpg"]!])
    }

    @Test func aBlockStaysWithinTwoHoursOfTheSign() {
        let start = TripTests.start
        let photos = (0..<10).map { TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(Double($0) * 25 * 60), coordinate: nil,
            locationBasis: .unknown, clockRevisionID: nil, locationRevisionID: nil) }
        let block = LibrarySession.signPlaceBlock(around: photos[5].id, ordered: photos, untrusted: Set(photos.map(\.id)))
        #expect(block == photos[1...9].filter { abs($0.time!.timeIntervalSince(photos[5].time!)) <= 7200 }.map(\.id))
    }

    @Test func screenCapturesAreNotRead() throws {
        func record(_ path: String, camera: String?, width: Int, height: Int) throws -> PhotoRecord {
            let json = """
            {"id":"\(UUID())","sourceID":"\(UUID())","relativePath":"\(path)","fingerprint":{"modified":0,"bytes":1},
             "metadata":{"width":\(width),"height":\(height),"orientation":1\(camera.map { ",\"camera\":\"\($0)\"" } ?? "")}}
            """
            return try JSONDecoder().decode(PhotoRecord.self, from: Data(json.utf8))
        }
        #expect(SignPlaceReading.isScreenCapture(try record("IMG_1.PNG", camera: nil, width: 1170, height: 2532)))
        #expect(SignPlaceReading.isScreenCapture(try record("a.jpg", camera: nil, width: 1170, height: 2532)))
        #expect(!SignPlaceReading.isScreenCapture(try record("b.jpg", camera: nil, width: 4032, height: 3024)))
        #expect(!SignPlaceReading.isScreenCapture(try record("c.png", camera: "Phone", width: 1170, height: 2532)))
    }
}

final class SignCounter: @unchecked Sendable {
    private let lock = NSLock(); private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}

extension SignPlaceTests {
    /// The place a sign names reads in the reader's language, else by its own name: a Korean reader is
    /// never given the English name of a place with no Korean one, and an English reader its English one.
    @Test func aSignsPlaceIsNamedInTheReadersLanguageElseByItsOwnName() throws {
        let place = SignPlaceCandidate(key: 12, kind: .station, names: .init(name: "Ardenvale Nova", en: "Ardenvale New"), point: Self.point(0, 0.006), radiusMeters: 300)
        let korean = SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [place], area: try Self.area(),
                                            languages: AppLanguage.placeNameLanguages(english: false))
        #expect(korean?.name == "Ardenvale Nova")
        let english = SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [place], area: try Self.area(),
                                             languages: AppLanguage.placeNameLanguages(english: true))
        #expect(english?.name == "Ardenvale New")
        let named = SignPlaceCandidate(key: 13, kind: .station, names: .init(name: "Ardenvale Nova", ko: "아르덴발레 노바"), point: Self.point(0, 0.006), radiusMeters: 300)
        #expect(SignPlaceMatcher.match(phrases: ["Ardenvale Nova"], hashtags: [], candidates: [named], area: try Self.area(),
                                       languages: AppLanguage.placeNameLanguages(english: false))?.name == "아르덴발레 노바")
    }
}
