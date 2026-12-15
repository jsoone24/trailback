import Foundation
import Testing
@testable import JourneyCore

struct RecallPhotoContextTests {
    let start = TripTests.start
    func photo(_ seconds: Double, longitude: Double? = nil, named: String? = nil) throws -> TripPhotoMoment {
        let coordinate = try longitude.map { try GeoCoordinate(latitude: 0, longitude: $0) }
        let anchor = try named.map { try ManualPhotoAnchor(placeName: $0, coordinate: coordinate, radiusMeters: nil, reason: "Synthetic association", originalSHA256: nil) }
        return .init(photoID: UUID(), time: start.addingTimeInterval(seconds), coordinate: coordinate, locationBasis: coordinate == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil, manualAnchor: anchor)
    }
    func context(_ title: String = "합성 공항", from: Double = 0, to: Double = 3600,
                 basis: RecallPhotoEpisodeContext.Basis = .timelineVisit, longitude: Double? = 0) throws -> RecallPhotoEpisodeContext {
        .init(id: UUID(), sourceID: UUID(), reviewID: basis.isReviewed ? UUID() : nil, basis: basis, title: title,
              start: start.addingTimeInterval(from), end: start.addingTimeInterval(to), coordinate: try longitude.map { try GeoCoordinate(latitude: 0, longitude: $0) }, radiusMeters: 250, mode: .unknown, sourcePath: "synthetic/context")
    }
    @Test func namedContextGroupsTimeOnlyPhotosWithoutAddingLocationOrTime() throws {
        let photos = try [photo(10),photo(30)], clue = try context()
        let groups = try RecallPhotoEpisodes.groups(photos,timeZoneID: "UTC",contexts:[clue])
        #expect(groups.count == 1 && groups[0].kind == .context)
        #expect(groups[0].context == clue && groups[0].photos == photos)
        #expect(groups[0].photos.allSatisfy { $0.coordinate == nil && $0.locationBasis == .unknown })
        let unknown = TripPhotoMoment(photoID: UUID(),time: nil,coordinate: nil,locationBasis: .unknown,clockRevisionID: nil,locationRevisionID: nil)
        #expect(try RecallPhotoEpisodes.groups([unknown],timeZoneID: "UTC",contexts:[clue])[0].context == nil)
    }
    @Test func reviewedContextWinsButEqualPriorityAmbiguityNeverChoosesArbitrarily() throws {
        let photo = try photo(10), provider = try context(), reviewed = try context("검토한 공항",basis:.reviewedVisit)
        let preferred = try RecallPhotoEpisodes.groups([photo],timeZoneID: "UTC",contexts:[provider,reviewed])
        #expect(preferred[0].context == reviewed)
        let second = try context("다른 검토 장소",basis:.reviewedVisit)
        for contexts in [[second,provider,reviewed],[reviewed,provider,second]] {
            #expect(try RecallPhotoEpisodes.groups([photo],timeZoneID: "UTC",contexts:contexts)[0].context == nil)
        }
        #expect(try RecallPhotoEpisodes.groups([photo],timeZoneID: "UTC",contexts:[provider,context("다른 제공자 장소")])[0].context == nil)
    }
    @Test func contradictoryGPSAndIntervalEdgesStayUnmatchedButMovementCanSpanPlaces() throws {
        let visit = try context(from:0,to:100), moving = try context("검토한 도보 이동",from:100,to:200,basis:.reviewedMovement,longitude:nil)
        let photos = try [photo(50,longitude:1),photo(100,longitude:0),photo(150,longitude:1),photo(200,longitude:0)]
        let groups = try RecallPhotoEpisodes.groups(photos,timeZoneID:"UTC",contexts:[visit,moving])
        #expect(groups.map { $0.photos.count } == [1,2,1])
        #expect(groups[0].context == nil && groups[1].context == moving && groups[2].context == nil)
        #expect(groups.flatMap(\.photos) == photos)
    }
    @Test func explicitNamesRevisitsDaysAndLongGapsRetainSeparateGroups() throws {
        let one = try context(to:200), two = try context(from:300,to:500)
        let photos = try [photo(10),photo(20,named:"직접 정한 장소"),photo(30),photo(310)]
        let groups = try RecallPhotoEpisodes.groups(photos,timeZoneID:"UTC",contexts:[one,two])
        #expect(groups.count == 4 && groups[1].kind == .humanPlace && groups[1].context == nil)
        #expect(groups[0].context?.id == one.id && groups[3].context?.id == two.id)
        let broad = try context(to:172800)
        let separated = try RecallPhotoEpisodes.groups([photo(0),photo(5400),photo(86400)],timeZoneID:"UTC",contexts:[broad])
        #expect(separated.count == 3)
    }
    @Test func staleDismissedWrongAnalysisAndUnknownGapCannotSupplyReviewedLabels() throws {
        let source = UUID(), visitID = UUID(), gapID = UUID(), analysisID = UUID(), revisionID = UUID()
        let trip = TravelTrip(id:UUID(),title:"Synthetic",start:start,end:start.addingTimeInterval(3600),timeZoneID:"UTC",photoIDs:[],evidenceSourceIDs:[source])
        let revision = TripRevision(id:revisionID,trip:trip,createdAt:start,supersedesID:nil)
        let visit = VisitCandidate(id:visitID,sourceID:source,start:start,end:start.addingTimeInterval(100),coordinate:try GeoCoordinate(latitude:0,longitude:0),radiusMeters:50,pointIDs:[],method:"synthetic")
        let gap = MovementCandidate(id:gapID,sourceID:source,start:start,end:start.addingTimeInterval(100),pointIDs:[],kind:.gap,minimumDistanceMeters:nil,modeAlternatives:[.unknown],method:"synthetic")
        let analysis = TripAnalysis(id:analysisID,tripRevisionID:revisionID,inputSignature:"synthetic",generatedAt:start,algorithm:"synthetic",visits:[visit],movements:[gap],photos:[],warnings:[],observationIDs:[],providerIntervals:[])
        func workspace(_ stale: Bool) -> TripWorkspace { .init(revision:revision,analysis:analysis,isAnalysisStale:stale,observations:[],photos:[],photoNeighborIDs:[:],intervals:[],isHistorical:false) }
        func review(_ id: UUID, analysis: UUID, decision: TripReviewRevision.Decision) -> TripReviewRevision {
            .init(id:UUID(),analysisID:analysis,candidateID:id,decision:decision,title:"검토한 합성 장소",mode:.walking,reason:"synthetic",createdAt:start,supersedesID:nil)
        }
        let accepted = review(visitID,analysis:analysisID,decision:.accepted)
        let reviews = [accepted,review(gapID,analysis:analysisID,decision:.accepted)]
        let contexts = try RecallPhotoEpisodeContext.sources(in:workspace(false),reviews:reviews)
        #expect(contexts.count == 1 && contexts[0].id == visitID && contexts[0].reviewID == accepted.id)
        #expect(contexts[0].radiusMeters == 50)
        #expect(try RecallPhotoEpisodes.groups([photo(10,longitude:0.001)],timeZoneID:"UTC",contexts:contexts)[0].context == nil)
        #expect(try RecallPhotoEpisodeContext.sources(in:workspace(true),reviews:reviews).isEmpty)
        #expect(try RecallPhotoEpisodeContext.sources(in:workspace(false),reviews:[review(visitID,analysis:UUID(),decision:.accepted)]).isEmpty)
        #expect(try RecallPhotoEpisodeContext.sources(in:workspace(false),reviews:[accepted,review(visitID,analysis:analysisID,decision:.dismissed)]).isEmpty)
    }
    @Test func providerLabelsRemainInterpretationsAndReviewedDismissalIsRespected() throws {
        let source = UUID(), analysisID = UUID(), revisionID = UUID()
        let trip = TravelTrip(id:UUID(),title:"Synthetic",start:start,end:start.addingTimeInterval(3600),timeZoneID:"UTC",photoIDs:[],evidenceSourceIDs:[source])
        let revision = TripRevision(id:revisionID,trip:trip,createdAt:start,supersedesID:nil)
        let interval = SemanticInterval(id:UUID(),sourceID:source,sourcePath:"synthetic/visit",kind:.visit,start:start,end:start.addingTimeInterval(60),startCoordinate:try GeoCoordinate(latitude:0,longitude:0),endCoordinate:nil,label:"합성 공항",providerType:"AIRPORT",providerProbabilityRaw:"1.0")
        let activity = SemanticInterval(id:UUID(),sourceID:source,sourcePath:"synthetic/activity",kind:.activity,start:start.addingTimeInterval(60),end:start.addingTimeInterval(120),startCoordinate:nil,endCoordinate:nil,label:nil,providerType:"FLYING",providerProbabilityRaw:"1.0")
        let analysis = TripAnalysis(id:analysisID,tripRevisionID:revisionID,inputSignature:"synthetic",generatedAt:start,algorithm:"synthetic",visits:[],movements:[],photos:[],warnings:[],observationIDs:[],providerIntervals:[interval,activity])
        func workspace(_ stale: Bool, historical: Bool = false) -> TripWorkspace { .init(revision:revision,analysis:analysis,isAnalysisStale:stale,observations:[],photos:[],photoNeighborIDs:[:],intervals:[interval,activity],isHistorical:historical) }
        let review = TripReviewRevision(id:UUID(),analysisID:analysisID,candidateID:interval.id,decision:.dismissed,title:"기각한 장소",mode:.flight,reason:"synthetic",createdAt:start,supersedesID:nil)
        let contexts = try RecallPhotoEpisodeContext.sources(in:workspace(false),reviews:[])
        #expect(contexts.map(\.basis) == [.timelineVisit,.timelineMovement])
        #expect(contexts[0].title == "합성 공항" && contexts[0].reviewID == nil && contexts[0].sourceID == source)
        #expect(contexts[1].mode == .unknown && contexts[1].coordinate == nil)
        #expect(try RecallPhotoEpisodeContext.sources(in:workspace(false),reviews:[review]).map(\.id) == [activity.id])
        #expect(try RecallPhotoEpisodeContext.sources(in:workspace(true),reviews:[review]).map(\.basis) == [.timelineVisit,.timelineMovement])
        let accepted = TripReviewRevision(id:UUID(),analysisID:analysisID,candidateID:interval.id,decision:.accepted,title:"당시 검토한 공항",mode:.unknown,reason:"synthetic",createdAt:start,supersedesID:review.id)
        let newerAnalysis = TripReviewRevision(id:UUID(),analysisID:UUID(),candidateID:interval.id,decision:.accepted,title:"다른 분석의 제목",mode:.unknown,reason:"synthetic",createdAt:start.addingTimeInterval(60),supersedesID:nil)
        let historical = try RecallPhotoEpisodeContext.sources(in:workspace(false,historical:true),reviews:[review,accepted,newerAnalysis])
        #expect(historical[0].basis == .reviewedVisit && historical[0].reviewID == accepted.id)
        #expect(historical[0].title == "당시 검토한 공항" && historical[0].sourcePath == interval.sourcePath)
        #expect(historical[0].reviewReason == accepted.reason)

    }
    @Test func invalidAndPathologicallyOverlappingContextsFallBackSafely() throws {
        let clue = try context(), photo = try photo(10,longitude:0)
        #expect(throws:(any Error).self) { try RecallPhotoEpisodes.groups([photo],timeZoneID:"UTC",contexts:[clue,clue]) }
        let invalid = try context(from:100,to:50)
        #expect(throws:(any Error).self) { try RecallPhotoEpisodes.groups([photo],timeZoneID:"UTC",contexts:[invalid]) }
        let crowded = try (0..<513).map { _ in try context(basis:.reviewedVisit,longitude:1) }
        let provider = try context()
        // An exhausted reviewed search must not silently fall through to provider certainty.
        #expect(try RecallPhotoEpisodes.groups([photo],timeZoneID:"UTC",contexts:crowded+[provider])[0].context == nil)
    }

}
