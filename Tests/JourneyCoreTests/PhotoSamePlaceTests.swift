import Foundation
import Testing
@testable import JourneyCore

struct PhotoSamePlaceTests {
    /// A unit feature at `angle` in a plane of a 16-dimensional space: two of them lie 2·sin(Δ/2) apart.
    func feature(_ angle: Double, plane: Int = 0) -> [Float] {
        var v = [Float](repeating: 0, count: 16)
        v[plane * 2] = Float(cos(angle)); v[plane * 2 + 1] = Float(sin(angle))
        return v
    }
    /// The angle whose chord from 0 is `distance`.
    func angle(_ distance: Double) -> Double { 2 * asin(distance / 2) }
    func photo(_ distance: Double, hash: UInt64? = nil, id: UUID = UUID()) -> PhotoSamePlace.Photo {
        .init(id: id, vector: feature(angle(distance)), hash: hash)
    }
    let origin = PhotoSamePlace.Photo(id: UUID(), vector: [1] + [Float](repeating: 0, count: 15))

    @Test func theFeatureSettlesClearPairsAndLeavesTheBandBetweenOpen() throws {
        let close = PhotoSamePlace.samePlace(origin, photo(0.2))
        #expect(close.answer == .same && close.isClearlySame && close.evidence.source == .featurePrint)
        #expect(abs(try #require(close.evidence.distance) - 0.2) < 0.001)
        let far = PhotoSamePlace.samePlace(origin, photo(1.2))
        #expect(far.answer == .different && far.isClearlyDifferent)
        let open = PhotoSamePlace.samePlace(origin, photo(0.55))
        #expect(open.answer == .unsure && !open.isClearlySame && !open.isClearlyDifferent)
        // The closer, the surer.
        #expect(PhotoSamePlace.samePlace(origin, photo(0.05)).confidence > close.confidence)
        // Without a feature on one side nothing is known.
        let unknown = PhotoSamePlace.samePlace(origin, .init(id: UUID(), vector: nil))
        #expect(unknown.answer == .unsure && unknown.confidence == 0 && unknown.evidence.source == .none)
    }

    @Test func theSamePictureIsTheSamePlaceByItsPixelHash() {
        let a = PhotoSamePlace.Photo(id: UUID(), vector: feature(0), hash: 0xF0F0_1234_ABCD_0001)
        let b = photo(0.55, hash: 0xF0F0_1234_ABCD_0003)
        let verdict = PhotoSamePlace.samePlace(a, b)
        #expect(verdict.answer == .same && verdict.evidence.source == .pixelHash)
        // A hash that agrees while the feature says another place is a coincidence.
        #expect(PhotoSamePlace.samePlace(a, photo(1.2, hash: 0xF0F0_1234_ABCD_0003)).answer == .different)
    }

    @Test func theModelOnlyBreaksATieTheFeatureLeft() {
        let open = photo(0.55), far = photo(1.2), near = photo(0.2)
        func reading(_ other: PhotoSamePlace.Photo, _ answer: PhotoSamePlace.Answer, _ confidence: Double) -> [String: PhotoSamePlace.Reading] {
            [PhotoSamePlace.pairKey(origin.id, other.id): .init(photoIDs: [origin.id, other.id], answer: answer, confidence: confidence, model: "gemma4:12b")]
        }
        let settled = PhotoSamePlace.samePlace(origin, open, readings: reading(open, .same, 0.95))
        #expect(settled.answer == .same && settled.evidence.source == .localModel("gemma4:12b"))
        // Never surer than the model's ceiling, which is never enough to act on; an unsure or weak answer settles nothing.
        #expect(settled.confidence == PhotoSamePlace.Reading.maximumConfidence && !settled.isClearlySame)
        #expect(PhotoSamePlace.samePlace(origin, open, readings: reading(open, .same, 0.5)).answer == .unsure)
        #expect(PhotoSamePlace.samePlace(origin, open, readings: reading(open, .unsure, 0.9)).answer == .unsure)
        #expect(PhotoSamePlace.samePlace(origin, open, readings: reading(open, .different, 0.8)).answer == .different)
        // A clear feature verdict is never overturned.
        #expect(PhotoSamePlace.samePlace(origin, far, readings: reading(far, .same, 0.99)).answer == .different)
        #expect(PhotoSamePlace.samePlace(origin, near, readings: reading(near, .different, 0.99)).answer == .same)
    }

    @Test func aBlockKnowsWhichPhotosShowItsPlace() throws {
        // A hotel lobby: four photos alike; a stray like two of them; one like only one; one of a street.
        let lobby = (0..<4).map { PhotoSamePlace.Photo(id: UUID(), vector: feature(Double($0) * 0.1)) }
        let stray = PhotoSamePlace.Photo(id: UUID(), vector: feature(0.05))
        // Halfway between the thresholds from the first lobby photo, farther from the others.
        let t = PhotoSamePlace.Thresholds.standard
        let lonely = PhotoSamePlace.Photo(id: UUID(), vector: feature(-angle((t.same + t.different) / 2)))
        let street = PhotoSamePlace.Photo(id: UUID(), vector: feature(0, plane: 3))
        let block = lobby + [stray, lonely, street]
        let anchored = PhotoSamePlace.blockConsensus(block, anchors: Set(lobby.map(\.id)))
        #expect(anchored.majority == lobby.map(\.id))
        #expect(anchored.verdicts[stray.id]?.isClearlySame == true)
        #expect(Set(try #require(anchored.verdicts[stray.id]).evidence.witnessIDs).isSuperset(of: [lobby[0].id, lobby[1].id]))
        #expect(anchored.verdicts[lonely.id]?.answer == .unsure)
        #expect(anchored.verdicts[street.id]?.answer == .different)
        // No lobby photo clearly matches the lonely one: no model answer could place it, so nothing is asked.
        #expect(anchored.borderline.isEmpty)
        // Without anchors the majority is the largest group of photos alike.
        let found = PhotoSamePlace.blockConsensus(block)
        #expect(Set(found.majority) == Set(lobby.map(\.id) + [stray.id]))
        #expect(found.verdicts[street.id]?.answer == .different)
        // A model answer alone never places it.
        let key = PhotoSamePlace.pairKey(lonely.id, lobby[0].id)
        let asked = PhotoSamePlace.blockConsensus(block, anchors: Set(lobby.map(\.id)),
            readings: [key: .init(photoIDs: [lonely.id, lobby[0].id], answer: .same, confidence: 1, model: "m")])
        #expect(asked.verdicts[lonely.id]?.isClearlySame == false)
    }

    @Test func theModelIsOnlyEverASecondWitness() throws {
        // Four photos at the place; the stray clearly matches one by feature, comes half close to a
        // second and is unlike the other two.
        let at = [0.0, 0.5, 1.3, 1.8].map { PhotoSamePlace.Photo(id: UUID(), vector: feature($0)) }
        let stray = PhotoSamePlace.Photo(id: UUID(), vector: feature(-0.3))
        let anchors = Set(at.map(\.id))
        let open = PhotoSamePlace.blockConsensus(at + [stray], anchors: anchors)
        #expect(open.verdicts[stray.id]?.answer == .unsure && open.borderline[stray.id] == at[1].id)
        func reading(_ other: UUID, _ answer: PhotoSamePlace.Answer) -> [String: PhotoSamePlace.Reading] {
            [PhotoSamePlace.pairKey(stray.id, other): .init(photoIDs: [stray.id, other], answer: answer, confidence: 1, model: "gemma4:12b")]
        }
        // The model's yes about the half-close photo is the second witness.
        let tipped = try #require(PhotoSamePlace.blockConsensus(at + [stray], anchors: anchors, readings: reading(at[1].id, .same)).verdicts[stray.id])
        #expect(tipped.isClearlySame && tipped.evidence.source == .localModel("gemma4:12b"))
        #expect(Set(tipped.evidence.witnessIDs) == [at[0].id, at[1].id])
        // A no, or a yes about a pair the feature already settled, places nothing.
        #expect(PhotoSamePlace.blockConsensus(at + [stray], anchors: anchors, readings: reading(at[1].id, .different)).verdicts[stray.id]?.isClearlySame == false)
        #expect(PhotoSamePlace.blockConsensus(at + [stray], anchors: anchors, readings: reading(at[2].id, .same)).verdicts[stray.id]?.isClearlySame == false)
        // Against more photos clearly unlike it than witnesses, a yes does not count, and is not asked for.
        let unlike = (0..<3).map { PhotoSamePlace.Photo(id: UUID(), vector: feature(Double($0) * 0.1, plane: 4)) }
        let crowded = Set(at.map(\.id) + unlike.map(\.id))
        let outvoted = PhotoSamePlace.blockConsensus(at + unlike + [stray], anchors: crowded, readings: reading(at[1].id, .same))
        #expect(outvoted.verdicts[stray.id]?.isClearlySame == false)
        #expect(PhotoSamePlace.blockConsensus(at + unlike + [stray], anchors: crowded).borderline.isEmpty)
    }

    @Test func onlyStraysTheContentClearlyPlacesAreConfirmed() {
        let lobby = (0..<3).map { PhotoSamePlace.Photo(id: UUID(), vector: feature(Double($0) * 0.1)) }
        let inside = PhotoSamePlace.Photo(id: UUID(), vector: feature(0.08))
        let outside = PhotoSamePlace.Photo(id: UUID(), vector: feature(0, plane: 2))
        let noFeature = PhotoSamePlace.Photo(id: UUID(), vector: nil)
        let confirmed = PhotoSamePlace.confirmedStrays(lobby + [inside, outside, noFeature], strays: [inside.id, outside.id, noFeature.id])
        #expect(Set(confirmed.keys) == [inside.id])
        #expect(PhotoSamePlace.confirmedStrays(lobby, strays: []).isEmpty)
        // Nothing to compare with: no block photo is at the place.
        #expect(PhotoSamePlace.confirmedStrays([inside, outside], strays: [inside.id, outside.id]).isEmpty)
    }

    @Test func theModelsAnswerIsReadStrictly() async throws {
        let question = LocalSamePlaceJudge.question(Data([1]), Data([2]))
        #expect(question.choices.map(\.id) == ["same", "different", "unsure"] && question.images.count == 2)
        #expect(question.prompt.contains("Image 1 and image 2 are two of the traveller's photos.") && !question.prompt.contains("What the app computed"))
        func read(_ text: String) async throws -> LocalSamePlaceJudge.Answer? {
            guard case .answered(let verdict) = try await LocalAIAsk.choose(question, send: { _, _, _ in (Data(text.utf8), "m") }) else { return nil }
            return LocalSamePlaceJudge.answer(verdict)
        }
        // The shared object is asked for before the choice.
        #expect(question.prompt.contains(#"{"object": one specific object that appears in both images"#))
        let yes = try await read(#"{"object":"the same sign","choice":"same","confidence":0.82,"reason":"r"}"#)
        #expect(yes?.same == .same && yes?.confidence == 0.82 && yes?.model == "m")
        #expect(try await read(#"{"choice":"different","confidence":4}"#)?.confidence == 1)
        // A same that names nothing both photos show is not taken as one, whatever the reason says.
        #expect(try await read(#"{"object":"none","choice":"same","confidence":1,"reason":"the same lamp"}"#)?.same == .unsure)
        #expect(try await read(#"{"choice":"same","confidence":1,"reason":"the same lamp"}"#)?.same == .unsure)
        #expect(try await read(#"{"choice":"unsure"}"#)?.same == .unsure)
        #expect(try await read(#"{"choice":"none"}"#)?.same == .unsure)
        #expect(try await read(#"{"choice":"maybe"}"#) == nil)
        #expect(try await read("yes") == nil)
    }

    @Test func aPairGoesWithoutContextUnlessFieldsAreNamedAndNeverWithWhereItIs() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let here = try GeoCoordinate(latitude: 10.00, longitude: 20.00), there = try GeoCoordinate(latitude: 10.01, longitude: 20.01)
        func context(at time: Date, _ coordinate: GeoCoordinate) -> PhotoContext {
            PhotoContext(photoID: UUID(), time: .init(utc: time, zoneID: "Europe/Paris", localText: "Fri 10:00", dayNumber: 1, sun: .daylight,
                    sunElevation: 30, zoneConfidence: .single),
                position: .init(source: .gps, coordinate: coordinate, accuracyMeters: nil, lookup: .init(settlement: "Ardenvale"), placesChecked: true),
                route: .init(before: nil, after: nil, inFlightWindow: false), before: [], after: [])
        }
        let a = context(at: start, here), b = context(at: start.addingTimeInterval(600), there)
        // As asked now: nothing computed goes with the pair (when they were taken made the model call lookalikes the same place).
        #expect(!LocalSamePlaceJudge.question(Data([1]), Data([2]), contexts: (a, b)).prompt.contains("What the app computed"))
        let timed = LocalSamePlaceJudge.question(Data([1]), Data([2]), contexts: (a, b), fields: [.time, .sun], companionFields: [.time, .sun])
        #expect(timed.prompt.contains("- Image 2: taken 10 min after image 1") && timed.prompt.contains("Sun at that time and place"))
        // The positions are what the answer is set against: no distance, and no place.
        #expect(!timed.prompt.contains(" from image 1") && !timed.prompt.contains("Position held"))
    }
}

struct RecallPhotoStaysLookalikeTests {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ north: Double, _ east: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: 10 + north / 111_320, longitude: 20 + east / (111_320 * cos(10 * .pi / 180)))
    }
    private func sample(_ minute: Double, _ north: Double, _ east: Double) -> RecallPhotoStays.Sample {
        .init(id: UUID(), time: base.addingTimeInterval(minute * 60), coordinate: at(north, east), accuracyMeters: 15, reader: "phone")
    }

    @Test func anIndoorJumpThatShowsTheSamePlaceDoesNotSplitTheStay() {
        // A restaurant: photos within 30 m, then three in a row recorded 220 m off, then back.
        let before = (0..<5).map { sample(Double($0) * 2, Double($0 % 3) * 10, 0) }
        let jump = (0..<3).map { sample(10 + Double($0), 220 + Double($0) * 5, 30) }
        let after = (0..<4).map { sample(14 + Double($0) * 2, 0, Double($0) * 8) }
        let all = before + jump + after
        #expect(RecallPhotoStays.stays(all).count == 2)
        let jumped = Set(jump.map(\.id))
        var asked: [[UUID]] = []
        let stays = RecallPhotoStays.stays(all, looksLikeStay: { id, stay in asked.append(stay); return jumped.contains(id) })
        #expect(stays.count == 1 && stays[0].photoIDs == all.map(\.id))
        #expect(Set(stays[0].snapped.keys) == jumped)
        // The photos compared with are the stay's own at its centre.
        #expect(asked.allSatisfy { Set($0).isSubset(of: Set(before.map(\.id))) && !$0.isEmpty })
        // Content that does not match leaves the split as it was.
        #expect(RecallPhotoStays.stays(all, looksLikeStay: { _, _ in false }).count == 2)
    }

    @Test func aDepartureIsNeverHeldBackByLookalikePhotos() {
        // Leaving and not coming back: a lookalike street is a new place, however alike it looks.
        let stay = (0..<5).map { sample(Double($0) * 2, 0, Double($0) * 10) }
        let away = (0..<5).map { sample(10 + Double($0) * 2, 250, Double($0) * 5) }
        #expect(RecallPhotoStays.stays(stay + away, looksLikeStay: { _, _ in true }).count == 2)
        // Farther than a lone photo may be off: never the stay's noise, however alike.
        let far = (0..<2).map { sample(10 + Double($0), 400, Double($0) * 5) }, back = (0..<4).map { sample(13 + Double($0) * 2, 0, 0) }
        #expect(RecallPhotoStays.stays(stay + far + back, looksLikeStay: { _, _ in true }).count == 2)
        // A run longer than a phone's jump.
        let long = (0..<10).map { sample(10 + Double($0) * 0.5, 250, Double($0) * 3) }, later = (0..<4).map { sample(16 + Double($0) * 2, 0, 0) }
        #expect(RecallPhotoStays.stays(stay + long + later, looksLikeStay: { _, _ in true }).count == 2)
    }

    @Test func theOwnersBlockWinsOverWhatTheModelThinksIsTheSamePlace() throws {
        // A stay with three photos recorded 220 m off in its middle, which the model says show the same
        // place: the owner made them a block of their own, so the block stays one and the stay is cut.
        let before = (0..<5).map { sample(Double($0) * 2, Double($0 % 3) * 10, 0) }
        let jump = (0..<3).map { sample(10 + Double($0), 220 + Double($0) * 5, 30) }
        let after = (0..<4).map { sample(14 + Double($0) * 2, 0, Double($0) * 8) }
        let all = before + jump + after
        #expect(RecallPhotoStays.stays(all, looksLikeStay: { _, _ in true }).count == 1)
        let cell = UUID()
        let stays = RecallPhotoStays.stays(all, ownerRuns: [(cell, jump.map(\.id))], looksLikeStay: { _, _ in true })
        let block = try #require(stays.first { $0.ownerCellID == cell })
        #expect(block.photoIDs == jump.map(\.id))
        #expect(stays.filter { $0.ownerCellID == nil }.allSatisfy { Set($0.photoIDs).isDisjoint(with: jump.map(\.id)) })
        #expect(stays.count >= 2)
    }

    @Test func aWalkOutAndBackAlongALandmarkStaysAWalk() throws {
        // Photos of one bridge along a promenade: out to 600 m and back within ten-minute gaps. Every
        // photo shows the bridge, yet the camera moved: the walk is not pulled into the stay.
        let stay = (0..<5).map { sample(Double($0) * 2, 0, Double($0) * 10) }
        let walk = [100.0, 250, 400, 600, 400, 250, 100].enumerated().map { sample(10 + Double($0.offset) * 2, 0, $0.element) }
        let back = (0..<4).map { sample(26 + Double($0) * 2, 0, 0) }
        let stays = RecallPhotoStays.stays(stay + walk + back, looksLikeStay: { _, _ in true })
        let first = try #require(stays.first { $0.photoIDs.contains(stay[0].id) })
        #expect(stays.count >= 2 && Set(first.photoIDs).isDisjoint(with: walk.dropFirst().map(\.id)))
    }

    @Test func theLibraryJudgesByPhotoAndLeavesTheOwnersPlacesAlone() {
        func observation(_ photo: UUID, _ minute: Double, _ north: Double, _ east: Double, origin: TrackObservation.Origin = .photoGPS) -> TrackObservation {
            let kind = origin == .humanPhotoPlace ? "humanPlace" : "embeddedGPS"
            return TrackObservation(sourceID: UUID(), segmentID: "phone", timestamp: base.addingTimeInterval(minute * 60), coordinate: at(north, east),
                accuracyMeters: 15, origin: origin, sourcePath: "photos/\(photo.uuidString)/\(kind)")
        }
        let photos = (0..<9).map { _ in UUID() }
        var observations: [TrackObservation] = (0..<4).map { (i: Int) -> TrackObservation in observation(photos[i], Double(i) * 2, 0, Double(i) * 10) }
        observations += (4..<6).map { (i: Int) -> TrackObservation in observation(photos[i], 8 + Double(i - 4), 250, Double(i - 4) * 5) }
        observations += (6..<9).map { (i: Int) -> TrackObservation in observation(photos[i], 11 + Double(i - 6) * 2, 0, 0) }
        var judged: [UUID] = []
        let stays = LibrarySession.recallPhotoStays(observations: observations, cells: [], trustedPhotoIDs: [],
            looksLikeStay: { photo, stay in judged.append(photo); return stay.allSatisfy { photos.prefix(4).contains($0) } })
        #expect(stays.count == 1 && stays[0].photoIDs.count == 9)
        #expect(judged == [photos[4], photos[5]])
        // A photo the owner placed is never in a stay, whatever it shows.
        let pinned = LibrarySession.recallPhotoStays(observations: observations, cells: [], trustedPhotoIDs: [photos[4], photos[5]],
            looksLikeStay: { _, _ in true })
        #expect(pinned.count == 1 && pinned[0].photoIDs.count == 7)
    }
}

/// The whole path on a synthetic library: kept features keep a stay whole across a jump of the
/// recorded position, and the local model (a closure here) adds the second witness the feature left open.
struct SamePlaceLibraryTests {
    // 2026-06-14 00:00 +09:00.
    let tripStart = Date(timeIntervalSince1970: 1_781_362_800)
    func feature(_ angle: Double) -> [Float] {
        var v = [Float](repeating: 0, count: 16); v[0] = Float(cos(angle)); v[1] = Float(sin(angle)); return v
    }
    let same = LocalAIAnswer<LocalSamePlaceJudge.Answer>.answered(.init(same: .same, confidence: 0.9, model: "gemma4:12b",
        raw: #"{"object":"the same lamp","same":"yes","confidence":0.9}"#))

    /// Four photos at a hotel, two recorded about 230 m east, four back at the hotel; the trip analysed.
    func hotel(_ f: ArchiveFixture) async throws -> (LibrarySession, UUID, [UUID], TripWorkspace) {
        let plan: [(String, Double)] = [("10:00", 151.2), ("10:02", 151.2), ("10:04", 151.2001), ("10:06", 151.2), ("10:08", 151.2025),
            ("10:09", 151.2026), ("10:11", 151.2), ("10:13", 151.2001), ("10:15", 151.2), ("10:17", 151.2)]
        for (n, (time, longitude)) in plan.enumerated() { _ = try f.photo("p\(n).jpg", wallTime: "2026:06:14 \(time):00", longitudeEast: longitude) }
        let session = try LibrarySession.create(at: f.library, title: "Same place")
        // As with 사진 장면 읽기 on: the photos' content may keep a stay whole.
        await session.usePhotoContent { true }
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id)
        let trip = try await session.saveTrip(title: "Hotel", start: tripStart, end: tripStart.addingTimeInterval(86_400), timeZoneID: "Asia/Seoul",
            photoIDs: photos, evidenceSourceIDs: [])
        // The photos' own positions are the trip's evidence once it is analysed.
        _ = try await session.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        return (session, trip.trip.id, photos, try await session.tripWorkspace(tripID: trip.trip.id))
    }

    func keep(_ vectors: [UUID: [Float]], in session: LibrarySession, library: URL) throws {
        var entries: [UUID: SharedPhotoFeatureStore.Entry] = [:]
        for (id, vector) in vectors {
            entries[id] = SharedPhotoFeatureStore.quantize(vector, key: try #require(SharedPhotoFeatureStore.key(of: session.thumbnailURL(id))))
        }
        SharedPhotoFeatureStore.save(entries, to: SharedPhotoFeatureStore.cacheURL(library: library))
    }

    @Test func keptFeaturesAndAnswersKeepAStayWhole() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, tripID, photos, workspace) = try await hotel(f)
        #expect(workspace.observations.count == 10)
        // No feature kept: judged by position alone, the jump splits the hotel in two.
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)

        // The hotel photos show different corners. The second jumped photo clearly matches two of them;
        // the first matches one clearly, comes half close to a second and is unlike the other two.
        let angles = [0, 0.5, 1.3, 1.8, -0.3, 0.25, 0.5, 0.5, 0.5, 0.5]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        let questions = try await session.samePlaceQuestions(tripID: tripID)
        #expect(questions.count == 1 && questions.first?.0 == photos[4] && questions.first?.1 == photos[1])

        // The answer was lost (the model was still loading): kept, and the pair waits a day before it is asked again.
        let asked = Questions()
        #expect(try await session.askSamePlaceQuestions(tripID: tripID) { asked.add($0); return .answerLost(model: "gemma4:12b") } == 0)
        // Asked with both photos, and the shared object asked for first.
        #expect(asked.all.count == 1 && asked.all[0].images.count == 2 && asked.all[0].evidence?.name == "object")
        #expect(try await session.samePlaceRecords().values.first?.outcome == .answerLost)
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)
        #expect(try await session.samePlaceQuestions(tripID: tripID, now: Date().addingTimeInterval(25 * 3_600)).count == 1)
        // It answers: kept with its model, answer, confidence and question, and the stay is whole again.
        try await session.recordSamePlace(photos[4], photos[1], answer: same, featureDistance: questions[0].2)
        let record = try #require(try await session.samePlaceRecords().values.first)
        #expect(record.model == "gemma4:12b" && record.answer == .same && record.confidence == 0.9 && record.outcome == .answered)
        #expect(record.input.contains("v\(LocalSamePlaceJudge.version)") && record.promptID == LocalSamePlaceJudge.promptID)
        #expect(abs(try #require(record.featureDistance) - 2 * sin(0.4)) < 0.01 && Set(record.photoIDs) == Set([photos[4], photos[1]]))
        let stays = try await session.recallPhotoStays(workspace: workspace)
        #expect(stays.count == 1 && stays[0].photoIDs.count == 10 && stays[0].snapped.count == 2)
        #expect(try await session.samePlaceQuestions(tripID: tripID, now: Date().addingTimeInterval(25 * 3_600)).isEmpty)
        // The block's place rule hears which strays the content confirms: by feature, and by the kept answer beside one.
        let confirmed = try await session.samePlaceConfirmedStrays(photoIDs: photos, strays: [photos[4], photos[5]])
        #expect(Set(confirmed.keys) == [photos[4], photos[5]])
        #expect(confirmed[photos[4]]?.evidence.source == .localModel("gemma4:12b") && confirmed[photos[5]]?.evidence.source == .featurePrint)

        // A later answer is added, never written over; the latest is the one in use, and a lost one never stands over it.
        try await session.recordSamePlace(photos[4], photos[1], answer: .answered(.init(same: .different, confidence: 0.9, model: "gemma4:12b",
            raw: #"{"object":"none","same":"no","confidence":0.9}"#)), featureDistance: nil)
        try await session.recordSamePlace(photos[4], photos[1], answer: .answerLost(model: "gemma4:12b"), featureDistance: nil)
        #expect(try await session.samePlaceRecords().values.first?.answer == .different)
        #expect(try await session.samePlaceReadings().values.first?.answer == .different)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        // An answer to a wording no longer used is not used.
        try await session.recordSamePlace(photos[4], photos[1], answer: same, featureDistance: nil, promptID: "sha256:000000000000")
        #expect(try await session.samePlaceReadings().values.first?.answer == .different)
    }

    @Test func theStaysAreReadOnceWhileNothingTheyAreMadeOfChanges() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, _, photos, workspace) = try await hotel(f)
        let first = try await session.recallPhotoStays(workspace: workspace)
        let reads = await session.routingReads(\RoutingMemo.stays)
        #expect(try await session.recallPhotoStays(workspace: workspace) == first)
        #expect(await session.routingReads(\RoutingMemo.stays) == reads)
        // Features kept in the file beside the library change what the stays are made of, though no row changes.
        let angles = [0, 0.5, 1.3, 1.8, -0.3, 0.25, 0.5, 0.5, 0.5, 0.5]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        _ = try await session.recallPhotoStays(workspace: workspace)
        #expect(await session.routingReads(\RoutingMemo.stays) == reads + 1)
    }

    @Test func anAnswerToTheEarlierQuestionCountsUntilThePairIsAskedAgain() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, tripID, photos, workspace) = try await hotel(f)
        let angles = [0, 0.5, 1.3, 1.8, -0.3, 0.25, 0.5, 0.5, 0.5, 0.5]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        let earlier = try #require(LocalSamePlaceJudge.earlierPromptIDs.first)
        try await session.recordSamePlace(photos[4], photos[1], answer: .answered(.init(same: .different, confidence: 0.9, model: "gemma4:12b", raw: "{}")),
            featureDistance: nil, promptID: earlier)
        // It stands (the stay stays split), and the pair is still offered to be asked again, after any never asked.
        #expect(try await session.samePlaceReadings().values.first?.answer == .different)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        #expect(try await session.samePlaceQuestions(tripID: tripID).count == 1)
        // Asked now: the new answer is the one that counts, and the pair is not offered again.
        try await session.recordSamePlace(photos[4], photos[1], answer: same, featureDistance: nil)
        #expect(try await session.samePlaceReadings().values.first?.answer == .same)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 1)
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)
        // A later answer to the earlier question never stands over the current one.
        try await session.recordSamePlace(photos[4], photos[1], answer: .answered(.init(same: .different, confidence: 0.9, model: "gemma4:12b", raw: "{}")),
            featureDistance: nil, promptID: earlier)
        #expect(try await session.samePlaceReadings().values.first?.answer == .same)
    }

    @Test func anEarlierAnswerStandsWhenAskingAgainLosesTheAnswer() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, tripID, photos, workspace) = try await hotel(f)
        let angles = [0, 0.5, 1.3, 1.8, -0.3, 0.25, 0.5, 0.5, 0.5, 0.5]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        let earlier = try #require(LocalSamePlaceJudge.earlierPromptIDs.first)
        try await session.recordSamePlace(photos[4], photos[1], answer: same, featureDistance: nil, promptID: earlier)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 1)
        // Asked again under the current question: lost, then unreadable. The earlier yes still keeps the stay whole.
        try await session.recordSamePlace(photos[4], photos[1], answer: .answerLost(model: "gemma4:12b"), featureDistance: nil)
        #expect(try await session.samePlaceReadings().values.first?.answer == .same)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 1)
        // Not asked again for a day, then asked again, ahead of pairs only answered under the earlier question.
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)
        #expect(try await session.samePlaceQuestions(tripID: tripID, now: Date().addingTimeInterval(25 * 3_600)).count == 1)
        try await session.recordSamePlace(photos[4], photos[1], answer: .invalid(raw: "maybe", model: "gemma4:12b"), featureDistance: nil)
        #expect(try await session.samePlaceReadings().values.first?.answer == .same)
        #expect(try await session.samePlaceQuestions(tripID: tripID, now: Date().addingTimeInterval(25 * 3_600)).isEmpty)
    }

    @Test func withSceneReadingOffStaysFollowPositionAlone() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, tripID, photos, workspace) = try await hotel(f)
        let angles = [0, 0.5, 1.3, 1.8, -0.3, 0.25, 0.5, 0.5, 0.5, 0.5]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        try await session.recordSamePlace(photos[4], photos[1], answer: same, featureDistance: nil)
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 1)
        // Kept features and answers are not used, and nothing is offered to ask.
        await session.usePhotoContent { false }
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)
    }

    @Test func aModelAnswerAloneNeverMergesAStay() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, tripID, photos, workspace) = try await hotel(f)
        // The jumped photos look only half like the hotel's: no clear feature witness for either.
        let angles = [0, 0.05, 0.1, 0, 0.7, 0.7, 0, 0.05, 0.1, 0]
        try keep(Dictionary(uniqueKeysWithValues: zip(photos, angles.map(feature))), in: session, library: f.library)
        #expect(try await session.samePlaceQuestions(tripID: tripID).isEmpty)
        // However sure the model says it is, about every pair.
        for jumped in photos[4...5] { for hotel in photos[0...3] {
            try await session.recordSamePlace(jumped, hotel, answer: .answered(.init(same: .same, confidence: 1, model: "gemma4:12b", raw: "{}")),
                featureDistance: nil)
        } }
        #expect(try await session.recallPhotoStays(workspace: workspace).count == 2)
        #expect(try await session.samePlaceConfirmedStrays(photoIDs: photos, strays: [photos[4], photos[5]]).isEmpty)
    }

    @Test func askingStopsWhenNoModelRunsOrAnswersKeepGettingLost() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, _, photos, _) = try await hotel(f)
        let questions = (0..<5).map { (photos[$0], photos[$0 + 5], Double?.none) }
        // Not running: three tries, then nothing more is sent and nothing kept.
        let notSent = Counter()
        #expect(try await session.askSamePlace(questions, source: nil, ask: { _ in await notSent.add(); return .notSent }) == 0)
        let notSentCount = await notSent.value
        #expect(notSentCount == 3)
        #expect(try await session.samePlaceRecords().isEmpty)
        // Answers lost in a row: the run stops after `lostAnswerLimit`, each kept as lost.
        let lost = Counter()
        #expect(try await session.askSamePlace(questions, source: nil, ask: { _ in await lost.add(); return .answerLost(model: "gemma4:12b") }) == 0)
        let lostCount = await lost.value
        #expect(lostCount == LibrarySession.lostAnswerLimit)
        let records = try await session.samePlaceRecords()
        #expect(records.count == LibrarySession.lostAnswerLimit && records.values.allSatisfy { $0.outcome == .answerLost })
        // Answering after a lost one: the count of lost answers starts again.
        let mixed = Counter()
        let answered = try await session.askSamePlace(questions, source: nil) { question in
            let n = await mixed.add()
            return n % 2 == 0 ? .answered(LocalAIVerdict(choice: "same", choices: ["same"], confidence: 0.9, reason: "",
                model: "gemma4:12b", raw: "{}", input: question.inputSummary, readAt: Date(), evidence: "the lobby desk")) : .answerLost(model: "gemma4:12b")
        }
        let mixedCount = await mixed.value
        #expect(answered == 2 && mixedCount == 5)
    }

    @Test func nothingIsSentWhilePhotoSceneReadingIsOff() async throws {
        let name = "same-place-switch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
        let calls = Counter()
        let send: LocalAITransport = { _, _, _ in await calls.add(); return (Data(#"{"object":"a sign","choice":"same","confidence":0.9}"#.utf8), "m") }
        let ask = LocalAIAsk.whileOn(.sceneReading, defaults: defaults, send: send)
        let question = LocalSamePlaceJudge.question(Data([1]), Data([2]))
        defaults.set(false, forKey: LocalAIFeature.sceneReading.defaultsKey)
        guard case .notSent = await ask(question) else { Issue.record("sent while off"); return }
        let offCount = await calls.value
        #expect(offCount == 0)
        defaults.set(true, forKey: LocalAIFeature.sceneReading.defaultsKey)
        guard case .answered = await ask(question) else { Issue.record("not asked while on"); return }
        let onCount = await calls.value
        #expect(onCount == 1)
    }

    actor Counter { var value = 0; @discardableResult func add() -> Int { value += 1; return value } }
}
