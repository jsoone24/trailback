import Foundation
import Testing
@testable import JourneyCore

struct CoreGap3Tests {
    // (0, 0) is no position, from the file and from records kept before the check.
    @Test func aNoFixPositionIsNoPositionAtTheSource() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let h = PhotoGPSEvidenceTests()
        _ = try h.photo(f, "nofix.jpg", coordinate: (0, 0))
        _ = try h.photo(f, "fix.jpg", coordinate: (0, 0.5))
        let (library, _) = try await h.trip(f)
        let photos = try await library.snapshot().photos
        let nofix = try #require(photos.first { $0.filename == "nofix.jpg" })
        let fix = try #require(photos.first { $0.filename == "fix.jpg" })
        #expect(nofix.metadata.latitude == nil && nofix.metadata.longitude == nil)
        #expect(fix.metadata.latitude == 0 && fix.metadata.longitude == 0.5)

        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(fix)) as? [String: Any])
        var metadata = try #require(json["metadata"] as? [String: Any])
        metadata["longitude"] = 0; metadata["horizontalPositioningErrorMeters"] = 5
        json["metadata"] = metadata
        let kept = try JSONDecoder().decode(PhotoRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(kept.metadata.latitude == nil && kept.metadata.longitude == nil && kept.metadata.horizontalPositioningErrorMeters == nil)
    }

    // A preview problem kept in English before reads back in Korean.
    @Test func aKeptPreviewProblemReadsInKorean() throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let record = PhotoRecord(id: UUID(), sourceID: UUID(), relativePath: "a.raf",
            fingerprint: try FileFingerprint.read(try PhotoGPSEvidenceTests().photo(f, "a.jpg")),
            metadata: PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: nil, lens: nil, width: 1, height: 1, orientation: 1,
                latitude: nil, longitude: nil), previewIssue: nil, contentDigest: nil)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        json["previewIssue"] = PhotoRecord.legacyPreviewUnavailable
        let kept = try JSONDecoder().decode(PhotoRecord.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(kept.previewIssue == PhotoRecord.previewUnavailable && OwnerErrorText.isKorean(PhotoRecord.previewUnavailable))
    }

    // A zone reads as its city in Korean and its offset.
    @Test func timeZonesReadAsCityAndOffset() throws {
        let winter = try #require(ISO8601DateFormatter().date(from: "2026-01-15T12:00:00Z"))
        #expect(LocationTimeZone.displayName("Europe/Paris", at: winter) == "파리 (UTC+1)")
        #expect(LocationTimeZone.displayName("America/New_York", at: winter) == "뉴욕 (UTC-5)")
        #expect(LocationTimeZone.displayName("Asia/Kolkata", at: winter) == "콜카타 (UTC+5:30)")
        #expect(LocationTimeZone.displayName("UTC", at: winter) == "UTC")
        #expect(LocationTimeZone.displayName("Not/AZone") == "Not/AZone")
    }

    // The reading keeps the real model name, its answer and the confidence it gave.
    @Test func aSceneReadingKeepsModelAnswerAndConfidence() async throws {
        let answer = Data(#"{"choice": "train_or_station", "confidence": 0.8, "reason": "a platform"}"#.utf8)
        let send: LocalAITransport = { _, _, _ in (answer, "gemma4:12b") }
        let plain = PhotoSceneContext.question(context: nil, image: Data([1]))
        guard case .answered(let verdict) = try await LocalAIAsk.choose(plain, send: send) else { Issue.record("no answer"); return }
        let reading = PhotoSceneContext.reading(verdict)
        #expect(reading.setting == "train_or_station" && reading.confidence == 0.8 && reading.model == "gemma4:12b")
        guard case .invalid = try await LocalAIAsk.choose(plain, send: { _, _, _ in (Data(#"{"choice": "moon"}"#.utf8), "m") }) else { Issue.record("moon"); return }

        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try PhotoGPSEvidenceTests().photo(f, "a.jpg")
        let (library, _) = try await PhotoGPSEvidenceTests().trip(f)
        let snapshot = try await library.snapshot()
        let id = try #require(snapshot.photos.first?.id)
        let tripID = try #require(snapshot.trips.trips.first?.trip.id)
        let asked = Questions()
        _ = try await library.readPhotoScenesKeepingOutcomes([id], tripID: tripID) { question in
            asked.add(question); return (try? await LocalAIAsk.choose(question, send: send)) ?? .notSent
        }
        let kept = try #require(try await library.photoSceneRecords()[id])
        #expect(kept.model == "gemma4:12b" && kept.confidence == 0.8 && kept.answer?.contains("train_or_station") == true)
        #expect(kept.setting == "train_or_station" && kept.input?.contains("앱이 계산한 맥락") == true)
        // Asked with the photo's context in the trip, and kept as an answer to the current question (on the scene itself).
        #expect(asked.all.count == 1 && asked.all[0].context?.photoID == id && asked.all[0].version == PhotoSceneContext.version)
        let readings = try await library.localAIReadings(task: PhotoSceneContext.task)
        #expect(kept.version == PhotoSceneContext.version && readings.isEmpty)
    }

    // A photo whose request was lost is not sent again by any automatic run.
    @Test func aLostSceneRequestIsNotSentAgainByTheTrainSearchOrTheMoveReading() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 09:00:30")   // 00:00:30Z, by the start of the hop
        let library = try LibrarySession.create(at: f.library, title: "Rail lost answers")
        _ = try await library.reference(folder: f.source, minimumAge: 0)
        let photoIDs = try await library.snapshot().photos.map(\.id)
        let gpx = f.root.appendingPathComponent("hop.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0.001' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0.001' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
        let source = try await library.importEvidence(at: gpx)
        let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
            timeZoneID: "UTC", photoIDs: photoIDs, evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: saved.trip.id)
        let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.001' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
        let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
        let osm = f.root.appendingPathComponent("rail.osm")
        try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
        _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
        let asked = Counter()
        _ = try await library.inferRecallRailLines(tripID: saved.trip.id) { _ in await asked.add(); return .answerLost(model: "gemma") }
        #expect(await asked.value == 1)
        #expect(try await library.unconfirmedScenePhotoIDs() == Set(photoIDs))
        // Neither the train search, the move reading nor a direct run sends it again on its own.
        _ = try await library.inferRecallRailLines(tripID: saved.trip.id) { _ in await asked.add(); return .notSent }
        #expect(await asked.value == 1)
        #expect(try await library.photosToReadForMoves(tripID: saved.trip.id).isEmpty)
        _ = try await library.readPhotoScenesKeepingOutcomes(photoIDs) { _ in await asked.add(); return .notSent }
        #expect(await asked.value == 1)
        // The owner asks again: the photo can be read again.
        #expect(try await library.forgetAIRequestOutcomes(feature: .sceneReading) == 1)
        _ = try await library.inferRecallRailLines(tripID: saved.trip.id) { _ in await asked.add(); return .notSent }
        #expect(await asked.value == 2)
    }

    // A rough guess no reading can place is reported, not silently dropped.
    @Test func aRoughGuessNoReadingCanPlaceIsReportedAsUnplaced() throws {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var metadata: [UUID: PhotoMetadata] = [:]
        func moment(_ seconds: Double, _ latitude: Double, error: Double?) throws -> TripPhotoMoment {
            let id = UUID()
            var record = PhotoMetadata(capturedAt: nil, timezoneOffset: nil, camera: "Phone", lens: nil, width: 1, height: 1, orientation: 1,
                latitude: latitude, longitude: 10)
            record.horizontalPositioningErrorMeters = error
            metadata[id] = record
            return TripPhotoMoment(photoID: id, time: start.addingTimeInterval(seconds), coordinate: try GeoCoordinate(latitude: latitude, longitude: 10),
                locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
        }
        let precise = try moment(0, 50, error: 5)
        let placeable = try moment(60, 50.001, error: 3_000)       // a witness within its stated error
        let lost = try moment(4 * 3600, 52, error: 3_000)           // no precise reading within an hour
        let photos = [precise, placeable, lost]
        let unplaced = PhotoFixFusion.unplacedPhotos(photos) { metadata[$0] }
        #expect(unplaced.map(\.id) == [lost.id])
        // The nearest trusted reading is offered as a place and time to look at.
        #expect(unplaced.first?.suggestion?.id == precise.id && unplaced.first?.after == nil)
        #expect(PhotoFixFusion.unplacedPhotos(photos, trusted: [lost.id]) { metadata[$0] }.isEmpty)
        #expect(PhotoFixFusion.explainedEstimates(PhotoFixFusion.embeddedFixes(photos) { metadata[$0] })[placeable.id]?.rule == .roughGuess)
    }

    // An automatic correction keeps its radius. A one-sided rough guess is placed on its
    // only witness with a radius wider than a route anchor, so it breaks the chain into an unconfirmed
    // gap instead of making a stay at the witness out of two readings eight minutes apart.
    @Test func aWideAutomaticCorrectionIsAGapNotAStay() async throws {
        for mode in [TripPhotoEvidenceMode.exifGPS, .exifGPSAndCorrections] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let h = PhotoGPSEvidenceTests()
            _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (-37.8000, -60.0), camera: "Phone", horizontalError: 5)
            _ = try h.photo(f, "Guess.jpg", time: "2026:06:14 10:08:00", coordinate: (-37.7970, -60.0), camera: "Phone", horizontalError: 3_000)
            let (s, trip) = try await h.trip(f)
            let guess = try #require(try await s.snapshot().photos.first { $0.filename == "Guess.jpg" })
            let analysis = try await s.analyzeTrip(tripID: trip.trip.id, photoEvidence: mode)
            let point = try #require(try await s.tripWorkspace(tripID: trip.trip.id).observations.first { $0.recallPhotoID == guess.id })
            #expect(point.origin == .automaticPhotoPlace && (point.accuracyMeters ?? 0) > TripAnalyzer.maximumRouteAnchorUncertaintyMeters)
            #expect(TripAnalyzer.isUncertainPhotoCorrection(point))
            #expect(analysis.visits.isEmpty)
            #expect(analysis.movements.contains { $0.kind == .gap && $0.pointIDs.contains(point.id) && $0.method.hasPrefix("automatic-photo-place-boundary") })
        }
    }

    // A rough reading between neighbours far beyond its stated error is on the way: the analysis keeps it in the
    // chain (two hops, as the map's line passes through it); beside near neighbours or wider than a few km it stays out.
    @Test func aRoughPhotoBetweenFarNeighboursSplitsTheHopAndOneBesideNearOnesDoesNot() async throws {
        for (error, nearLongitude, stands) in [(1_516.0, -60.0 + 1.0, true), (1_516.0, -59.9999, false), (9_000.0, -60.0 + 1.0, false)] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let h = PhotoGPSEvidenceTests()
            _ = try h.photo(f, "A.jpg", time: "2026:06:14 10:00:00", coordinate: (-37.8000, -60.0), camera: "Phone", horizontalError: 5)
            _ = try h.photo(f, "Rough.jpg", time: "2026:06:14 11:10:00", coordinate: (-37.8000, nearLongitude), camera: "Phone", horizontalError: error)
            _ = try h.photo(f, "B.jpg", time: "2026:06:14 14:00:00", coordinate: (-37.8000, -60.0 + 2.0), camera: "Phone", horizontalError: 5)
            let (s, trip) = try await h.trip(f)
            let rough = try #require(try await s.snapshot().photos.first { $0.filename == "Rough.jpg" })
            let analysis = try await s.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPS)
            let point = try await s.tripWorkspace(tripID: trip.trip.id).observations.first { $0.recallPhotoID == rough.id }
            #expect((point != nil) == stands, "error \(error) near \(nearLongitude)")
            if let point {
                #expect(point.isStandingRough)
                #expect(analysis.movements.filter { $0.pointIDs.contains(point.id) }.count == 2)
            }
        }
    }

    // The stages the owner saved for a move follow it to a new analysis.
    @Test func savedStagesFollowTheirMoveToANewAnalysis() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, network, points) = try await RecallRouteStagePreviewTests().setup(f)
        let helper = RecallRouteStageAcceptanceTests()
        let prepared = try await helper.preview(library, workspace, movement, network, points)
        let saved = try await library.acceptRecallRouteStages(prepared, choices: helper.choices(prepared), reason: "차에서 내려 걸었습니다")
        let trip = workspace.revision.trip
        _ = try await library.saveTrip(id: trip.id, title: trip.title + " 다시", start: trip.start, end: trip.end,
            timeZoneID: trip.timeZoneID, photoIDs: trip.photoIDs, evidenceSourceIDs: trip.evidenceSourceIDs)
        let analysis = try await library.analyzeTrip(tripID: trip.id)
        #expect(analysis.id != workspace.analysis?.id)
        let states = try await library.recallRoutePartitionStates(tripID: trip.id)
        let carried = try #require(states.first?.revision)
        #expect(states.count == 1 && carried.analysisID == analysis.id && carried.id != saved.id)
        #expect(carried.stages.map(\.stage.mode) == [.road, .walking] && carried.reason == saved.reason)
        // The same routes are kept: the new calculation gave exactly the routes chosen before.
        #expect(carried.stages.allSatisfy { $0.pathID != nil })
    }
}

private actor Counter {
    private(set) var value = 0
    func add() { value += 1 }
}

/// The questions a stand-in model was asked, in order.
final class Questions: @unchecked Sendable {
    private let lock = NSLock()
    private var questions: [LocalAIQuestion] = []
    func add(_ question: LocalAIQuestion) { lock.withLock { questions.append(question) } }
    var all: [LocalAIQuestion] { lock.withLock { questions } }
}
