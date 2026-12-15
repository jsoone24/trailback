import Foundation
import Testing
@testable import JourneyCore

struct FlightPhotoForecastStorageTests {
    func setup(_ f: ArchiveFixture, reviewRoute: Bool = true) async throws -> (LibrarySession, TripRevision, FlightRouteProposal) {
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f,"A.jpg",time:"2026:06:14 09:30:00",offset:"+09:00",coordinate:nil)
        _ = try helper.photo(f,"B.jpg",time:"2026:06:14 09:45:00",offset:"+09:00",coordinate:nil)
        _ = try helper.photo(f,"No-zone.jpg",time:"2026:06:14 09:30:00",offset:nil,coordinate:nil)
        _ = try helper.photo(f,"Existing-GPS.jpg",time:"2026:06:14 09:30:00",offset:"+09:00",coordinate:(0,179.5))
        let (library,trip) = try await helper.trip(f)
        _ = try await library.analyzeTrip(tripID:trip.trip.id)
        let file = f.root.appendingPathComponent("Declared-only.txt")
        try Data("Generated airports/times only; no actual aircraft track or boarding proof".utf8).write(to:file)
        let evidence = try await library.importFlightEvidence(at:file,tripID:trip.trip.id,
            annotation:.init(label:"Generated no-track declaration",departure:TripTests.start,arrival:TripTests.start.addingTimeInterval(3600),
                from:try GeoCoordinate(latitude:0,longitude:179),to:try GeoCoordinate(latitude:0,longitude:-179),attribution:"Authored fixture only"))
        let proposal = try await library.proposeFlightRoute(tripID:trip.trip.id,evidenceID:evidence.id,kind:.greatCircleFallback)
        if reviewRoute { _ = try await library.reviewFlightRoute(proposalID:proposal.id,keep:true,reason:"Generated declared-time hypothesis") }
        return (library,trip,proposal)
    }
    @Test func noTrackForecastSavesOnlyDisplayRecordsAndPreservesAllLocationAndRouteFacts() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let mapBefore=try await library.recallMapSnapshot(tripID:trip.trip.id)
        let draft=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        #expect(draft.candidates.count==2 && draft.unknownTimePhotoIDs.count==1 && draft.existingLocationCount==1)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        let photo=try #require(draft.candidates.first { $0.filename=="A.jpg" })
        let saved=try await library.saveFlightPhotoForecasts(draft,photoIDs:[photo.id],reason:"Generated explicit approximate display")
        #expect(saved.count==1 && abs(abs(saved[0].forecast.coordinate.longitude)-180)<0.00001)
        let temporal=try await library.temporalSnapshot()
        #expect(temporal.locationRevisions.isEmpty && temporal.points.isEmpty)
        let workspace=try await library.tripWorkspace(tripID:trip.trip.id)
        #expect(!workspace.isAnalysisStale && workspace.photos.first { $0.id==photo.id }?.coordinate==nil)
        let after=try await library.recallMapSnapshot(tripID:trip.trip.id)
        #expect(after.flightPhotoForecasts.count==1 && after.map.layers.map(\.geometry)==mapBefore.map.layers.map(\.geometry))
        let reopened=try LibrarySession.open(at:f.library)
        #expect(try await reopened.recallMapSnapshot(tripID:trip.trip.id).flightPhotoForecasts.first?.id==saved[0].id)
        // A presentation-only trip title edit does not change the forecast's actual dependencies.
        _ = try await reopened.saveTrip(id:trip.trip.id,title:"Generated renamed trip",start:trip.trip.start,end:trip.trip.end,
            timeZoneID:trip.trip.timeZoneID,photoIDs:trip.trip.photoIDs,evidenceSourceIDs:[])
        #expect(try await reopened.recallMapSnapshot(tripID:trip.trip.id).flightPhotoForecasts.count==1)
    }
    @Test func concurrentDraftsCannotOverwriteAVisibilityDecisionAndHideKeepsHistory() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f)
        let first=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        let old=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        let photo=try #require(first.candidates.first)
        let saved=try await library.saveFlightPhotoForecasts(first,photoIDs:[photo.id],reason:"Generated first choice")
        await #expect(throws:(any Error).self) { try await library.saveFlightPhotoForecasts(old,photoIDs:[photo.id],reason:"Stale draft") }
        try await library.hideFlightPhotoForecasts(tripID:trip.trip.id,expectedRevisionIDs:[photo.id:saved[0].id],reason:"Generated hide approximate display")
        let history=try await library.flightPhotoForecastHistory(tripID:trip.trip.id)
        #expect(history.count==2 && history.last?.supersedesID==saved[0].id && history.last?.enabled==false)
        #expect(try await library.recallMapSnapshot(tripID:trip.trip.id).flightPhotoForecasts.isEmpty)
        #expect(try await library.temporalSnapshot().locationRevisions.isEmpty)
    }
    @Test func anOldSheetCannotHideAnotherEditorsNewerForecastAndBatchStaysAtomic() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f,reviewRoute:false)
        let first=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        let original=try await library.saveFlightPhotoForecasts(first,photoIDs:Set(first.candidates.map(\.id)),reason:"Generated original display")
        let other=try LibrarySession.open(at:f.library)
        let next=try await other.prepareFlightPhotoForecasts(proposalID:proposal.id)
        let photo=try #require(next.candidates.first)
        _ = try await other.saveFlightPhotoForecasts(next,photoIDs:[photo.id],reason:"Generated newer decision in second editor")
        let before=try await library.flightPhotoForecastHistory(tripID:trip.trip.id)
        await #expect(throws:(any Error).self) {
            try await library.hideFlightPhotoForecasts(tripID:trip.trip.id,expectedRevisionIDs:Dictionary(uniqueKeysWithValues:original.map {($0.photoID,$0.id)}),reason:"Stale sheet tries to hide its saved result")
        }
        #expect(try await library.flightPhotoForecastHistory(tripID:trip.trip.id)==before)
        #expect(try await library.recallMapSnapshot(tripID:trip.trip.id).flightPhotoForecasts.count==2)
    }
    @Test(arguments:["clock","review","raw"]) func changedDependenciesHideForecastsWithoutChangingOriginalFacts(change:String) async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f)
        let draft=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id),photo=try #require(draft.candidates.first)
        _ = try await library.saveFlightPhotoForecasts(draft,photoIDs:[photo.id],reason:"Generated forecast")
        if change=="clock" { _ = try await library.correctClock(photoIDs:[photo.id],parameters:.init(offsetSeconds:60),reason:"Generated changed clock") }
        else if change=="review" { _ = try await library.reviewFlightRoute(proposalID:proposal.id,keep:false,reason:"Generated no longer keep association") }
        else {
            let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
            try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("Generated changed declaration".utf8)),.text(proposal.evidenceID.uuidString)])
        }
        let map=try await library.recallMapSnapshot(tripID:trip.trip.id)
        #expect(map.flightPhotoForecasts.isEmpty && map.map.warnings.contains { $0.contains("예상") && $0.contains("숨겼") })
        #expect(try await library.flightPhotoForecastHistory(tripID:trip.trip.id).count==1)
        #expect(try await library.temporalSnapshot().locationRevisions.isEmpty)
    }
    @Test func secondForecastWriteFailureRollsBackAndMalformedOptionalRecordDoesNotBreakTheMap() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f)
        let draft=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("CREATE TRIGGER generated_forecast_failure BEFORE INSERT ON entities WHEN NEW.kind='flightPhotoForecast' AND (SELECT COUNT(*) FROM entities WHERE kind='flightPhotoForecast')=1 BEGIN SELECT RAISE(ABORT,'generated second write failure'); END")
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) { try await library.saveFlightPhotoForecasts(draft,photoIDs:Set(draft.candidates.map(\.id)),reason:"Generated batch failure") }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        try db.execute("DROP TRIGGER generated_forecast_failure")
        let one=try #require(draft.candidates.first)
        _ = try await library.saveFlightPhotoForecasts(draft,photoIDs:[one.id],reason:"Generated display record")
        try db.execute("UPDATE entities SET payload=? WHERE kind='flightPhotoForecast'",[.data(Data("{}".utf8))])
        let map=try await library.recallMapSnapshot(tripID:trip.trip.id)
        #expect(map.flightPhotoForecasts.isEmpty && !map.map.layers.isEmpty)
        #expect(map.map.warnings.contains { $0.contains("예상 기록을 확인하지 못해") })
    }
    @Test func aPhotoForecastNeverRequiresApprovingOrDrawingAnEndpointRouteLine() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,proposal)=try await setup(f,reviewRoute:false)
        let draft=try await library.prepareFlightPhotoForecasts(proposalID:proposal.id)
        #expect(draft.flightReviewID==nil)
        let photo=try #require(draft.candidates.first)
        _ = try await library.saveFlightPhotoForecasts(draft,photoIDs:[photo.id],reason:"Approximate photo display only; no route approval")
        let map=try await library.recallMapSnapshot(tripID:trip.trip.id)
        #expect(map.flightPhotoForecasts.count==1 && map.map.layers.isEmpty)
        #expect(try await library.flightRouteSnapshot().reviews.isEmpty)
        #expect(try await library.temporalSnapshot().locationRevisions.isEmpty)
    }

}
