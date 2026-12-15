import Foundation
import Testing
@testable import JourneyCore

struct ExcursionReviewTests {
    @Test func explicitlySelectedOperatorSurvivesReopenAndStaleChangesCannotReplaceIt() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "Cruise")
        let track = f.root.appendingPathComponent("Track.gpx"), network = f.root.appendingPathComponent("Two lines.osm")
        let coords = ["0", "0.006", "0.012", "0.018"], times = ["00:00:00","00:01:10","00:03:00","00:04:50"]
        let points = zip(coords,times).map { "<trkpt lat='0' lon='\($0)'><time>2026-06-14T\($1)Z</time></trkpt>" }.joined()
        try Data(("<gpx><trk><trkseg>" + points + "</trkseg></trk></gpx>").utf8).write(to: track)
        let nodes = coords.enumerated().map { "<node id='\($0.offset+1)' lat='0' lon='\($0.element)'/>" }.joined()
        let ways = [10,20].map { "<way id='\($0)'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><tag k='attraction' v='boat_ride'/><tag k='name' v='Boat \($0)'/></way>" }.joined()
        try Data(("<osm>" + nodes + ways + "</osm>").utf8).write(to: network)
        let file = try f.photo("예약표.jpg", includeGPS: false)
        _ = try await s.reference(folder: f.source, minimumAge: 0)
        let photo = try #require(try await s.snapshot().photos.first)
        let e = try await s.importEvidence(at: track)
        _ = try await s.importNetwork(at: network, origin: .synthetic, includeTransportWays: true)
        let trip = try await s.saveTrip(title: "Two lines", start: TripTests.start, end: TripTests.start.addingTimeInterval(86400),
                                        timeZoneID: "UTC", photoIDs: [photo.id], evidenceSourceIDs: [e.id]).trip
        _ = try await s.analyzeTrip(tripID: trip.id)
        let w = try await s.tripWorkspace(tripID: trip.id), day = try #require(TripRecallDay.days(for: trip).first)
        let rows = try await s.dayExcursionPassages(workspace: w, day: day)
        let a = try #require(rows.first { $0.passage.wayID == 10 }), b = try #require(rows.first { $0.passage.wayID == 20 })
        #expect(try await s.dayExcursionPassages(workspace: w, day: day, movementID: UUID()).isEmpty)
        #expect(try await s.dayExcursionPassages(workspace: w, day: day, movementID: b.movementID).map(\.id) == rows.filter { $0.movementID == b.movementID }.map(\.id))
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        let src = a.passage.source.id.uuidString
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("<osm/>".utf8)), .text(src)])
        await #expect(throws: LibraryError.self) { try await s.dayExcursionPassages(workspace: w, day: day, movementID: a.movementID) }
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(try Data(contentsOf: network)), .text(src)])
        let cap = try await s.captureKnowledge(title: "합성 승선권", text: "예약만 확인")
        let initial = try #require(try await s.knowledgeSnapshot().items().first?.revision)
        let ticket = try await s.reviseKnowledge(itemID: cap.id, expectedRevisionID: initial.id, title: cap.originalTitle, notes: "", classification: .planned, tripID: trip.id, reason: "여행에 연결")
        await #expect(throws: KnowledgeError.self) { try await s.saveExcursion(workspace: w, row: a, expected: nil, material: initial) }
        let first = try await s.saveExcursion(workspace: w, row: a, expected: nil, material: ticket)
        #expect(first.knowledgeRevisionID == ticket.id)
        let again = try LibrarySession.open(at: f.library)
        await #expect(throws: KnowledgeError.self) { try await again.saveExcursion(workspace: w, row: b, expected: nil) }
        let second = try await again.saveExcursion(workspace: w, row: b, expected: first.id, material: ticket)
        await #expect(throws: KnowledgeError.self) { try await s.withdrawExcursion(workspace: w, review: first) }
        let layer = try await s.recallMapSnapshot(tripID: trip.id).map.layers
        #expect(layer.contains { $0.id == "review:\(second.id):0" })
        #expect(!layer.contains { $0.id == "review:\(first.id):0" })
        let journal = try await s.startJournalDay(tripID: trip.id, day: "2026-06-14")
        #expect(journal.revision.sources.routes?.first?.parts.first?.geometry == b.passage.geometry)
        let later = try await again.reviseKnowledge(itemID: cap.id, expectedRevisionID: ticket.id, title: "변경된 예약", notes: "다음 회차", classification: .planned, tripID: trip.id, reason: "시간 변경")
        let sources = try await s.knowledgeSnapshot()
        #expect(sources.excursionMaterial(revisionID: ticket.id, tripID: trip.id)?.revision.title == ticket.title)
        #expect(sources.excursionMaterial(revisionID: ticket.id, tripID: UUID()) == nil)
        await #expect(throws: KnowledgeError.self) {
            try await s.amendExcursionEvidence(workspace: w, row: a, expected: second.id, photo: .select(photo), material: .keep)
        }
        let updated = try await s.amendExcursionEvidence(workspace: w, row: b, expected: second.id, photo: .select(photo), material: .keep)
        #expect(updated.id != second.id && updated.route.id == second.route.id && updated.route.parts.first?.geometry == second.route.parts.first?.geometry)
        #expect(updated.knowledgeRevisionID == ticket.id && updated.photoID == photo.id && updated.route.sourceDigests[photo.id.uuidString] == photo.contentDigest)
        #expect(updated.route.notes.contains { $0.contains(ticket.title) } && !updated.route.notes.contains { $0.contains(later.title) })
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.excursionReviews(workspace: w)[b.movementID]?.id == updated.id)
        let l = try #require(try await reopened.recallMapSnapshot(tripID: trip.id).map.layers.first { $0.excursionRouteID == second.id })
        #expect(l.displaying(dayKey: nil).excursionRouteID == l.excursionRouteID)
        let original = try await reopened.journalWorkspace(journalID: journal.day.id)
        #expect(original.revision.id == journal.revision.id && original.revision.sources.routes?.first == second.route && original.isSourceStale)
        await #expect(throws: KnowledgeError.self) {
            try await reopened.amendExcursionEvidence(workspace: w, row: b, expected: second.id, photo: .remove, material: .remove)
        }
        let changed = try await again.amendExcursionEvidence(workspace: w, row: b, expected: updated.id, photo: .keep, material: .select(later))
        #expect(changed.photoID == photo.id && changed.knowledgeRevisionID == later.id && changed.route.id == second.id)
        let cleared = try await reopened.amendExcursionEvidence(workspace: w, row: b, expected: changed.id, photo: .remove, material: .keep)
        #expect(cleared.photoID == nil && cleared.route.sourceDigests[photo.id.uuidString] == nil && cleared.knowledgeRevisionID == later.id)
        #expect(try FileDigest.sha256(Data(contentsOf: file)) == photo.contentDigest)
        try await s.withdrawExcursion(workspace: w, review: cleared)
        #expect(try await again.recallMapSnapshot(tripID: trip.id).map.layers.allSatisfy { $0.id != "review:\(second.id):0" })
        #expect(try await again.journalWorkspace(journalID: journal.day.id).revision.id == journal.revision.id)
    }
}
