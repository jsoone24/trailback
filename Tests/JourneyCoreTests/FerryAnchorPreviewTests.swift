import Foundation
#if canImport(PDFKit)
import PDFKit
#endif
import Testing
@testable import JourneyCore

struct FerryAnchorPreviewTests {
    @Test func manualFilePassageStopsAtTheObservationAndRejectsAChangedSource() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let s = try LibrarySession.create(at: f.library, title: "합성 항로 일부 검증")
        let track = f.root.appendingPathComponent("segment.gpx")
        try Data("""
        <gpx><trk><trkseg><trkpt lat="0" lon="0.0001"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="0.001" lon="0.008"><time>2026-06-14T00:05:00Z</time></trkpt>
        <trkpt lat="0.001" lon="0.012"><time>2026-06-14T00:09:00Z</time></trkpt></trkseg></trk></gpx>
        """.utf8).write(to: track)
        let record = try await s.importEvidence(at: track)
        let trip = try await s.saveTrip(title: "물 위의 기록", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(1800), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [record.id])
        let id = trip.trip.id
        _ = try await s.analyzeTrip(tripID: id)
        let w = try await s.tripWorkspace(tripID: id), pts = w.observations.sorted { $0.timestamp < $1.timestamp }
        let analysis = try #require(w.analysis?.id), days = try TripRecallDay.days(for: trip.trip)
        let source = f.root.appendingPathComponent("boat.osm")
        let xml = """
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0.001" lon="0.008"/>
        <node id="3" lat="0.001" lon="0.024"/>
        <way id="40"><nd ref="1"/><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/><tag k="duration" v="00:15"/></way></osm>
        """
        try Data(xml.utf8).write(to: source)
        let db = f.library.appendingPathComponent("Archive.sqlite"), before = try FileDigest.sha256(of: db)
        let scan = try await s.tryFerryFile(at: source, tripID: id, expectedAnalysisID: analysis, days: days)
        #expect(scan.previews.isEmpty)
        let view = try await s.tryFerryBetweenAnchors(at: source, expectedDigest: scan.digest, tripID: id,
            expectedAnalysisID: analysis, departureID: pts[0].id, arrivalID: pts[2].id)
        let path = try #require(view.paths.first(where: { $0.feasibleUnderProfile }))
        #expect(view.onlyPartOfMappedWay(path) && view.publishedSeconds(for: path) == nil)
        #expect(path.geometry.last.map { GeoMath.distance($0, pts[2].coordinate) < 2 } == true)
        #expect(try view.compareIntermediate(pts, path: path).interiorClose == 1)
        try Data((xml + "\n").utf8).write(to: source)
        await #expect(throws: KnowledgeError.self) {
            try await s.tryFerryBetweenAnchors(at: source, expectedDigest: scan.digest, tripID: id,
                expectedAnalysisID: analysis, departureID: pts[0].id, arrivalID: pts[2].id)
        }
        #expect(try FileDigest.sha256(of: db) == before)
    }

    @Test func timeConflictCanBeInspectedForExactIntervalButCannotBecomeARoute() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "합성 항로 시각 비교")
        let track = f.root.appendingPathComponent("track.gpx")
        try Data("""
        <gpx><trk><trkseg><trkpt lat="0" lon="0"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="0.003" lon="0.005"><time>2026-06-14T00:02:00Z</time></trkpt>
        <trkpt lat="0" lon="0.01"><time>2026-06-14T00:05:00Z</time></trkpt></trkseg></trk></gpx>
        """.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "강을 건넌 기록", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(2000), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let tid = trip.trip.id
        _ = try await library.analyzeTrip(tripID: tid)
        let workspace = try await library.tripWorkspace(tripID: tid)
        let aid = try #require(workspace.analysis?.id), day = try #require(try TripRecallDay.days(for: trip.trip).first)
        let line = f.root.appendingPathComponent("line.osm")
        try Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.01"/>
        <way id="3"><nd ref="1"/><nd ref="2"/><tag k="route" v="ferry"/><tag k="duration" v="00:20"/></way></osm>
        """.utf8).write(to: line)
        let dataset = try await library.importNetwork(at: line, origin: .synthetic, includeTransportWays: true)
        let db = f.library.appendingPathComponent("Archive.sqlite"), digest = try FileDigest.sha256(of: db)
        let pts = workspace.observations.sorted { $0.timestamp < $1.timestamp }
        let interval = DateInterval(start: pts[0].timestamp, end: pts[1].timestamp)
        #expect(try await library.discoverFerryAnchorPreviews(tripID: tid, expectedAnalysisID: aid, day: day).previews.isEmpty)
        let list = try await library.compareFerryPassages(tripID: tid, expectedAnalysisID: aid, day: day, covering: interval)
        #expect(list.passages.count == 1)
        let e = try #require(list.passages.first), path = try #require(e.paths.first)
        #expect(e.conflictsWithPublishedDuration(path) && e.covers(interval) && list.unavailable == 0)
        #expect(try e.compareIntermediate(pts, path: path).close == 0)
        let outside = DateInterval(start: pts[1].timestamp, end: pts[2].timestamp.addingTimeInterval(1))
        #expect(try await library.compareFerryPassages(tripID: tid, expectedAnalysisID: aid, day: day, covering: outside).passages.isEmpty)
        await #expect(throws: LibraryError.self) {
            try await library.saveFerryAnchorReview(tripID: tid, preview: e, pathID: path.id, allowWeakTransportGeometry: true)
        }
        #expect(try FileDigest.sha256(of: db) == digest)
        let external = try Database(url: db, create: false)
        try external.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed".utf8)), .text(dataset.id.uuidString)])
        let afterDamage = try await library.compareFerryPassages(tripID: tid, expectedAnalysisID: aid, day: day, covering: interval)
        #expect(afterDamage.passages.isEmpty && afterDamage.unavailable == 1)
    }

    @Test func unreadableReviewedFerryDoesNotHideOtherSavedCrossing() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Two crossings")
        let track = fixture.root.appendingPathComponent("Ferry.gpx")
        try Data("""
        <gpx><trk><trkseg><trkpt lat="0" lon="0"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="0.003" lon="0.005"><time>2026-06-14T00:04:00Z</time></trkpt>
        <trkpt lat="0" lon="0.01"><time>2026-06-14T00:10:00Z</time></trkpt>
        <trkpt lat="0" lon="0.01"><time>2026-06-14T00:12:00Z</time></trkpt>
        <trkpt lat="0" lon="0.005"><time>2026-06-14T00:17:00Z</time></trkpt>
        <trkpt lat="0" lon="0"><time>2026-06-14T00:22:00Z</time></trkpt></trkseg></trk></gpx>
        """.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Crossing both ways", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(1800), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let tripID = trip.trip.id
        _ = try await library.analyzeTrip(tripID: tripID)
        let points = try await library.tripWorkspace(tripID: tripID).observations.sorted { $0.timestamp < $1.timestamp }
        var reviews: [FerryAnchorReview] = []
        for index in 0..<2 {
            let file = fixture.root.appendingPathComponent("Ferry-\(index).osm")
            try Data("""
            <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.01"/>
            <way id="\(40 + index)"><nd ref="1"/><nd ref="2"/><tag k="route" v="ferry"/></way></osm>
            """.utf8).write(to: file)
            let source = try await library.importNetwork(at: file, origin: .synthetic, includeTransportWays: true)
            let preview = try await library.previewFerryBetweenAnchors(tripID: tripID,
                departureID: points[index * 3].id, arrivalID: points[index * 3 + 2].id, datasetID: source.id)
            let path = try #require(preview.paths.first { $0.feasibleUnderProfile })
            reviews.append(try await library.saveFerryAnchorReview(tripID: tripID, preview: preview, pathID: path.id))
        }
        let reopenedBeforeDamage = try LibrarySession.open(at: fixture.library)
        let archive = fixture.library.appendingPathComponent("Archive.sqlite")
        let beforeRead = try FileDigest.sha256(of: archive)
        for (i, review) in reviews.enumerated() {
            let layers = try await reopenedBeforeDamage.recallMapSnapshot(tripID: tripID).map.layers
            let layer = try #require(layers.first { $0.ferryAnchorReviewID == review.id })
            let linked = try #require(layer.displaying(dayKey: "selected").ferryAnchorReviewID)
            let result = try await reopenedBeforeDamage.savedFerryEvidence(tripID: tripID, reviewID: linked)
            #expect(result.comparison.records.map(\.id) == [points[i * 3 + 1].id])
            #expect(result.comparison.close == i)
            #expect(i == 0 ? (332...335).contains(result.comparison.maximumOffset ?? -1) : (result.comparison.maximumOffset ?? 99) < 1)
        }
        #expect(try FileDigest.sha256(of: archive) == beforeRead)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("broken".utf8)), .text(reviews[0].datasetID.uuidString)])
        let reopened = try LibrarySession.open(at: fixture.library)
        let map = try await reopened.recallMapSnapshot(tripID: tripID).map
        let surviving = map.layers.filter { $0.transportMode == TravelMode.ferry.rawValue }
        await #expect(throws: LibraryError.self) {
            try await reopened.savedFerryEvidence(tripID: tripID, reviewID: reviews[0].id)
        }
        #expect(try await reopened.savedFerryEvidence(tripID: tripID, reviewID: reviews[1].id).comparison.close == 1)
        #expect(surviving.count == 1 && surviving.first?.geometry == reviews[1].path.geometry)
        #expect(map.warnings.contains { $0.contains("확인된 다른 항로는 유지") })
        #expect(try await reopened.ferryAnchorReviewHistory(tripID: tripID).count == 2)
    }

#if canImport(PDFKit)
    @Test func departureDayDiscoversMidnightCrossingWithoutChangingEvidence() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored ferry anchors")
        let track = fixture.root.appendingPathComponent("Anchor.gpx")
        try Data("""
        <gpx><trk><trkseg>
        <trkpt lat="0" lon="0"><time>2026-06-13T23:55:00Z</time></trkpt>
        <trkpt lat="0.003" lon="0.005"><time>2026-06-13T23:59:00Z</time></trkpt>
        <trkpt lat="0" lon="0.01"><time>2026-06-14T00:05:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Authored crossing", start: TripTests.start.addingTimeInterval(-600),
            end: TripTests.start.addingTimeInterval(1800), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let tripID = trip.trip.id
        _ = try await library.analyzeTrip(tripID: tripID)
        let osm = fixture.root.appendingPathComponent("Ferry.osm")
        try Data("""
        <osm version="0.6">
        <node id="1" lat="0" lon="0"/><node id="2" lat="0.001" lon="0.005"/><node id="3" lat="0" lon="0.01"/>
        <way id="42"><nd ref="1"/><nd ref="2"/><tag k="route" v="ferry"/></way>
        <way id="43"><nd ref="2"/><nd ref="3"/><tag k="route" v="ferry"/></way>
        </osm>
        """.utf8).write(to: osm)
        let source = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
        let distant = fixture.root.appendingPathComponent("Distant-Ferry.osm")
        try Data("""
        <osm><node id="11" lat="1" lon="0"/><node id="12" lat="1" lon="0.01"/>
        <way id="51"><nd ref="11"/><nd ref="12"/><tag k="route" v="ferry"/></way></osm>
        """.utf8).write(to: distant)
        _ = try await library.importNetwork(at: distant, origin: .synthetic, includeTransportWays: true)
        let rail = fixture.root.appendingPathComponent("Nearby-Rail.osm")
        try Data("""
        <osm><node id="21" lat="0" lon="0"/><node id="22" lat="0" lon="0.01"/>
        <way id="61"><nd ref="21"/><nd ref="22"/><tag k="railway" v="rail"/></way></osm>
        """.utf8).write(to: rail)
        _ = try await library.importNetwork(at: rail, origin: .synthetic, includeTransportWays: true)
        let workspace = try await library.tripWorkspace(tripID: tripID)
        let points = workspace.observations.sorted { $0.timestamp < $1.timestamp }
        try #require(points.count == 3)
        let db = fixture.library.appendingPathComponent("Archive.sqlite")
        let before = try Data(contentsOf: db)
        let days = try TripRecallDay.days(for: workspace.revision.trip)
        try #require(days.count == 2)
        let day = days[0], arrivalDay = days[1]
        #expect(day.contains(points[0].timestamp) && arrivalDay.contains(points[2].timestamp))
        let analysisID = try #require(workspace.analysis?.id)
        let trial = try await library.tryFerryFile(at: osm, tripID: tripID, expectedAnalysisID: analysisID, days: [day])
        #expect(trial.digest == source.contentDigest)
        #expect(trial.previews.count == 1 && trial.previews.first?.departure.id == points[0].id)
        #expect(trial.previews.first?.source.id != source.id)
        #expect(try Data(contentsOf: db) == before)
        let discovered = try await library.discoverFerryAnchorPreviews(tripID: tripID, expectedAnalysisID: analysisID, day: day)
        #expect(discovered.checkedSourceCount == 2 && discovered.unavailableSourceCount == 0)
        #expect(discovered.previews.map(\.source.id) == [source.id])
        #expect(discovered.previews.first?.departure.id == points[0].id && discovered.previews.first?.arrival.id == points[2].id)
        let duplicate = try await library.discoverFerryAnchorPreviews(tripID: tripID, expectedAnalysisID: analysisID, day: arrivalDay)
        #expect(duplicate.previews.isEmpty)
        let outsideLookahead = TripRecallDay(id: "truncated", number: 1,
            interval: .init(start: day.interval.start.addingTimeInterval(-12_000), end: points[0].timestamp.addingTimeInterval(-5_401)))
        #expect(!FerryAnchorDiscovery.includesAnchor(points[0], departingOn: outsideLookahead))
        let retained = try await library.recallMapSnapshot(tripID: tripID).map
        #expect(retained.layers.allSatisfy { $0.transportMode != TravelMode.ferry.rawValue })
        let suggestions = try await library.suggestFerryAnchorPreviews(tripID: tripID,
            expectedAnalysisID: analysisID, day: day, datasetID: source.id)
        #expect(suggestions.count == 1)
        let suggested = try #require(suggestions.first)
        #expect(suggested.departure.id == points[0].id && suggested.arrival.id == points[2].id)
        #expect(suggested.interveningObservationCount == 1)
        #expect(suggested.paths.allSatisfy { $0.feasibleUnderProfile && Set($0.wayIDs) == [42, 43] })
        await #expect(throws: LibraryError.self) {
            try await library.suggestFerryAnchorPreviews(tripID: tripID, expectedAnalysisID: UUID(), day: day, datasetID: source.id)
        }
        #expect(try Data(contentsOf: db) == before)
        let preview = try await library.previewFerryBetweenAnchors(tripID: tripID,
            departureID: points[0].id, arrivalID: points[2].id, datasetID: source.id)
        let feasible = preview.paths.first { $0.feasibleUnderProfile }
        let path = try #require(feasible)
        #expect(preview.interveningObservationCount == 1)
        #expect(preview.source.contentDigest == source.contentDigest)
        #expect(Set(path.wayIDs) == [42, 43])
        #expect(path.geometry.contains(try GeoCoordinate(latitude: 0.001, longitude: 0.005)))
        #expect(!path.geometry.contains(points[1].coordinate))
        let comparison = try preview.compareIntermediate(points, path: path)
        #expect(comparison.compared == 1 && comparison.close == 0 && comparison.skipped == 0)
        #expect((220...225).contains(comparison.maximumOffset ?? 0))
        let compared = try #require(comparison.records.first)
        #expect(compared.coordinate == points[1].coordinate && compared.origin == points[1].origin)
        #expect(!path.geometry.contains(compared.coordinate))
        #expect(preview.covers(.init(start: points[1].timestamp, end: points[2].timestamp)))
        #expect(!preview.covers(.init(start: points[1].timestamp, end: points[2].timestamp.addingTimeInterval(1))))
        #expect(!preview.covers(.init(start: points[2].timestamp, duration: 0)))
        let unmatched = try await library.previewFerryBetweenAnchors(tripID: tripID,
            departureID: points[0].id, arrivalID: points[1].id, datasetID: source.id)
        #expect(unmatched.paths.isEmpty && unmatched.failure != nil)
        await #expect(throws: LibraryError.self) {
            try await library.previewFerryBetweenAnchors(tripID: tripID,
                departureID: points[2].id, arrivalID: points[0].id, datasetID: source.id)
        }
        #expect(try Data(contentsOf: db) == before)
        #expect(try await library.tripWorkspace(tripID: tripID).observations == workspace.observations)
        await #expect(throws: LibraryError.self) {
            try await library.saveFerryAnchorReview(tripID: tripID, preview: preview, pathID: UUID())
        }
        #expect(try Data(contentsOf: db) == before)
        let suggestedPath = try #require(suggested.paths.first)
        let review = try await library.saveFerryAnchorReview(tripID: tripID, preview: suggested, pathID: suggestedPath.id)
        let reopened = try LibrarySession.open(at: fixture.library)
        let map = try await reopened.recallMapSnapshot(tripID: tripID)
        let layers = map.map.layers.filter { $0.id == "review:\(review.id.uuidString):0" }
        #expect(layers.count == 1)
        let layer = try #require(layers.first)
        #expect(layer.kind == .reviewedHypothesis && layer.geometry == suggestedPath.geometry)
        #expect(layer.dayKey == nil)
        #expect(layer.observationIDs == [points[0].id, points[2].id])
        let mapScope = RecallMapDayScope(days: [day], included: [day.id])
        let emptyScope = RecallMapDayScope(days: [day], included: [])
        #expect(map.map.reviewedTransportLayers(in: mapScope).map(\.id) == [layer.id])
        #expect(map.map.reviewedTransportLayers(in: emptyScope).isEmpty)
        #expect(try await reopened.tripWorkspace(tripID: tripID).observations == workspace.observations)
        let journal = try await reopened.startJournalDay(tripID: tripID, day: "2026-06-14")
        let route = try #require(journal.revision.sources.routes?.first { $0.reviewID == review.id })
        #expect(route.parts.first?.state == .inferred && route.parts.first?.geometry == suggestedPath.geometry)
        #expect(route.sourceDigests[source.id.uuidString] == source.contentDigest)
        let book = try await reopened.prepareBook(tripID: tripID, journalIDs: [journal.day.id],
            title: "합성 페리 기록", layout: .journal, includesMap: true)
        let pdf = try await reopened.renderBook(book, fontDirectory: BookExportTests().fonts)
        let text = try #require(PDFDocument(data: pdf.data)?.string)
        // The map draws the crossing; the page names no route by its working title, and credits its data
        // only under a licence that asks for it.
        #expect(!text.contains("항로 후보"))
        #expect(text.contains(source.attribution) == (route.licenseURL?.isEmpty == false))
        #expect(!text.contains("확정 아님") && !text.contains("검토:"))
        try await reopened.retractFerryAnchorReview(tripID: tripID, id: review.id)
        await #expect(throws: LibraryError.self) {
            try await reopened.savedFerryEvidence(tripID: tripID, reviewID: review.id)
        }
        let after = try await reopened.recallMapSnapshot(tripID: tripID)
        #expect(!after.map.layers.contains { $0.id == layer.id })
        #expect(after.map.reviewedTransportLayers(in: mapScope).isEmpty)
        let currentRoutes = try await reopened.journalRoutes(workspace: workspace,
            interval: DateInterval(start: TripTests.start, duration: 1800))
        #expect(!currentRoutes.contains { $0.reviewID == review.id })
        let history = try await reopened.ferryAnchorReviewHistory(tripID: tripID)
        #expect(history.count == 2 && history.last?.supersedesID == review.id)
    }
#endif
}
