import Foundation
import Testing
@testable import JourneyCore

struct RecallMapTests {
    @Test func reviewedRoadLayersRetainTheirComparisonLinkWithoutSendingTransitOrFlightToRoads() throws {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T14:00:00Z")!
        let trip = TravelTrip(id: UUID(), title: "검토한 경로", start: start,
            end: start.addingTimeInterval(3600), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let geometry = try [GeoCoordinate(latitude: 10, longitude: 20), GeoCoordinate(latitude: 10.001, longitude: 20.001)]
        for kind in [JournalRouteSource.Kind.road, .transit, .flight] {
            let proposalID = UUID()
            let source = JournalRouteSource(kind: kind, proposalID: proposalID, reviewID: UUID(), analysisID: UUID(),
                title: "검토한 \(kind.rawValue)", start: start, end: start.addingTimeInterval(60),
                parts: [JournalRoutePart(mode: kind.rawValue, geometry: geometry, state: .inferred, notes: [])],
                sourceDigests: [:], observationIDs: [], attribution: "Synthetic source", licenseURL: nil,
                reason: "생성 자료 검토", notes: [])
            let result = try RecallMapBuilder.build(trip: trip, observations: [], routes: [source])
            let layer = try #require(result.layers.first)
            #expect(layer.kind == .reviewedHypothesis && layer.geometry == geometry)
            #expect(layer.roadProposalID == (kind == .road ? proposalID : nil))
        }
    }
    @Test func photosAndJournalRemainUsableWithEitherBothOrNeitherLocationInput() async throws {
        for hasPhotoGPS in [false,true] {
            for hasTrack in [false,true] {
                let fixture = try ArchiveFixture(); defer { fixture.clean() }
                let original = try fixture.photo("Camera.jpg", includeGPS: hasPhotoGPS)
                let hash = try FileDigest.sha256(of: original)
                let library = try LibrarySession.create(at: fixture.library, title: "Missing inputs")
                _ = try await library.reference(folder: fixture.source)
                var sources: [UUID] = []
                if hasTrack {
                    let file = fixture.root.appendingPathComponent("Synthetic.gpx")
                    try Data("<gpx><trk><trkseg><trkpt lat='10.0' lon='20.0'><time>2026-06-14T14:15:00Z</time></trkpt><trkpt lat='10.0001' lon='20.0001'><time>2026-06-14T14:16:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to:file)
                    sources.append(try await library.importEvidence(at:file).id)
                }
                let photo = try #require(try await library.snapshot().photos.first)
                let trip = try await library.saveTrip(title:"사진과 글",start:TripTests.start,end:TripTests.start.addingTimeInterval(86400),
                    timeZoneID:"UTC",photoIDs:[photo.id],evidenceSourceIDs:sources)
                let workspace = try await library.tripWorkspace(tripID:trip.trip.id)
                #expect(workspace.photos.count == 1 && workspace.photos[0].time != nil)
                #expect((workspace.photos[0].coordinate != nil) == hasPhotoGPS)
                let map = try await library.recallMapSnapshot(tripID:trip.trip.id)
                #expect(!map.map.layers.isEmpty == hasTrack)
                let journal = try await library.startJournalDay(tripID:trip.trip.id,day:"2026-06-14")
                #expect(journal.revision.photoIDs == [photo.id])
                #expect(try FileDigest.sha256(of:original) == hash)
            }
        }
    }
    @Test func timePlaybackUsesOnlyRecordedVerticesAndNeverInventsIntermediatePosition() throws {
        let start = Date(timeIntervalSince1970: 1_781_395_200), source = UUID()
        let first = TrackObservation(sourceID: source, segmentID: "one", timestamp: start,
            coordinate: try GeoCoordinate(latitude: 10, longitude: 20), accuracyMeters: 10, origin: .recordedTrack, sourcePath: "synthetic")
        let last = TrackObservation(sourceID: source, segmentID: "one", timestamp: start.addingTimeInterval(60),
            coordinate: try GeoCoordinate(latitude: 10.0001, longitude: 20.0001), accuracyMeters: 10, origin: .recordedTrack, sourcePath: "synthetic")
        let trip = TravelTrip(id: UUID(), title: "시각", start: start, end: start.addingTimeInterval(3600), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let result = try RecallMapBuilder.build(trip: trip, observations: [first,last], routes: [])
        let layer = try #require(result.layers.first)
        let points = [first.id:first,last.id:last]
        #expect(RecallMapPlayback.geometry(for:layer,asOf:start.addingTimeInterval(30),observations:points)?.isEmpty == true)
        #expect(RecallMapPlayback.geometry(for:layer,asOf:last.timestamp,observations:points) == [first.coordinate,last.coordinate])
        #expect(RecallMapPlayback.geometry(for:layer,asOf:last.timestamp,observations:[:])?.isEmpty == true)
        #expect(throws:(any Error).self) { try RecallMapBuilder.build(trip:trip,observations:[first,first],routes:[]) }
    }
    /// A long recorded track checked in runs side by side gives the line the vertices read one after
    /// another give: also with a bad vertex, a repeated time across two runs or a timeline point.
    @Test func longTrackPlaybackIsTheSameAtEveryWidth() throws {
        let start = Date(timeIntervalSince1970: 1_781_395_200), source = UUID(), count = 30_000
        let points = try (0..<count).map { index in
            TrackObservation(sourceID: source, segmentID: "one", timestamp: start.addingTimeInterval(Double(index)),
                coordinate: try GeoCoordinate(latitude: 10 + Double(index) * 1e-6, longitude: 20), accuracyMeters: 5,
                origin: .recordedTrack, sourcePath: "synthetic")
        }
        let layer = RecallMapLayer(id: "trace", dayKey: nil, start: start, end: points[count - 1].timestamp, geometry: points.map(\.coordinate),
            observationIDs: points.map(\.id), kind: .sampleTrace, title: "fixture", attribution: "fixture", licenseURL: nil)
        let all = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0) })
        func plain(_ asOf: Date, _ observations: [UUID: TrackObservation]) -> [GeoCoordinate]? {
            var eligible: [GeoCoordinate] = [], previous: Date?
            for (id, coordinate) in zip(layer.observationIDs, layer.geometry) {
                guard let point = observations[id], point.coordinate == coordinate, point.origin != .timelineDerived,
                      point.timestamp.timeIntervalSince1970.isFinite, previous.map({ point.timestamp > $0 }) ?? true else { return [] }
                previous = point.timestamp
                if point.timestamp <= asOf { eligible.append(coordinate) }
            }
            return eligible.count >= 2 ? eligible : []
        }
        func replaced(_ index: Int, seconds: Double? = nil, origin: TrackObservation.Origin = .recordedTrack) -> [UUID: TrackObservation] {
            var observations = all
            let point = points[index]
            observations[point.id] = TrackObservation(sourceID: source, segmentID: "one",
                timestamp: seconds.map(start.addingTimeInterval) ?? point.timestamp, coordinate: point.coordinate,
                accuracyMeters: 5, origin: origin, sourcePath: "synthetic", id: point.id)
            return observations
        }
        var missing = all; missing[points[22_222].id] = nil
        // 4 and 8 workers split 30 000 vertices in runs of 4096; with `minimum` 1 in runs of 1876 and 938.
        let cases: [[UUID: TrackObservation]] = [all, missing, replaced(4_096, seconds: 4_095), replaced(1_876, seconds: 1_875),
            replaced(15_000, origin: .timelineDerived), replaced(29_999, seconds: 29_998)]
        let times = [start, start.addingTimeInterval(1), start.addingTimeInterval(4_100), start.addingTimeInterval(20_000), points[count - 1].timestamp]
        for observations in cases {
            for asOf in times {
                let one = RecallMapPlayback.geometry(for: layer, asOf: asOf, observations: observations, width: 1)
                #expect(one == plain(asOf, observations))
                for width in [4, 8] {
                    #expect(RecallMapPlayback.geometry(for: layer, asOf: asOf, observations: observations, width: width) == one)
                    #expect(RecallMapPlayback.geometry(for: layer, asOf: asOf, observations: observations, width: width, minimum: 1) == one)
                }
            }
        }
        #expect(RecallMapPlayback.geometry(for: layer, asOf: points[count - 1].timestamp, observations: all, width: 8)?.count == count)
        #expect(RecallMapPlayback.geometry(for: layer, asOf: start, observations: replaced(4_096, seconds: 4_095), width: 8)?.isEmpty == true)
    }
    @Test func traceRunsThroughMidnightButNotGapsSourcesOrProviderInterpretations() throws {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T23:58:00Z")!
        let source = UUID()
        func point(_ seconds: Double, _ longitude: Double, origin: TrackObservation.Origin = .recordedTrack, sourceID: UUID? = nil) throws -> TrackObservation {
            TrackObservation(sourceID: sourceID ?? source, segmentID: "one", timestamp: start.addingTimeInterval(seconds),
                coordinate: try GeoCoordinate(latitude: 37, longitude: longitude), accuracyMeters: 10, origin: origin, sourcePath: "synthetic")
        }
        let trip = TravelTrip(id: UUID(), title: "이틀", start: start, end: start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let points = try [point(0,20),point(60,20.0001),point(120,20.0002),point(180,20.0003),
            point(1000,20.001),point(1060,20.002,origin:.timelineDerived),point(1120,21)]
        let result = try RecallMapBuilder.build(trip: trip, observations: points, routes: [])
        // The recording from 23:58 to 00:01 stays unbroken: each day draws its own records, and the
        // recorded step from 23:59 to 00:00 joins them without a day and without a made-up midnight point.
        #expect(result.layers.allSatisfy { $0.kind == .sampleTrace })
        #expect(result.layers.map(\.dayKey) == ["2026-06-14", nil, "2026-06-15"])
        #expect(result.layers.map(\.observationIDs) == [[points[0].id, points[1].id], [points[1].id, points[2].id], [points[2].id, points[3].id]])
        #expect(result.layers.map(\.geometry) == [[points[0].coordinate, points[1].coordinate], [points[1].coordinate, points[2].coordinate],
            [points[2].coordinate, points[3].coordinate]])
        #expect(result.multiDayRouteCount == 0 && !result.warnings.contains { $0.contains("여러 날") })
        // Each day's map is framed by that day's records only.
        #expect(result.layers.framing(dayKey: "2026-06-14") == [points[0].coordinate, points[1].coordinate])
        #expect(result.layers.framing(dayKey: "2026-06-15") == [points[2].coordinate, points[3].coordinate])
        // Splitting again by the same days changes nothing.
        let days = try TripRecallDay.days(for: trip)
        #expect(result.layers.flatMap { $0.dayParts(days) }.map(\.id) == result.layers.map(\.id))
        #expect(result.gapCount > 0 && !result.layers.flatMap(\.observationIDs).contains(points[5].id))
        // A recording within one day keeps that day.
        let sameDay = try RecallMapBuilder.build(trip: trip, observations: [point(180,20), point(240,20.0001)], routes: [])
        #expect(sameDay.layers.map(\.dayKey) == ["2026-06-15"])
        let separate = try RecallMapBuilder.build(trip: trip, observations: [point(0,20),point(60,20.0001,sourceID:UUID())], routes: [])
        #expect(separate.layers.isEmpty)
    }
    @Test func eachDayIsLabelledAtItsFirstDrawnLineOfAnyKind() throws {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z")!
        func line(_ id: String, day: Int, hours: Double, latitude: Double) throws -> RecallMapDayLabel {
            .init(id: id, dayNumber: day, start: start.addingTimeInterval(hours * 3600), coordinate: try GeoCoordinate(latitude: latitude, longitude: 20))
        }
        // Day 1: a photo link at 10:00, a road-matched line at 08:00 and a recorded track at 09:00.
        // Day 2: only a recorded track. Day 3: only a train ride.
        let labels = RecallMapBuilder.dayLabels([
            try line("connector", day: 1, hours: 10, latitude: 10.0), try line("online", day: 1, hours: 8, latitude: 10.1),
            try line("trace", day: 1, hours: 9, latitude: 10.2), try line("trace-2", day: 2, hours: 33, latitude: 10.3),
            try line("rail", day: 3, hours: 58, latitude: 10.4),
        ])
        #expect(labels.map(\.id) == ["online", "trace-2", "rail"])
        #expect(labels.map(\.dayNumber) == [1, 2, 3])
        #expect(RecallMapBuilder.dayLabels([]).isEmpty)
    }
    @Test func modeRunsJoinConsecutiveLinesOfOneModeAndBreakAtChangesGapsAndUnknownLines() throws {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T05:00:00Z")!
        func point(_ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 0, longitude: longitude) }
        func segment(_ id: String, _ mode: TravelMode?, from: Double, to: Double, minutes: (Double, Double), day: String = "d1") throws -> RecallModeSegment {
            .init(id: id, mode: mode, dayKey: day, start: start.addingTimeInterval(minutes.0 * 60), end: start.addingTimeInterval(minutes.1 * 60),
                geometry: [try point(from), try point(to)])
        }
        let runs = RecallMapBuilder.modeRuns([
            // Two touching car hops are one run; given out of order on purpose.
            try segment("car-2", .road, from: 0.01, to: 0.02, minutes: (10, 20)),
            try segment("car-1", .road, from: 0, to: 0.01, minutes: (0, 10)),
            // A walk follows: a new run.
            try segment("walk", .walking, from: 0.02, to: 0.021, minutes: (21, 30)),
            // A kilometre's link of unknown mode, then a walk again: the unknown line ends the first walk.
            try segment("link", nil, from: 0.021, to: 0.031, minutes: (30, 31)),
            try segment("walk-2", .walking, from: 0.031, to: 0.032, minutes: (31, 40)),
            // A walk after an hour's pause is a run of its own, and so is one on the next day.
            try segment("walk-3", .walking, from: 0.032, to: 0.033, minutes: (100, 110)),
            try segment("walk-4", .walking, from: 0.033, to: 0.034, minutes: (110, 120), day: "d2"),
            // Unknown is not a mode.
            try segment("unknown", .unknown, from: 0.034, to: 0.04, minutes: (120, 130), day: "d2"),
        ])
        #expect(runs.map(\.segmentIDs) == [["car-1", "car-2"], ["walk"], ["walk-2"], ["walk-3"], ["walk-4"]])
        let car = try #require(runs.first)
        #expect(car.mode == .road && car.start == start && car.end == start.addingTimeInterval(1200))
        let origin = try point(0), end = try point(0.02)
        #expect(abs(car.meters - 2 * GeoMath.distance(origin, try point(0.01))) < 0.01)
        // The badge stands halfway along the drawn length; the ends point the way of travel (east).
        #expect(abs(car.midpoint.longitude - 0.01) < 1e-9 && car.first == origin && car.last == end)
        #expect(abs(car.startHeading - 90) < 0.01 && abs(car.endHeading - 90) < 0.01)
        // A jump between the end of one hop and the start of the next breaks the run too.
        let jumped = RecallMapBuilder.modeRuns([
            try segment("a", .road, from: 0, to: 0.01, minutes: (0, 10)), try segment("b", .road, from: 0.05, to: 0.06, minutes: (10, 20)),
        ])
        #expect(jumped.count == 2)
        #expect(RecallMapBuilder.modeRuns([]).isEmpty)
    }
    @Test func modeRunsGoOnAcrossTheShortJoinsAtPhotosBetweenHops() throws {
        let start = ISO8601DateFormatter().date(from: "2026-06-14T05:00:00Z")!
        func point(_ longitude: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 0, longitude: longitude) }
        func segment(_ id: String, _ mode: TravelMode?, from: Double, to: Double, minutes: (Double, Double)) throws -> RecallModeSegment {
            .init(id: id, mode: mode, dayKey: "d1", start: start.addingTimeInterval(minutes.0 * 60), end: start.addingTimeInterval(minutes.1 * 60),
                geometry: [try point(from), try point(to)])
        }
        // A road hop, the 40 m straight join from its end to the photo taken there and on to the next
        // hop's start, then the next road hop: one drive, one badge.
        let runs = RecallMapBuilder.modeRuns([
            try segment("road-1", .road, from: 0, to: 0.01, minutes: (0, 10)),
            try segment("join", nil, from: 0.01, to: 0.01036, minutes: (10, 11)),
            try segment("road-2", .road, from: 0.01036, to: 0.02, minutes: (11, 20)),
            // A join on to a walk belongs to neither run; a join after the last hop is left out.
            try segment("join-2", nil, from: 0.02, to: 0.02036, minutes: (20, 21)),
            try segment("walk", .walking, from: 0.02036, to: 0.021, minutes: (21, 30)),
            try segment("join-3", nil, from: 0.021, to: 0.02136, minutes: (30, 31)),
        ])
        #expect(runs.map(\.segmentIDs) == [["road-1", "join", "road-2"], ["walk"]])
        let drive = try #require(runs.first)
        #expect(drive.start == start && drive.end == start.addingTimeInterval(1200))
        let origin = try point(0), end = try point(0.02)
        #expect(drive.first == origin && drive.last == end)
        // Unknown lines that go out and back for more than the allowed jump still break it, though the
        // next hop starts beside the first one's end.
        let broken = RecallMapBuilder.modeRuns([
            try segment("a", .road, from: 0, to: 0.01, minutes: (0, 10)),
            try segment("j1", nil, from: 0.01, to: 0.013, minutes: (10, 11)), try segment("j2", nil, from: 0.013, to: 0.0101, minutes: (11, 12)),
            try segment("b", .road, from: 0.0101, to: 0.02, minutes: (12, 20)),
        ])
        #expect(broken.map(\.segmentIDs) == [["a"], ["b"]])
    }
    @Test func routesDrawnSideBySideAreTheSameAsOneAtATime() throws {
        let start = ISO8601DateFormatter().date(from:"2026-06-14T20:00:00Z")!
        let trip = TravelTrip(id:UUID(),title:"여러 경로",start:start,end:start.addingTimeInterval(2 * 86400),timeZoneID:"Asia/Seoul",photoIDs:[],evidenceSourceIDs:[])
        let geometry = try [GeoCoordinate(latitude:10,longitude:20),GeoCoordinate(latitude:10.001,longitude:20.001)]
        func route(_ index: Int, broken: Bool = false) -> JournalRouteSource {
            let from = start.addingTimeInterval(Double(index) * 2_400)
            var parts = [JournalRoutePart(mode:"road",geometry:geometry,state:.inferred,notes:[])]
            if index % 3 == 0 { parts.append(JournalRoutePart(mode:"bus",geometry:nil,state:.unknown,notes:[])) }
            if index % 4 == 0 {
                parts.append(JournalRoutePart(mode:"rail",geometry:geometry,state:.unknown,notes:[],
                    interval:DateInterval(start:from,end:from.addingTimeInterval(60))))
            }
            return JournalRouteSource(kind:index % 2 == 0 ? .road : .transit,proposalID:UUID(),reviewID:UUID(),analysisID:UUID(),title:"경로 \(index)",
                start:from,end:broken ? from.addingTimeInterval(-1) : from.addingTimeInterval(index % 5 == 0 ? 10_000 : 600),parts:parts,
                sourceDigests:[:],observationIDs:[],attribution:"Synthetic source",licenseURL:nil,reason:"synthetic",notes:[])
        }
        let routes = (0..<60).map { route($0) }
        func drawn(_ snapshot: RecallMapSnapshot) -> [String] {
            snapshot.layers.map { "\($0.id) \($0.dayKey ?? "-") \($0.start) \($0.geometry.count) \($0.title)" }
                + snapshot.unknownSpans.map { "\($0.start) \($0.end) \($0.count)" } + snapshot.warnings
                + ["\(snapshot.gapCount) \(snapshot.unknownPartCount) \(snapshot.multiDayRouteCount)"]
        }
        let one = try RecallMapBuilder.build(trip:trip,observations:[],routes:routes,workers:1)
        let four = try RecallMapBuilder.build(trip:trip,observations:[],routes:routes,workers:4)
        #expect(one.layers.count >= 60 && drawn(one) == drawn(four))
        // A route that cannot be drawn fails the whole map either way, with the same error.
        var broken = routes; broken[45] = route(45, broken: true)
        let failures = [1, 4].map { workers in
            Result { try RecallMapBuilder.build(trip:trip,observations:[],routes:broken,workers:workers) }.map { _ in "" }.mapError { $0 as NSError }
        }
        #expect(failures[0] == failures[1])
        if case .success = failures[0] { Issue.record("a broken route drew a map") }
    }
    @Test func reviewedUnknownAndUntimedMultiDayGeometryRemainExplicit() throws {
        let start = ISO8601DateFormatter().date(from:"2026-06-14T23:58:00Z")!
        let trip = TravelTrip(id:UUID(),title:"밤 이동",start:start,end:start.addingTimeInterval(86400),timeZoneID:"UTC",photoIDs:[],evidenceSourceIDs:[])
        let geometry = try [GeoCoordinate(latitude:10,longitude:20),GeoCoordinate(latitude:10.001,longitude:20.001)]
        let route = JournalRouteSource(kind:.transit,proposalID:UUID(),reviewID:UUID(),analysisID:UUID(),title:"검토한 경로",
            start:start,end:start.addingTimeInterval(300),parts:[
                JournalRoutePart(mode:"rail",geometry:geometry,state:.inferred,notes:[]),
                JournalRoutePart(mode:"bus",geometry:geometry,state:.unknown,notes:["not a route"])
            ],sourceDigests:[:],observationIDs:[],attribution:"Synthetic source",licenseURL:"https://example.org/license",reason:"synthetic",notes:[])
        let result = try RecallMapBuilder.build(trip:trip,observations:[],routes:[route])
        #expect(result.layers.count == 1 && result.layers[0].dayKey == nil)
        #expect(result.layers[0].kind == .reviewedHypothesis && result.layers[0].attribution == "Synthetic source")
        #expect(result.unknownPartCount == 1 && result.multiDayRouteCount == 1)
        #expect(RecallMapPlayback.geometry(for:result.layers[0],asOf:start,observations:[:]) == nil)
    }
}
