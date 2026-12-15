import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct OvernightRoadPreviewTests {
    @Test @MainActor func backgroundLoadsBothSidesOfMidnightAndReusesTheirCandidates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-midnight-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Synthetic.journeylibrary")
        let session = try LibrarySession.create(at: url, title: "자정 도보 경로 검증")
        func file(_ name: String, _ text: String) throws -> URL {
            let u = root.appendingPathComponent(name)
            try Data(text.utf8).write(to: u); return u
        }
        let stamps = ["2026-06-15T23:54:00Z", "2026-06-15T23:58:00Z", "2026-06-16T00:02:00Z", "2026-06-16T00:06:00Z"]
        let locations = [(0.0,0.0),(0.002,0.0),(0.002,0.002),(0.004,0.002)]
        let nodes = locations.enumerated().map { "<node id='\($0.offset+1)' lat='\($0.element.0)' lon='\($0.element.1)'/>" }.joined()
        let track = zip(stamps,locations).map { "<trkpt lat='\($1.0)' lon='\($1.1)'><time>\($0)</time></trkpt>" }.joined()
        let evidence = try await session.importEvidence(at: file("Overnight.gpx","<gpx><trk><trkseg>\(track)</trkseg></trk></gpx>"))
        let start = try #require(ISO8601DateFormatter().date(from: "2026-06-14T00:00:00Z"))
        let trip = try await session.saveTrip(title: "야간 산책", start: start, end: start.addingTimeInterval(3 * 86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let analysis = try await session.analyzeTrip(tripID: trip.trip.id)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 4 })
        func way(_ id: Int, _ refs: [Int]) -> String {
            "<way id='\(id)'>" + refs.map { "<nd ref='\($0)'/>" }.joined() + "<tag k='highway' v='residential'/></way>"
        }
        // A local file trial must obey the same day boundaries, also during playback.
        let joinedFile = try file("Joined.osm", "<osm>"+nodes+way(10,[1,2,3,4])+"</osm>")
        let civilDays = try TripRecallDay.days(for: trip.trip)
        let preview = try await session.previewRecallRoadSource(at: joinedFile, tripID: trip.trip.id,
            analysisID: analysis.id, day: civilDays[1], retrying: movement.id)
        let fileSelection = try #require(RoadFileMapSelection(preview: preview, movement: movement, mode: .walking, revision: analysis.tripRevisionID))
        let fullScope = RecallMapDayScope(days: civilDays, included: nil)
        let complete = try #require(fileSelection.visible(in: fullScope, through: nil).only)
        #expect(complete.anchors.count == 4 && complete.geometry.count == 4)
        let midnight = civilDays[2].interval.start
        let prefix = try #require(fileSelection.visible(in: fullScope, through: midnight).only)
        let suffix = try #require(fileSelection.visible(in: .init(days: civilDays, included: [civilDays[2].id]), through: nil).only)
        #expect(prefix.geometry == Array(complete.geometry.prefix(2)) && prefix.anchors.count == 2)
        #expect(suffix.geometry == Array(complete.geometry.suffix(2)) && suffix.anchors.count == 2)
        #expect(prefix.end < suffix.start && prefix.selection == nil && suffix.selection == nil)
        let broken = try await session.importNetwork(at: file("Separate.osm", "<osm>"+nodes+way(1,[1,2])+way(2,[3,4])+"</osm>"), origin: .synthetic)
        _ = try await session.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: broken.id, mode: .walking)
        _ = try await session.importNetwork(at: joinedFile, origin: .synthetic)
        let archive = url.appendingPathComponent("Archive.sqlite")
        let before = try FileDigest.sha256(of: archive)
        let days = try TripRecallDay.days(for: trip.trip)
        try #require(days.count == 3)
        let scope = RecallRoadPreviewStore.Scope(session: ObjectIdentifier(session), trip: trip.trip.id,
            revision: analysis.tripRevisionID, analysis: analysis.id, generation: 1)
        let store = RecallRoadPreviewStore()
        func select(_ index: Int) async {
            await store.load(.init(scope: scope, day: days[index], overviewDays: days, change: store.change), session: session)
        }
        // Start on an empty day: neither midnight portion should require clicking its day first.
        await select(0)
        func lines(_ included: [Int], overview: Bool) -> [RecallDayRoadPreview.Line] {
            store.lines(in: scope, including: Set(included.map { days[$0].id }), overview: overview ? days : nil)
                .filter { $0.mode == .walking && $0.id.movement == movement.id }
        }
        let all = try #require(lines([0,1,2], overview: true).only)
        #expect(all.spansDays && all.geometry.count == 4 && all.attachments.count == 2)
        let left = try #require(lines([1], overview: true).only), right = try #require(lines([2], overview: false).only)
        #expect(left.geometry == Array(all.geometry.prefix(2)) && right.geometry == Array(all.geometry.suffix(2)))
        #expect(left.end < right.start && left.attachments.count == 2 && right.attachments.count == 2)
        #expect(lines([0,2], overview: true).map(\.id) == [right.id])
        store.display(.driving, for: days[2].id)
        #expect(lines([0,1,2], overview: true).map(\.id) == [left.id])
        store.display(nil, for: days[2].id)
        await select(2); await select(1)
        #expect(lines([1], overview: false).first?.resultID == left.resultID)
        #expect(lines([2], overview: false).first?.resultID == right.resultID)
        #expect(try FileDigest.sha256(of: archive) == before)
    }

    @Test func nestedIntervalsAndExactBoundariesDoNotLoseOrDuplicateDays() {
        func time(_ value: Int) -> Date { Date(timeIntervalSince1970: Double(value)) }
        func day(_ start: Int) -> TripRecallDay { .init(id: String(start), number: 1, interval: .init(start: time(start), duration: 10)) }
        func row(_ a: Int, _ b: Int, fresh: Bool) -> RecallRouteCoverage {
            var record = RecallRouteCoverage(id: UUID(), start: time(a), end: time(b), kind: .movement,
                state: fresh ? .notCalculated : .calculationFailed, detail: "", availableDatasetIDs: [UUID()], proposalID: nil)
            record.canPreviewPartialExtract = true; return record
        }
        let index = RecallRoadOverviewIndex(records: [row(0,25,fresh:false),row(8,9,fresh:false),row(20,20,fresh:true)])
        #expect(index.priority(day(10)) == 1 && index.priority(day(20)) == 0 && index.priority(day(25)) == nil)
        let nonadjacent = RecallMapDayScope(days: [day(30),day(10),day(0)], included: nil)
        #expect(nonadjacent.covers(start: time(4), end: time(20)))
        #expect(!nonadjacent.covers(start: time(4), end: time(34)))
    }
}
private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
