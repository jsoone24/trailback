#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

/// The local model's reading of a guessed landmark's photos, with the model mocked by a closure: no
/// Ollama, no owner photos. Positions are synthetic (`LandmarkVisitRecognizerTests`).
struct LandmarkVisitCheckTests {
    typealias T = LandmarkVisitRecognizerTests
    typealias R = LandmarkVisitRecognizer

    static func check(_ shows: LandmarkVisitCheck.Shows, _ confidence: Double?, status: LandmarkVisitCheck.Status = .answered,
                      key: Int64 = 1, photos: [UUID] = [UUID()], at time: Date = Date()) -> LandmarkVisitCheck {
        LandmarkVisitCheck(tripID: UUID(), landmarkKey: key, landmarkName: "기념탑", photoIDs: photos, status: status, shows: shows,
            confidence: confidence, model: "mock", input: "사진 미리보기 1장", answer: "{}", readAt: time)
    }

    @Test func onlyASureEnoughAnswerChangesAGuess() {
        #expect(Self.check(.yes, 0.9).verdict == true)
        #expect(Self.check(.yes, 0.4).verdict == nil)
        #expect(Self.check(.no, 0.8).verdict == false)
        #expect(Self.check(.no, 0.6).verdict == nil)
        #expect(Self.check(.unsure, 1).verdict == nil)
        // No confidence given, or no usable answer: nothing changes.
        #expect(Self.check(.no, nil).verdict == nil)
        #expect(Self.check(.no, 1, status: .invalidAnswer).verdict == nil)
        #expect(Self.check(.yes, 1, status: .resultUnconfirmed).verdict == nil)
    }

    @Test func aReadingCoversTheStayWhoseMostPhotosItWasSent() {
        let photos = (0..<3).map { _ in UUID() }
        let reading = Self.check(.no, 0.9, photos: photos)
        #expect(reading.covers(photos + [UUID()]))
        #expect(reading.covers([photos[0], photos[1]]))
        #expect(!reading.covers([photos[0], UUID()]))
        // The latest reading of the same landmark wins; another landmark's is not used.
        let later = Self.check(.yes, 0.9, photos: photos, at: Date().addingTimeInterval(60))
        #expect(LandmarkVisitCheck.reading(of: 1, members: photos, in: [reading, later])?.shows == .yes)
        #expect(LandmarkVisitCheck.reading(of: 2, members: photos, in: [reading, later]) == nil)
        // The same trip, landmark and photos make the same record, whatever order they were sent in.
        #expect(LandmarkVisitCheck.id(tripID: reading.tripID, landmarkKey: 1, photoIDs: photos)
            == LandmarkVisitCheck.id(tripID: reading.tripID, landmarkKey: 1, photoIDs: photos.reversed()))
    }

    @Test func theQuestionNamesTheLandmarkAndItsKindAndTheAnswerIsReadStrictly() async throws {
        let question = LandmarkCheckQuestion.question(names: OfflineNames(name: "Wat Test", ko: "시험 사원", en: "Test Temple"),
                                                      placeClass: .placeOfWorship, photos: [Data([1]), Data([2])])
        let text = question.prompt
        #expect(text.contains("\"Wat Test\" / \"Test Temple\" / \"시험 사원\"") && text.contains("a place of worship"))
        #expect(text.contains("These 2 photos") && text.contains("Images 1 to 2 are the stay's photos."))
        #expect(question.choices.map(\.id) == ["yes", "no", "unsure"] && question.version == LandmarkVisitCheck.promptVersion)
        // Without context nothing computed is sent: the question is about the images alone.
        #expect(!text.contains("What the app computed") && question.inputSummary.summary.contains("2장"))
        func asked(_ answer: String) async throws -> LocalAIAnswer<LocalAIVerdict> {
            try await LocalAIAsk.choose(question, send: { _, _, _ in (Data(answer.utf8), "mock") })
        }
        guard case .answered(let no) = try await asked(#"{"choice": "No", "confidence": 1.4, "reason": "a shop"}"#) else { Issue.record("no"); return }
        #expect(LandmarkCheckQuestion.shows(no) == .no && no.confidence == 1 && no.model == "mock" && no.raw.contains("No"))
        guard case .answered(let none) = try await asked(#"{"choice": "none", "confidence": 0.5}"#) else { Issue.record("none"); return }
        #expect(LandmarkCheckQuestion.shows(none) == .unsure)
        guard case .invalid = try await asked(#"{"choice": "maybe"}"#) else { Issue.record("maybe"); return }
        guard case .invalid = try await asked("yes") else { Issue.record("text"); return }
    }

    @Test func aShownGuessReadAsSomewhereElseIsKeptButDemotedAndGivesItsPhotosToAnother() {
        let tower = T.landmark(1, "탑", .tower, rank: 70, at: 0, 0, half: 15)
        let photos = [T.photo(0, 0, 0), T.photo(5, 2, 1), T.photo(10, -2, 2), T.photo(15, 1, -1), T.photo(20, 0, 2)]
        let shown = T.visits([tower], photos)
        #expect(shown.count == 1 && shown[0].evidence.vision == nil)
        // A sure no keeps the visit and its score; it is only marked.
        let no = T.visits([tower], photos) { _, _ in false }
        #expect(no.count == 1 && no[0].evidence.vision == false && no[0].score == shown[0].score)
        // A yes raises it.
        let yes = T.visits([tower], photos) { _, _ in true }
        #expect(yes.count == 1 && yes[0].evidence.vision == true && yes[0].score == shown[0].score + 10)
        // Every member is passed, so a reading can be matched to the stay whatever photos were sent.
        let asked = AskedMembers()
        _ = T.visits([tower], photos) { _, members in asked.set(members); return nil }
        #expect(Set(asked.value) == Set(T.ids(photos)))

        // Positions mostly inside a park outweigh a no: its corners can look like anywhere.
        let park = T.landmark(3, "공원", .park, rank: 70, at: 0, 0, half: 60)
        let walk = T.visits([park], photos) { _, _ in false }
        #expect(walk.count == 1 && walk[0].evidence.vision == nil)

        // Two equal neighbours for the same photos: the first takes them, unless the model read them as somewhere else.
        let south = T.landmark(1, "남쪽 동상", .monument, rank: 100, at: -40, 0, half: 10)
        let north = T.landmark(2, "북쪽 동상", .monument, rank: 100, at: 40, 0, half: 10)
        let between = (0..<8).map { T.photo(Double($0) * 3, 0, 0, error: 40) }
        #expect(T.visits([south, north], between).map(\.key) == [1])
        let swapped = T.visits([south, north], between) { candidate, _ in candidate.key == 1 ? false : nil }
        #expect(swapped.map(\.key) == [2])
        #expect(swapped.first?.alternatives.map(\.key) == [1])
        // A clearly better-placed guess keeps its photos after a no: the other is more than 8 points behind.
        let lesser = T.landmark(2, "북쪽 기념비", .memorial, rank: 30, at: 40, 0, half: 10)
        let alone = T.visits([south, lesser], between)
        let kept = T.visits([south, lesser], between) { candidate, _ in candidate.key == 1 ? false : nil }
        #expect(alone.map(\.key) == [1] && (alone.first.map { $0.score - Double($0.alternatives.first?.score ?? 0) } ?? 0) > 8)
        #expect(kept.map(\.key) == [1] && kept.first?.evidence.vision == false)
    }

    @Test func aShownStayMostlyInsideAWalkInPlaceIsNotAsked() {
        // Its positions outweigh a no and a yes changes nothing that shows: the model is not asked.
        let park = T.landmark(3, "공원", .park, rank: 70, at: 0, 0, half: 60)
        let photos = [T.photo(0, 0, 0), T.photo(5, 2, 1), T.photo(10, -2, 2), T.photo(15, 1, -1), T.photo(20, 0, 2)]
        let asked = AskedMembers()
        let shown = T.visits([park], photos) { _, members in asked.set(members); return true }
        #expect(shown.count == 1 && shown[0].evidence.vision == nil && asked.value.isEmpty)
    }

    @Test func aDemotedGuessIsKeptToAnswerAndTheOwnersAnswerWins() {
        let photos = (0..<4).map { _ in UUID() }
        func visit(vision: Bool?, confirmed: Bool) -> RecallLandmarkVisit {
            RecallLandmarkVisit(landmarkKey: 1, names: OfflineNames(name: "기념탑"), placeClass: .monument, latitude: 10, longitude: 20,
                memberPhotoIDs: photos, start: T.time(0), end: T.time(20), score: 70,
                evidence: .init(dwellSeconds: 1200, photos: 4, insideFraction: 1, headingHits: 0, vision: vision),
                alternatives: [], isConfirmed: confirmed)
        }
        let demoted = visit(vision: false, confirmed: false)
        #expect(demoted.isDemoted && !demoted.isSeenInPhotos)
        let set = RecallLandmarkVisitSet(tripID: UUID(), analysisID: nil, storeBuildID: "", visits: [demoted])
        // Kept where the owner can answer it: it still names its photos.
        #expect(set.visits.count == 1 && set.contexts.count == 1)
        // 맞아요 wins over the model.
        let answer = LandmarkVisitAnswer(tripID: UUID(), visit: demoted, decision: .confirmed)
        let applied = LandmarkVisitAnswer.apply([answer], to: [demoted], photoTimes: [:])
        #expect(applied.count == 1 && applied[0].isConfirmed && !applied[0].isDemoted)
        #expect(RecallLandmarkVisitSet(tripID: UUID(), analysisID: nil, storeBuildID: "", visits: applied).contexts.count == 1)
        let raised = visit(vision: true, confirmed: false)
        #expect(raised.isSeenInPhotos && !raised.isDemoted && !raised.isConfirmed)
    }

    @Test func outdoorPhotosCloseToTheLandmarkAndMinutesApartAreSent() {
        let cathedral = T.landmark(1, "성당", .monument, rank: 70, at: 0, 0, half: 20)
        func moment(_ minutes: Double, _ north: Double) -> TripPhotoMoment {
            let point = T.point(north, 0)
            return TripPhotoMoment(photoID: UUID(), time: T.time(minutes), coordinate: try? GeoCoordinate(latitude: point.latitude, longitude: point.longitude),
                locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        // A monument is seen from around it: within 60 m of its point is as close as inside it.
        let inside = moment(0, 0), burst = moment(0.2, 75), car = moment(5, 0), far = moment(10, 300), near = moment(15, 100), indoor = moment(20, 5)
        let all = [inside, burst, car, far, near, indoor]
        let photos = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let scenes = [inside.id: "street", burst.id: "street", car.id: "vehicle", far.id: "street", near.id: "nature", indoor.id: "indoor"]
        let chosen = LibrarySession.representativePhotos(all.map(\.id), of: cathedral, photos: photos, scenes: scenes) { _ in nil }
        // The burst twelve seconds after the first is passed over; outdoors at 300 m beats a café beside it.
        #expect(chosen == [inside.id, near.id, far.id])
        // At most three; fewer photos send fewer.
        #expect(LibrarySession.representativePhotos([car.id], of: cathedral, photos: photos, scenes: scenes) { _ in nil } == [car.id])
    }

    @Test func previewsAreMeasuredSideBySideAsOneAtATime() throws {
        let cathedral = T.landmark(1, "성당", .monument, rank: 70, at: 0, 0, half: 20)
        // Twelve outdoor photos minutes apart at one place, each preview a checkerboard of its own cell size.
        let all = (0..<12).map { index in
            TripPhotoMoment(photoID: UUID(), time: T.time(Double(index) * 5), coordinate: try? GeoCoordinate(latitude: T.point(0, 0).latitude,
                longitude: T.point(0, 0).longitude), locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        func checkerboard(_ cell: Int) throws -> Data {
            let side = 64
            let pixels = (0..<(side * side)).map { i in UInt8(((i % side) / cell + (i / side) / cell).isMultiple(of: 2) ? 230 : 20) }
            let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.data!.copyMemory(from: pixels, byteCount: pixels.count)
            let image = try #require(context.makeImage()), data = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
            return data as Data
        }
        let previews = Dictionary(uniqueKeysWithValues: try all.enumerated().map { ($1.id, try checkerboard([1, 2, 3, 4, 6, 8, 12, 16, 24, 32, 5, 7][$0])) })
        #expect(previews.values.allSatisfy { LibrarySession.sharpness($0) != nil })
        let photos = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        let scenes = Dictionary(uniqueKeysWithValues: all.map { ($0.id, "street") })
        func chosen(_ width: Int) -> [UUID] {
            LibrarySession.representativePhotos(all.map(\.id), of: cathedral, photos: photos, scenes: scenes, width: width) { previews[$0] }
        }
        #expect(chosen(1).count == 3)
        #expect(chosen(4) == chosen(1))
    }
}

private final class AskedMembers: @unchecked Sendable {
    private let lock = NSLock()
    private var members: [UUID] = []
    func set(_ value: [UUID]) { lock.withLock { members = value } }
    var value: [UUID] { lock.withLock { members } }
}

/// The reading through a real library: asked once after the landmarks are found, kept with what was
/// asked and answered, applied at every later calculation, and never over the owner's answer.
struct LandmarkVisitCheckLibraryTests {
    final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var questions: [LocalAIQuestion] = []
        func add(_ question: LocalAIQuestion) { lock.withLock { questions.append(question) } }
        var all: [LocalAIQuestion] { lock.withLock { questions } }
    }

    /// A trip whose photos are taken at one monument (the fixture's one position) in `stays` stays of
    /// `photos` photos `minutes` apart, three hours between stays, and the landmarks found in it.
    struct Trip {
        let fixture: ArchiveFixture, folder: URL, library: LibrarySession, id: UUID, store: OfflinePlaceStore
        let found: RecallLandmarkVisitSet?
        func clean() { fixture.clean(); try? FileManager.default.removeItem(at: folder) }
    }
    static func trip(stays: Int, photos: Int = 5, minutes: Int = 3, tags: [String: String] = ["wikidata": "Q1", "wikipedia": "en:Test"]) async throws -> Trip {
        let fixture = try ArchiveFixture()
        for stay in 0..<stays {
            for index in 0..<photos {
                let minute = 15 + index * minutes
                _ = try fixture.photo("Visit\(stay)-\(index).jpg", wallTime: String(format: "2026:06:14 %02d:%02d:30", 9 + 3 * stay + minute / 60, minute % 60))
            }
        }
        let library = try LibrarySession.create(at: fixture.library, title: "Landmarks")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let all = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Landmarks", start: OfflinePlaceNameTests.start.addingTimeInterval(-86_400),
            end: OfflinePlaceNameTests.start.addingTimeInterval(86_400), timeZoneID: "UTC", photoIDs: all.map(\.id), evidenceSourceIDs: [])
        let spot = try #require(try await library.tripWorkspace(tripID: trip.trip.id).photos.first?.coordinate)
        let s = spot.latitude - 0.0002, w = spot.longitude - 0.0002, n = spot.latitude + 0.0002, e = spot.longitude + 0.0002
        let folder = try OfflinePlaceStoreTests.folder()
        let (store, _) = try OfflinePlaceStoreTests.build(places: [
            OfflinePlaceStoreTests.feature("way", 21, ["historic": "monument", "name": "Test Monument", "name:ko": "시험 기념탑"].merging(tags) { a, _ in a },
                rings: [[(s, w), (s, e), (n, e), (n, w), (s, w)]]),
        ], in: folder)
        let found = try await library.recognizeLandmarkVisits(tripID: trip.trip.id, places: store)
        return Trip(fixture: fixture, folder: folder, library: library, id: trip.trip.id, store: store, found: found)
    }

    @Test func aSureNoDemotesTheGuessOnceAndTheOwnersAnswerWins() async throws {
        let trip = try await Self.trip(stays: 1); defer { trip.clean() }
        let library = trip.library, tripID = trip.id
        let set = try #require(trip.found)
        let visit = try #require(set.visits.first)

        // Without a model running nothing is kept and nothing changes.
        let silent = try await library.checkLandmarkVisits(tripID: tripID, days: []) { _ in .notSent }
        #expect(silent.read == 0 && silent.unanswered == 0 && !silent.stalled)
        #expect(try await library.landmarkVisitChecks(tripID: tripID).isEmpty)
        #expect(try await library.recallLandmarkVisits(tripID: tripID)?.visits == set.visits)

        // The model is asked about the shown guess with up to three of its photos, and says no.
        let requests = try await library.landmarkVisitsToCheck(tripID: tripID, days: [])
        #expect(requests.count == 1 && requests[0].isShown && requests[0].candidate.key == visit.landmarkKey)
        #expect(requests[0].photoIDs.count == 3 && Set(requests[0].photoIDs).isSubset(of: Set(visit.memberPhotoIDs)))
        let calls = Calls()
        let result = try await library.checkLandmarkVisits(tripID: tripID, days: []) { question in
            calls.add(question)
            return Self.answer("no", 0.9, question, model: "mock-vision", raw: #"{"choice":"no","confidence":0.9}"#)
        }
        #expect(result.read == 1 && calls.all.count == 1 && calls.all[0].images.count == 3 && calls.all[0].question.contains("시험 기념탑"))
        // Each photo goes with what the app computed around it: its local time for the first, and when the others were taken from it.
        #expect(calls.all[0].prompt.contains("Sun at that time and place") && calls.all[0].prompt.contains("- Image 2: taken "))
        let checks = try await library.landmarkVisitChecks(tripID: tripID)
        // Kept with the model, its answer as written, its confidence, and the question as sent with its version.
        #expect(checks.count == 1 && checks[0].model == "mock-vision" && checks[0].confidence == 0.9 && checks[0].shows == .no
            && checks[0].answer.contains("no") && checks[0].input.contains("3장") && checks[0].photoIDs == requests[0].photoIDs)
        #expect(checks[0].prompt == LandmarkVisitCheck.promptVersion && checks[0].input.contains("v\(LandmarkVisitCheck.promptVersion)")
            && checks[0].input.contains(calls.all[0].prompt))
        // Kept, demoted, and still there to answer.
        let demoted = try #require(try await library.recallLandmarkVisits(tripID: tripID))
        #expect(demoted.visits.count == 1 && demoted.visits[0].isDemoted && demoted.contexts.count == 1)
        // Not asked again, and applied again at every calculation, with or without the store.
        _ = try await library.checkLandmarkVisits(tripID: tripID, days: []) { question in calls.add(question); return .notSent }
        #expect(calls.all.count == 1)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: trip.store)?.visits.first?.isDemoted == true)

        // 맞아요: the owner's answer wins, and nothing about those photos is asked any more.
        let confirmed = try #require(try await library.answerLandmarkVisit(tripID: tripID, visitID: demoted.visits[0].id, decision: .confirmed))
        #expect(confirmed.visits.first?.isConfirmed == true && confirmed.visits.first?.isDemoted == false && confirmed.contexts.count == 1)
        #expect(try await library.recognizeLandmarkVisits(tripID: tripID, places: nil)?.visits.first?.isConfirmed == true)
        #expect(try await library.landmarkVisitsToCheck(tripID: tripID, days: []).isEmpty)
    }

    @Test func anUnreadableAnswerIsKeptAsSuchAndNotSentAgain() async throws {
        let trip = try await Self.trip(stays: 1); defer { trip.clean() }
        let set = try #require(trip.found)
        let result = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { _ in .invalid(raw: "not json", model: "mock") }
        #expect(result.read == 0 && result.unanswered == 1 && !result.stalled)
        let kept = try await trip.library.landmarkVisitChecks(tripID: trip.id)
        #expect(kept.count == 1 && kept[0].status == .invalidAnswer && kept[0].answer == "not json" && kept[0].verdict == nil)
        // An unreadable answer changes nothing and is not sent again on its own.
        #expect(try await trip.library.recallLandmarkVisits(tripID: trip.id)?.visits == set.visits)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).isEmpty)
    }

    @Test func threeAnswersLostInARowStopTheRunAndAreKeptAsUnconfirmed() async throws {
        let trip = try await Self.trip(stays: 4); defer { trip.clean() }
        #expect(trip.found?.visits.count == 4)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).count == 4)
        let calls = Calls()
        let result = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { question in
            calls.add(question); return .answerLost(model: "mock")
        }
        #expect(result.stalled && result.read == 0 && result.unanswered == 3 && calls.all.count == 3)
        let kept = try await trip.library.landmarkVisitChecks(tripID: trip.id)
        #expect(kept.count == 3 && kept.allSatisfy { $0.status == .resultUnconfirmed && $0.verdict == nil })
        // The fourth was never sent: it is asked another time; the three lost ones are not sent again on their own.
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).count == 1)
    }

    @Test func threeRequestsNotSentInARowStopTheRun() async throws {
        let trip = try await Self.trip(stays: 5); defer { trip.clean() }
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).count == 5)
        // The model answers once, then stops taking requests (Ollama quit, or 사진 장면 읽기 was turned off).
        let calls = Calls()
        let result = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { question in
            calls.add(question)
            return calls.all.count == 1 ? Self.answer("yes", 1, question) : .notSent
        }
        #expect(result.read == 1 && result.unanswered == 0 && !result.stalled && calls.all.count == 4)
        // Requests never sent are kept for another time.
        #expect(try await trip.library.landmarkVisitChecks(tripID: trip.id).count == 1)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).count == 4)
    }

    @Test func theStaysToCheckAreTheSameWithOneWorkerAndWithEight() async throws {
        let trip = try await Self.trip(stays: 5); defer { trip.clean() }
        await trip.library.useRoutingWorkers(1)
        let first = try #require(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).first)
        // One stay read under the previous question (stale, asked again) and one read now (not asked).
        try await trip.library.recordLandmarkVisitCheck(.init(tripID: trip.id, landmarkKey: first.candidate.key, landmarkName: "시험 기념탑",
            photoIDs: first.photoIDs, status: .answered, shows: .no, confidence: 1, model: "mock", input: "", answer: "",
            prompt: LandmarkVisitCheck.promptVersion - 1))
        let plain = try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: [])
        #expect(plain.count == 5)
        await trip.library.useRoutingWorkers(8)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []) == plain)
        await trip.library.useRoutingWorkers(1)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []) == plain)
    }

    @Test func aYesShowsAStayJustShortOfShowing() async throws {
        // Three photos over eight minutes at a monument with no encyclopedia article: just short of showing.
        let trip = try await Self.trip(stays: 1, photos: 3, minutes: 4, tags: [:]); defer { trip.clean() }
        #expect(trip.found?.visits.isEmpty == true)
        let requests = try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: [])
        #expect(requests.count == 1 && requests.first?.isShown == false)
        // A no leaves it hidden.
        _ = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { Self.answer("no", 1, $0) }
        #expect(try await trip.library.recallLandmarkVisits(tripID: trip.id)?.visits.isEmpty != false)
        // A yes (asked again, as a newer reading) shows it as a guess the model saw.
        let id = try #require(requests.first).photoIDs
        try await trip.library.recordLandmarkVisitCheck(.init(tripID: trip.id, landmarkKey: requests[0].candidate.key, landmarkName: "시험 기념탑",
            photoIDs: id, status: .answered, shows: .yes, confidence: 1, model: "mock", input: "", answer: "", readAt: Date().addingTimeInterval(60)))
        let shown = try #require(try await trip.library.recognizeLandmarkVisits(tripID: trip.id, places: nil))
        #expect(shown.visits.count == 1 && shown.visits[0].isSeenInPhotos && !shown.visits[0].isConfirmed && shown.contexts.count == 1)
    }

    @Test func aReadingOfAnEarlierQuestionCountsUntilTheStayIsAskedAgainAndATooOldOneIsNotUsed() async throws {
        let trip = try await Self.trip(stays: 1); defer { trip.clean() }
        let set = try #require(trip.found)
        let request = try #require(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).first)
        func keep(_ shows: LandmarkVisitCheck.Shows, version: Int) async throws {
            try await trip.library.recordLandmarkVisitCheck(.init(tripID: trip.id, landmarkKey: request.candidate.key, landmarkName: "시험 기념탑",
                photoIDs: request.photoIDs, status: .answered, shows: shows, confidence: 1, model: "mock", input: "", answer: "", prompt: version))
        }
        // Older than the oldest still used: as if never read.
        try await keep(.no, version: LandmarkVisitCheck.oldestUsedVersion - 1)
        #expect(try await trip.library.recognizeLandmarkVisits(tripID: trip.id, places: nil)?.visits == set.visits)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).count == 1)
        // The previous question: its no stands (the guess is demoted), and the stay is still asked again.
        try await keep(.no, version: LandmarkVisitCheck.promptVersion - 1)
        #expect(try await trip.library.recognizeLandmarkVisits(tripID: trip.id, places: nil)?.visits.first?.isDemoted == true)
        let calls = Calls()
        let again = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { calls.add($0); return Self.answer("yes", 0.9, $0) }
        #expect(again.read == 1 && calls.all.count == 1)
        // Asked now, the new answer is the one that counts, and the stay is not asked again.
        #expect(try await trip.library.recallLandmarkVisits(tripID: trip.id)?.visits.first?.isDemoted == false)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).isEmpty)
    }

    @Test func anEarlierAnswerStandsWhenAskingAgainLosesTheAnswer() async throws {
        let trip = try await Self.trip(stays: 1); defer { trip.clean() }
        let request = try #require(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).first)
        try await trip.library.recordLandmarkVisitCheck(.init(tripID: trip.id, landmarkKey: request.candidate.key, landmarkName: "시험 기념탑",
            photoIDs: request.photoIDs, status: .answered, shows: .no, confidence: 1, model: "mock", input: "", answer: "",
            prompt: LandmarkVisitCheck.promptVersion - 1))
        #expect(try await trip.library.recognizeLandmarkVisits(tripID: trip.id, places: nil)?.visits.first?.isDemoted == true)
        // Asked again under the current question; the answer is lost.
        let lost = try await trip.library.checkLandmarkVisits(tripID: trip.id, days: []) { _ in .answerLost(model: "mock") }
        #expect(lost.unanswered == 1)
        // The earlier no still demotes the guess, and the stay is not asked again on its own.
        let checks = try await trip.library.landmarkVisitChecks(tripID: trip.id)
        #expect(LandmarkVisitCheck.reading(of: request.candidate.key, members: request.photoIDs, in: checks)?.verdict == false)
        #expect(try await trip.library.recognizeLandmarkVisits(tripID: trip.id, places: nil)?.visits.first?.isDemoted == true)
        #expect(try await trip.library.landmarkVisitsToCheck(tripID: trip.id, days: []).isEmpty)
    }

    static func answer(_ choice: String, _ confidence: Double, _ question: LocalAIQuestion, model: String = "mock", raw: String = "{}") -> LocalAIAnswer<LocalAIVerdict> {
        .answered(LocalAIVerdict(choice: choice, choices: [choice], confidence: confidence, reason: "", model: model, raw: raw,
            input: question.inputSummary, readAt: Date()))
    }
}
