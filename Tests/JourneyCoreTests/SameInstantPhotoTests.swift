import Foundation
import Testing

@testable import JourneyCore

/// Photos of one burst (the same second, or one second apart, at the same place) are one stop.
struct SameInstantPhotoTests {
    private static let start = Date(timeIntervalSince1970: 1_668_550_400)
    private let source = UUID()

    private func photo(_ seconds: Double, _ longitude: Double, origin: TrackObservation.Origin = .photoGPS,
                       segment: String = "camera", accuracy: Double? = 5) throws -> TrackObservation {
        TrackObservation(sourceID: source, segmentID: segment, timestamp: Self.start.addingTimeInterval(seconds),
            coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: accuracy, origin: origin,
            sourcePath: "fixture/\(seconds)/\(longitude)")
    }
    private func analysis(_ points: [TrackObservation]) throws -> TripAnalysis {
        let trip = TravelTrip(id: UUID(), title: "Burst", start: Self.start, end: Self.start.addingTimeInterval(86_400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        return try TripAnalyzer.analyze(revision: TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil),
            points: points, photos: [])
    }

    @Test func aBurstInTheSameSecondAtOnePlaceIsNoGapAndKeepsTheStayWhole() throws {
        // Seven minutes at one place with three photos in the same second in the middle, then a drive.
        let points = [try photo(0, 0), try photo(200, 0.0001), try photo(200, 0.0001), try photo(200, 0.00011),
                      try photo(201, 0.0001), try photo(420, 0.0002), try photo(540, 0.02), try photo(660, 0.04)]
        let result = try analysis(points)
        #expect(!result.movements.contains { $0.kind == .gap })
        #expect(result.visits.count == 1)
        #expect(result.visits.first?.start == points[0].timestamp && result.visits.first?.end == points[5].timestamp)
        // One move leaves the stay; the burst did not cut it into pieces.
        #expect(result.movements.count == 1 && result.movements.first?.kind == .movement)
        #expect(result.movements.first?.start == points[5].timestamp && result.movements.first?.end == points[7].timestamp)
        #expect(result.warnings.contains { $0.contains("같은 순간") && $0.contains("3장") })
        #expect(result.ruleVersion == TripAnalyzer.ruleVersion)
    }

    @Test func theSameSecondAtTwoDistantPlacesStaysAConflict() throws {
        // 2 km apart in the same second: one of the two positions is wrong, so no path joins them.
        let result = try analysis([try photo(0, 0), try photo(60, 0.0001), try photo(60, 0.02), try photo(120, 0.0201)])
        #expect(result.movements.filter { $0.kind == .gap }.count == 1)
    }

    @Test func aRecordedTrackSampledEverySecondIsNotThinned() throws {
        let track = try (0..<8).map { try photo(Double($0), Double($0) * 0.0001, origin: .recordedTrack, segment: "gpx") }
        let result = try analysis(track)
        #expect(Set(result.movements.flatMap(\.pointIDs)) == Set(track.map(\.id)))
        #expect(!result.warnings.contains { $0.contains("같은 순간") })
    }

    @Test func anOwnerPinIsNeverTheOneLeftOutAndABroadCorrectionStillBreaksTheChain() throws {
        let gps = try photo(0, 0), pin = try photo(0, 0.0001, origin: .humanPhotoPlace)
        #expect(!TripAnalyzer.isSameInstant(gps, pin))
        #expect(TripAnalyzer.isSameInstant(pin, try photo(1, 0.0001)))
        #expect(!TripAnalyzer.isSameInstant(gps, try photo(2, 0)))
        let broad = try photo(1, 0, origin: .automaticPhotoPlace, accuracy: 900)
        #expect(!TripAnalyzer.isSameInstant(gps, broad))
    }

    @Test func movesTheNewRulesJoinAreMatchedToTheOneMoveThatReplacesThem() throws {
        func place(_ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 0, longitude: longitude) }
        func span(_ from: Double, _ to: Double, _ a: Double, _ b: Double) throws -> RecallMovementMatch.Span {
            .init(id: UUID(), start: Self.start.addingTimeInterval(from), end: Self.start.addingTimeInterval(to), from: try place(a), to: try place(b))
        }
        // Old rules: a move cut at a burst (200 s), and an unrelated later move. New rules: one move.
        let first = try span(0, 200, 0, 0.02), second = try span(200, 400, 0.02, 0.04), later = try span(900, 1_200, 0.05, 0.07)
        let whole = try span(0, 400, 0, 0.04), same = try span(900, 1_200, 0.05, 0.07)
        let pairs = RecallMovementMatch.pairs(old: [first, second, later], new: [whole, same])
        #expect(pairs == [later.id: same.id])
        #expect(RecallMovementMatch.joined(old: [first, second, later], new: [whole, same], paired: pairs) == [first.id: whole.id, second.id: whole.id])
        // A new move that only begins like an old one, and ends somewhere else, is not that move.
        let longer = try span(0, 600, 0, 0.09)
        #expect(RecallMovementMatch.joined(old: [first, second], new: [longer], paired: [:]).isEmpty)
        #expect(RecallMovementMatch.joined(old: [first], new: [whole], paired: [:]).isEmpty)
    }

    @Test func theOwnersModeFollowsAMoveThatOlderRulesHadCutInTwo() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (index, minute) in ["00", "03", "06", "09"].enumerated() {
            _ = try helper.photo(fixture, "P\(index).jpg", time: "2026:06:14 00:\(minute):00", coordinate: (0, Double(index + 1) * 0.02))
        }
        let (library, trip) = try await helper.trip(fixture)
        let made = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let move = try #require(made.movements.first)
        try #require(made.movements.count == 1 && move.pointIDs.count == 4)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let points = move.pointIDs.compactMap { id in workspace.observations.first { $0.id == id } }.sorted { $0.timestamp < $1.timestamp }
        // The same trip as older rules left it: the move cut in the middle, and no rule version.
        func older(_ modes: [TravelMode]) async throws -> TripAnalysis {
            let pieces = [Array(points[0...1]), Array(points[2...3])].map { part in
                MovementCandidate(id: UUID(), sourceID: move.sourceID, start: part[0].timestamp, end: part[1].timestamp,
                    pointIDs: part.map(\.id), kind: .movement, minimumDistanceMeters: nil, modeAlternatives: move.modeAlternatives, method: "fixture")
            }
            let old = TripAnalysis(id: UUID(), tripRevisionID: made.tripRevisionID, inputSignature: made.inputSignature,
                generatedAt: Date(), algorithm: made.algorithm, visits: [], movements: pieces, photos: made.photos, warnings: [],
                observationIDs: made.observationIDs, providerIntervals: made.providerIntervals)
            try await library.insertForTesting(old)
            for (piece, mode) in zip(pieces, modes) {
                _ = try await library.reviewTripCandidate(tripID: trip.trip.id, analysisID: old.id, candidateID: piece.id,
                    decision: .accepted, title: "Owner", mode: mode, reason: "owner")
            }
            return try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        }
        // The owner saved a drive on the first piece only: the joined move is a drive.
        let joined = try await older([.road])
        let whole = try #require(joined.movements.first)
        #expect(joined.id != made.id && joined.movements.count == 1 && joined.ruleVersion == TripAnalyzer.ruleVersion)
        #expect(try await library.tripSnapshot().review(for: whole.id, analysisID: joined.id)?.mode == .road)
        // Two different modes on the pieces: neither is the joined move's, so none is carried.
        let mixed = try await older([.road, .cycling])
        #expect(try await library.tripSnapshot().review(for: try #require(mixed.movements.first).id, analysisID: mixed.id) == nil)
    }

    /// Each source's chains worked out on its own thread, and the signature beside them, give the
    /// analysis one source after another gives: the same stays, moves, warnings and signature in the
    /// same order, apart from freshly drawn ids.
    @Test func sourcesAnalysedOnAllCoresEqualOneSourceAtATime() throws {
        let sources = (0..<5).map { _ in UUID() }
        var points: [TrackObservation] = []
        for (number, sourceID) in sources.enumerated() {
            func at(_ seconds: Double, _ longitude: Double, origin: TrackObservation.Origin = .photoGPS, segment: String = "camera",
                    accuracy: Double? = 5) throws -> TrackObservation {
                TrackObservation(sourceID: sourceID, segmentID: segment, timestamp: Self.start.addingTimeInterval(seconds + Double(number) * 7),
                    coordinate: try GeoCoordinate(latitude: Double(number) * 0.01, longitude: longitude), accuracyMeters: accuracy, origin: origin,
                    sourcePath: "fixture/\(number)/\(seconds)/\(longitude)")
            }
            // A recorded track that stays, drives off and breaks after a long pause; photos with a burst,
            // a lone jump away and back, and a broad correction that cuts the chain.
            for step in 0..<60 { points.append(try at(Double(step) * 20, step < 30 ? 0.00001 * Double(step % 3) : Double(step - 29) * 0.003, origin: .recordedTrack, segment: "gpx")) }
            for step in 0..<20 { points.append(try at(5_000 + Double(step) * 30, 0.01 + Double(step) * 0.0005, origin: .recordedTrack, segment: "gpx")) }
            points += [try at(9_000, 0.02), try at(9_000, 0.02), try at(9_001, 0.02001), try at(9_200, 0.0201),
                       try at(9_260, 0.5), try at(9_320, 0.0202), try at(9_500, 0.0203, origin: .automaticPhotoPlace, accuracy: 900),
                       try at(9_700, 0.021), try at(9_900, 0.0211, origin: .humanPhotoPlace)]
        }
        #expect(points.count >= TripAnalyzer.parallelPointThreshold)
        let trip = TravelTrip(id: UUID(), title: "Sources", start: Self.start, end: Self.start.addingTimeInterval(86_400),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: sources)
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: Self.start, supersedesID: nil)
        let together = try TripAnalyzer.analyze(revision: revision, points: points, photos: [], width: 4)
        let alone = try TripAnalyzer.analyze(revision: revision, points: points, photos: [], width: 1)
        func shape(_ analysis: TripAnalysis) -> TripAnalyzer.SourceChains {
            TripAnalyzer.SourceChains(visits: analysis.visits, movements: analysis.movements).withoutIDs
        }
        #expect(shape(together) == shape(alone))
        #expect(Set(together.visits.map(\.sourceID)).count > 1 && together.movements.contains { $0.kind == .gap })
        #expect(together.inputSignature == alone.inputSignature && together.warnings == alone.warnings && together.algorithm == alone.algorithm)
    }
}

private extension LibrarySession {
    func insertForTesting(_ analysis: TripAnalysis) throws { try database.insert(analysis, id: analysis.id, kind: "tripAnalysis") }
}
