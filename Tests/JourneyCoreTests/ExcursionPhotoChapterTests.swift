import Foundation
import Testing
@testable import JourneyCore

struct ExcursionPhotoChapterTests {
    @Test func offlinePhotosUsedToCompareTheLineBecomeAChapterButAttachedTicketDoesNot() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        for (i, time) in ["10:00:00","10:01:10","10:03:00","10:04:50"].enumerated() {
            _ = try helper.photo(f, "Port-\(i).jpg", time: "2026:06:14 " + time, coordinate: (1,1+Double(i)*0.006))
        }
        _ = try helper.photo(f, "Ticket.jpg", time: "2026:06:14 09:15:00", coordinate: nil)
        let (s, rev) = try await helper.trip(f), id = rev.trip.id
        _ = try await s.analyzeTrip(tripID: id, includePhotoGPS: true)
        let nodes = (0..<4).map { "<node id='\($0+1)' lat='1' lon='\(1+Double($0)*0.006)'/>" }.joined()
        let file = f.root.appendingPathComponent("Route.osm")
        try Data(("<osm>" + nodes + "<way id='11'><nd ref='1'/><nd ref='2'/><nd ref='3'/><nd ref='4'/><tag k='attraction' v='boat_ride'/><tag k='name' v='항구 일주'/></way></osm>").utf8).write(to: file)
        _ = try await s.importNetwork(at: file, origin: .synthetic, includeTransportWays: true)
        let w = try await s.tripWorkspace(tripID: id), day = try #require(TripRecallDay.days(for: rev.trip).first)
        let row = try #require(try await s.dayExcursionPassages(workspace: w, day: day).first)
        let ticket = try #require(try await s.snapshot().photos.first { $0.filename == "Ticket.jpg" })
        let reviewed = try await s.saveExcursion(workspace: w, row: row, expected: nil, photo: ticket)
        try FileManager.default.moveItem(at: f.source, to: f.root.appendingPathComponent("Disconnected"))
        let opened = try LibrarySession.open(at: f.library)
        let view = try await opened.recallMapSnapshot(tripID: id)
        let contexts = try RecallPhotoEpisodeContext.sources(in: w, reviews: [], reviewedMap: view)
        let chapter = try #require(contexts.first { $0.basis == .reviewedExcursion })
        let expected = Set(w.observations.filter { reviewed.route.observationIDs.contains($0.id) }.compactMap(\.recallPhotoID))
        #expect(expected.count >= 2 && !expected.contains(ticket.id))
        #expect(chapter.memberPhotoIDs == expected && chapter.reviewID == reviewed.route.id)
        let episodes = try RecallPhotoEpisodes.groups(w.photos, timeZoneID: "UTC", contexts: contexts)
        #expect(Set(episodes.filter { $0.context?.id == chapter.id }.flatMap { $0.photos.map(\.id) }) == expected)
        let journal = try await opened.startJournalDay(tripID: id, day: day.id)
        let notebook = try JournalNotebook(revision: journal.revision)
        let cell = try #require(notebook.cells.first { $0.routeIDs.contains(reviewed.route.id) })
        #expect(cell.title == "항구 일주 · 유람선 후보" && Set(cell.photoIDs) == expected && cell.kind == .event)
        #expect(notebook.photoIDs.count == 5 && notebook.photoIDs.contains(ticket.id))
        var edited = notebook
        try edited.insert(.init(kind: .note, text: "부두에서 쓴 메모"), at: 0)
        _ = try await opened.saveJournalNotebook(journalID: journal.day.id, expectedRevisionID: journal.revision.id, title: "직접 쓴 하루", notebook: edited)
        try await opened.withdrawExcursion(workspace: w, review: reviewed)
        let final = try LibrarySession.open(at: f.library)
        #expect(try await final.journalWorkspace(journalID: journal.day.id).revision.cells == edited.cells)
        #expect(try RecallPhotoEpisodeContext.sources(in: w, reviews: [], reviewedMap: try await final.recallMapSnapshot(tripID: id)).isEmpty)
    }

    @Test func sharedEndpointHasNoSingleBoatAndManualPlaceWins() throws {
        let t = RecallPhotoContextTests(), boundary = try t.photo(50, longitude: 0)
        func leg(_ a: TimeInterval, _ b: TimeInterval) -> RecallPhotoEpisodeContext {
            let id = UUID()
            return .init(id: id, sourceID: id, reviewID: id, basis: .reviewedExcursion, title: "후보",
                         start: t.start.addingTimeInterval(a), end: t.start.addingTimeInterval(b), coordinate: nil,
                         radiusMeters: 0, mode: .unknown, sourcePath: "synthetic", memberPhotoIDs: [boundary.id])
        }
        let a = leg(0,50), b = leg(50,100)
        for c in [a,b] { #expect(try RecallPhotoContextIndex([c]).context(for: boundary)?.id == c.id) }
        #expect(try RecallPhotoContextIndex([b,a]).context(for: boundary) == nil)
        #expect(try RecallPhotoContextIndex([a]).context(for: t.photo(50, longitude: 0)) == nil)
        let manual = try t.context("부두 식당", basis: .reviewedVisit)
        #expect(try RecallPhotoContextIndex([a,b,manual]).context(for: boundary)?.id == manual.id)
    }
}
