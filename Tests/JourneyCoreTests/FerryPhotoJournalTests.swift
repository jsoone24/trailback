import Foundation
import Testing
@testable import JourneyCore
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct FerryPhotoJournalTests {
    private func setup(_ fixture: ArchiveFixture) async throws -> (LibrarySession, UUID, UUID, TripWorkspace, [TrackObservation]) {
        let base = fixture.root, src = fixture.source
        let library = try LibrarySession.create(at: base.appendingPathComponent("Ferry.journeylibrary"), title: "합성 페리 왕복 검증")
        let rows = [("A-start",0,0.0,0.00002),("Outbound-photo",4,0.003,0.005),("A-end",10,0.0,0.01),
                    ("B-start",12,0.0,0.01),("Return-photo",17,0.0,0.005),("B-end",22,0.0,0.00002)]
        for (name, minute, lat, lon) in rows {
            let file=src.appendingPathComponent(name+".jpg")
            let ctx=CGContext(data:nil,width:40,height:40,bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(red:CGFloat(minute)/25,green:0.55,blue:0.4,alpha:1));ctx.fill(CGRect(x:0,y:0,width:40,height:40))
            let dest=CGImageDestinationCreateWithURL(file as CFURL,UTType.jpeg.identifier as CFString,1,nil)!
            let meta:[CFString:Any]=[kCGImagePropertyExifDictionary:[kCGImagePropertyExifDateTimeOriginal as String:String(format:"2026:06:14 10:%02d:00",minute),"OffsetTimeOriginal":"+00:00"],kCGImagePropertyGPSDictionary:[kCGImagePropertyGPSLatitude:lat,kCGImagePropertyGPSLatitudeRef:"N",kCGImagePropertyGPSLongitude:lon,kCGImagePropertyGPSLongitudeRef:"E"]]
            CGImageDestinationAddImage(dest,ctx.makeImage()!,meta as CFDictionary);try #require(CGImageDestinationFinalize(dest))
        }
        _=try await library.reference(folder:src,minimumAge:0)
        let photos=try await library.snapshot().photos; try #require(photos.count == 6)
        let start=ISO8601DateFormatter().date(from:"2026-06-14T00:00:00Z")!
        let trip=try await library.saveTrip(title:"합성 왕복 항로",start:start,end:start.addingTimeInterval(86400),timeZoneID:"UTC",photoIDs:photos.map(\.id),evidenceSourceIDs:[]).trip.id
        _=try await library.analyzeTrip(tripID:trip,includePhotoGPS:true)
        let w=try await library.tripWorkspace(tripID:trip), pts=w.observations.sorted{$0.timestamp<$1.timestamp}
        try #require(pts.count == 6)
        let file=base.appendingPathComponent("Harbor.osm")
        try Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.01"/><way id="36"><nd ref="1"/><nd ref="2"/><tag k="route" v="ferry"/></way></osm>
        """.utf8).write(to:file)
        let network=try await library.importNetwork(at:file,origin:.synthetic,includeTransportWays:true)
        return (library, trip, network.id, w, pts)
    }
    private func saveCrossings(_ library: LibrarySession, _ trip: UUID, _ datasetID: UUID, _ pts: [TrackObservation]) async throws {
        for i in [0,3] {
            let preview=try await library.previewFerryBetweenAnchors(tripID:trip,departureID:pts[i].id,arrivalID:pts[i+2].id,datasetID:datasetID)
            guard let path=preview.paths.first(where:{$0.feasibleUnderProfile}) else { throw CocoaError(.fileReadCorruptFile) }
            _=try await library.saveFerryAnchorReview(tripID:trip,preview:preview,pathID:path.id)
        }
    }
    @Test func lateRoutesOnlyAttachToChosenAuthoredCellsAndRejectStaleSelections() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (lib, trip, dataset, _, pts) = try await setup(f)
        let page = try await lib.startJournalDay(tripID: trip, day: "2026-06-14")
        let ids = pts.compactMap(\.recallPhotoID)
        let out = JournalCell(kind: .photoGroup, title: "출발 때 찍은 사진", text: "내가 적은 출발 메모", photoIDs: [ids[1], ids[0]], coverPhotoID: ids[0])
        let back = JournalCell(kind: .photoGroup, title: "돌아오는 길", text: "돌아올 때의 기억", photoIDs: [ids[4]], coverPhotoID: ids[4])
        let note = JournalCell(kind: .note, text: "사이에 직접 넣은 메모")
        let notebook = try JournalNotebook(cells: [back, note, out])
        let written = try await lib.saveJournalNotebook(journalID: page.day.id, expectedRevisionID: page.revision.id, title: "직접 쓴 하루", notebook: notebook)
        try await saveCrossings(lib, trip, dataset, pts)
        let preview = try await lib.previewJournalSourceRefresh(journalID: page.day.id)
        try #require(preview.routeAttachments.count == 2)
        let first = try #require(preview.routeAttachments[0].targets.first)
        let second = try #require(preview.routeAttachments[1].targets.first)
        #expect(first.id.cellID == out.id && first.blockNumber == 3 && second.id.cellID == back.id && second.blockNumber == 1)
        #expect(first.matchingPhotoCount == 1 && second.matchingPhotoCount == 1)
        let wrong = JournalRouteAttachment(routeID: first.id.routeID, cellID: back.id)
        await #expect(throws: JournalError.self) {
            try await lib.refreshJournalSources(journalID: page.day.id, expectedRevisionID: written.id,
                expectedSourceSignature: preview.sourceSignature, linking: [wrong])
        }
        #expect(try await lib.journalWorkspace(journalID: page.day.id).revision.id == written.id)
        let saved = try await lib.refreshJournalSources(journalID: page.day.id, expectedRevisionID: written.id,
            expectedSourceSignature: preview.sourceSignature, linking: [second.id])
        var expected = back; expected.routeIDs = [second.id.routeID]
        let reopened = try LibrarySession.open(at: f.root.appendingPathComponent("Ferry.journeylibrary"))
        #expect(try await reopened.journalWorkspace(journalID: page.day.id).revision.cells == [expected, note, out])
        let remaining = try await reopened.previewJournalSourceRefresh(journalID: page.day.id)
        #expect(remaining.routeAttachments.map(\.id) == [first.id.routeID])
        try await reopened.retractFerryAnchorReview(tripID: trip, id: first.id.routeID)
        await #expect(throws: JournalError.self) {
            try await reopened.refreshJournalSources(journalID: page.day.id, expectedRevisionID: saved.id,
                expectedSourceSignature: remaining.sourceSignature, linking: [first.id])
        }
        #expect(try await reopened.journalWorkspace(journalID: page.day.id).revision.id == saved.id)
    }
    @Test func roundTripSeparatesPhotosAndRetractionPreservesHumanJournal() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let base = fixture.root
        let (library, trip, dataset, w, pts) = try await setup(fixture)
        try await saveCrossings(library, trip, dataset, pts)
        let reopened=try LibrarySession.open(at:base.appendingPathComponent("Ferry.journeylibrary"))
        let map=try await reopened.recallMapSnapshot(tripID:trip)
        let reviews = map.map.layers.filter { $0.ferryPhotoWindow != nil }.sorted { $0.start < $1.start }
        try #require(reviews.count == 2)
        let contexts = try RecallPhotoEpisodeContext.sources(in: w, reviews: [], reviewedMap: map)
        let episodes = try RecallPhotoEpisodes.groups(w.photos, timeZoneID: "UTC", contexts: contexts)
        let crossingIDs = [pts[1].recallPhotoID!, pts[4].recallPhotoID!]
        #expect(episodes.filter { $0.context?.basis == .reviewedFerryWindow }.map { $0.photos.map(\.id) } == crossingIDs.map { [$0] })
        let stale = RecallMapWorkspace(tripRevisionID: UUID(), analysisID: map.analysisID, map: map.map)
        #expect(try RecallPhotoEpisodeContext.sources(in: w, reviews: [], reviewedMap: stale).isEmpty)
        let page = try await reopened.startJournalDay(tripID: trip, day: "2026-06-14")
        var notebook = try JournalNotebook(revision: page.revision)
        #expect(notebook.photoIDs == pts.compactMap(\.recallPhotoID))
        let crossings = notebook.cells.filter { !$0.routeIDs.isEmpty }
        try #require(crossings.count == 2)
        #expect(crossings.map(\.photoIDs) == crossingIDs.map { [$0] })
        #expect(crossings.map(\.routeIDs) == reviews.map { [$0.ferryAnchorReviewID!] })
        let note = JournalCell(kind: .note, text: "직접 남긴 메모")
        try notebook.insert(note, at: 1)
        try notebook.movePhotos([crossingIDs[0]], to: crossings[1].id)
        _ = try await reopened.saveJournalNotebook(journalID: page.day.id, expectedRevisionID: page.revision.id,
            title: page.revision.title, notebook: notebook)
        try await reopened.retractFerryAnchorReview(tripID: trip, id: reviews[0].ferryAnchorReviewID!)
        let again = try LibrarySession.open(at: base.appendingPathComponent("Ferry.journeylibrary"))
        let current = try await again.recallMapSnapshot(tripID: trip)
        let currentContexts = try RecallPhotoEpisodeContext.sources(in: w, reviews: [], reviewedMap: current)
        #expect(currentContexts.map(\.reviewID) == [reviews[1].ferryAnchorReviewID])
        #expect(try await again.journalWorkspace(journalID: page.day.id).revision.cells == notebook.cells)
    }
    @Test func newJournalKeepsNamedVisitsApartWithoutAnyFerryAndLeavesMemoEmpty() throws {
        let start = Date(timeIntervalSince1970: 10000)
        let pin = try GeoCoordinate(latitude: 0, longitude: 0)
        let anchor = try ManualPhotoAnchor(placeName: "부두 카페", coordinate: pin, radiusMeters: nil, reason: "직접 지정", originalSHA256: nil)
        let photos = [anchor, nil, anchor].enumerated().map { i, place in
            TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(Double(i)*60), coordinate: pin,
                locationBasis: place == nil ? .embedded : .humanAnchor, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: place)
        }
        let sources = JournalSources(version: "test", tripRevisionID: UUID(), tripTitle: "Harbor", photos: photos, knowledge: [], visits: [], routes: [])
        let candidate = try JournalNotebook.episodeStarter(sources: sources, zoneID: "UTC", otherContexts: [])
        let notebook = try #require(candidate)
        // Photo blocks are named by the day's local clock (10000 s after the epoch is 02:46 UTC), not by place.
        #expect(notebook.cells.map(\.title) == ["02:46", "02:47", "02:48"])
        #expect(notebook.cells.allSatisfy { $0.isItineraryPhotos })
        #expect(notebook.photoIDs == photos.map(\.id))
        #expect(notebook.cells.allSatisfy { $0.text.isEmpty })
    }
    @Test func crossingRequiresUniqueObservedMembershipAndRespectsPlace() throws {
        let start = Date(timeIntervalSince1970: 10000), id = UUID()
        let place = try GeoCoordinate(latitude: 0, longitude: 0)
        let anchor = try ManualPhotoAnchor(placeName: "부두 카페", coordinate: place, radiusMeters: nil, reason: "직접 지정", originalSHA256: nil)
        func photo(_ seconds: Double, _ location: TripPhotoMoment.LocationBasis = .embedded, manual: ManualPhotoAnchor? = nil) -> TripPhotoMoment {
            .init(photoID: id, time: start.addingTimeInterval(seconds), coordinate: location == .unknown ? nil : place,
                locationBasis: location, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: manual)
        }
        let window = FerryPhotoWindow(datasetID: UUID(), photoIDs: [id])
        func context() -> RecallPhotoEpisodeContext { window.context(reviewID: UUID(), start: start, end: start.addingTimeInterval(60), attribution: "Synthetic") }
        let index = try RecallPhotoContextIndex([context()])
        #expect(try index.context(for: photo(20))?.basis == .reviewedFerryWindow)
        #expect(try index.context(for: photo(0)) == nil)
        #expect(try index.context(for: photo(60)) == nil)
        #expect(try index.context(for: photo(20, .humanAnchor, manual: anchor)) == nil)
        #expect(try index.context(for: photo(20, .unknown)) == nil)
        #expect(try RecallPhotoContextIndex([context(),context()]).context(for: photo(20)) == nil)
        let cafe = RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: .timelineVisit,
            title: "카페", start: start, end: start.addingTimeInterval(60), coordinate: place, radiusMeters: 100, mode: .unknown, sourcePath: "test")
        #expect(try RecallPhotoContextIndex([context(),cafe]).context(for: photo(20))?.id == cafe.id)
    }

    @Test func aMovesContextNamesNoPlaceAndNoPhotoGroup() {
        func context(_ basis: RecallPhotoEpisodeContext.Basis, _ title: String) -> RecallPhotoEpisodeContext {
            RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: basis, title: title, start: Date(timeIntervalSince1970: 0),
                end: Date(timeIntervalSince1970: 60), coordinate: nil, radiusMeters: 0, mode: .flight, sourcePath: "test")
        }
        // A move the owner saved as 비행기 names its mode: neither a hop's place nor the photos' heading takes it.
        for basis in [RecallPhotoEpisodeContext.Basis.reviewedMovement, .timelineMovement] {
            #expect(context(basis, "비행기").placeTitle == nil && context(basis, "비행기").groupTitle == nil)
        }
        // A place keeps its name; a water route's name heads its photos but names no place a hop joins.
        #expect(context(.reviewedVisit, "카페").placeTitle == "카페" && context(.reviewedVisit, "카페").groupTitle == "카페")
        #expect(context(.reviewedExcursion, "항로 · 유람선 후보").placeTitle == nil && context(.reviewedExcursion, "항로 · 유람선 후보").groupTitle == "항로 · 유람선 후보")
    }
}
