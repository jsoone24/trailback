import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteModeSuggestionPreviewTests {
    func setup(_ f: ArchiveFixture, firstActivity: String = "IN_PASSENGER_VEHICLE") async throws -> (LibrarySession, UUID, UUID, EvidenceSource) {
        let (library,workspace,_,_,_)=try await RecallRouteStagePreviewTests().setup(f)
        let raw=#"{"semanticSegments":[{"startTime":"2026-06-14T00:00:00Z","endTime":"2026-06-14T00:02:00Z","activity":{"topCandidate":{"type":"IN_PASSENGER_VEHICLE","probability":0.8}}},{"startTime":"2026-06-14T00:02:00Z","endTime":"2026-06-14T00:04:00Z","activity":{"topCandidate":{"type":"WALKING","probability":0.8}}}]}"#
        let file=f.root.appendingPathComponent("Generated-mode-interpretations.json");try Data(raw.replacingOccurrences(of: "IN_PASSENGER_VEHICLE", with: firstActivity).utf8).write(to:file)
        let source=try await library.importEvidence(at:file)
        let trip=workspace.revision.trip
        _=try await library.saveTrip(id:trip.id,title:trip.title,start:trip.start,end:trip.end,timeZoneID:trip.timeZoneID,
            photoIDs:trip.photoIDs,evidenceSourceIDs:trip.evidenceSourceIDs+[source.id])
        let analysis=try await library.analyzeTrip(tripID:trip.id)
        let movement=try #require(analysis.movements.first { $0.pointIDs.count==5 })
        return (library,trip.id,movement.id,source)
    }

    @Test(arguments: ["IN_PASSENGER_VEHICLE","IN_BUS"]) func verifiedSuggestionsBindBothTrackAndProviderSourcesWithoutChangingAnyRows(firstActivity: String) async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,source)=try await setup(f, firstActivity: firstActivity)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let result=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        #expect(result.tripID==trip && result.movementID==movement)
        #expect(result.suggestions.stages.map(\.mode)==[.road,.walking])
        #expect(result.sourceDigests[source.id.uuidString]==source.contentDigest && result.sourceDigests.count==2)
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }

    @Test func changedSemanticRowsCannotMasqueradeAsVerifiedProviderEvidenceEvenAfterAnalysis() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,_,source)=try await setup(f)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let interval=try #require(db.entities("semanticInterval",as:SemanticInterval.self).first { $0.sourceID==source.id })
        let forged=SemanticInterval(id:interval.id,sourceID:interval.sourceID,sourcePath:interval.sourcePath,kind:interval.kind,
            start:interval.start,end:interval.end,startCoordinate:interval.startCoordinate,endCoordinate:interval.endCoordinate,
            label:interval.label,providerType:"FLYING",providerProbabilityRaw:interval.providerProbabilityRaw)
        try db.execute("UPDATE entities SET payload=? WHERE id=?",[.data(try JSONEncoder().encode(forged)),.text(interval.id.uuidString)])
        let analysis=try await library.analyzeTrip(tripID:trip)
        let movement=try #require(analysis.movements.first { $0.pointIDs.count==5 })
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement.id)
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }

    @Test func explicitlyUsingSuggestionsRetainsTheirMethodAndSourcesWithTheHumanStageReview() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,source)=try await setup(f)
        let proposed=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        let dataset=try #require(try await library.routingSnapshot().datasets.first)
        let boundaries=proposed.suggestions.stages.map { RecallRouteStageBoundary(endObservationID:$0.observationIDs.last!,mode:$0.mode) }
        let prepared=try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
            boundaries:boundaries,maximumSnapDistance:5,modeSuggestion:proposed.reference)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:RecallRouteStageAcceptanceTests().choices(prepared),
            reason:"수단 제안과 위치 기록을 대조해 차량→도보로 검토")
        #expect(saved.modeSuggestion==proposed.reference)
        #expect(saved.sourceDigests[source.id.uuidString]==source.contentDigest)
        #expect(saved.modeSuggestion?.method==RecallRouteModeSuggestions.methodVersion)
        let reopened=try LibrarySession.open(at:f.library)
        #expect(try await reopened.recallRoutePartitions(tripID:trip)==[saved])
        // Using a suggestion is optional; ordinary manual stage preparation remains independent.
        let manual=try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
            boundaries:boundaries,maximumSnapDistance:5)
        #expect(manual.modeSuggestion==nil)
    }

    @Test func forgedSuggestionReferenceAndChangedProviderBytesCannotBeAccepted() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,source)=try await setup(f)
        let proposed=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        let dataset=try #require(try await library.routingSnapshot().datasets.first)
        let boundaries=proposed.suggestions.stages.map { RecallRouteStageBoundary(endObservationID:$0.observationIDs.last!,mode:$0.mode) }
        var object=try #require(JSONSerialization.jsonObject(with:JSONEncoder().encode(proposed.reference)) as? [String:Any])
        object["method"]="forged-method"
        let forged=try JSONDecoder().decode(RecallRouteModeSuggestionReference.self,from:JSONSerialization.data(withJSONObject:object))
        await #expect(throws:(any Error).self) {
            try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
                boundaries:boundaries,maximumSnapDistance:5,modeSuggestion:forged)
        }
        let prepared=try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
            boundaries:boundaries,maximumSnapDistance:5,modeSuggestion:proposed.reference)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("changed generated Timeline".utf8)),.text(source.id.uuidString)])
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:RecallRouteStageAcceptanceTests().choices(prepared),reason:"바뀐 제안 근거는 저장 거부")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }

    @Test func missingSomeOrAllRetainedActivitiesCannotHideTheRawTimelineEvidence() async throws {
        for deleteAll in [false,true] {
            let f=try ArchiveFixture();defer{f.clean()}
            let (library,trip,_,source)=try await setup(f)
            let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
            let activities=try db.entities("semanticInterval",as:SemanticInterval.self).filter { $0.sourceID==source.id }
            for activity in (deleteAll ? activities : Array(activities.prefix(1))) {
                try db.execute("DELETE FROM entities WHERE id=?",[.text(activity.id.uuidString)])
            }
            let analysis=try await library.analyzeTrip(tripID:trip)
            let movement=try #require(analysis.movements.first { $0.pointIDs.count==5 })
            let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
            await #expect(throws:(any Error).self) {
                try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement.id)
            }
            #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        }
    }

    @Test func correctedAndDismissedActivitiesCannotReappearAsUnreviewedProviderModes() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,_)=try await setup(f)
        let workspace=try await library.tripWorkspace(tripID:trip)
        let analysis=try #require(workspace.analysis),activity=try #require(workspace.intervals.first { $0.providerType=="IN_PASSENGER_VEHICLE" })
        let correctedReview=try await library.reviewTripCandidate(tripID:trip,analysisID:analysis.id,candidateID:activity.id,
            decision:.accepted,title:"실제로는 걸었던 구간",mode:.walking,reason:"기록을 대조해 수단 수정")
        let corrected=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        #expect(corrected.suggestions.stages.map(\.mode)==[.walking])
        #expect(corrected.intervalReviews==[correctedReview] && corrected.reference.intervalReviewIDs==[correctedReview.id])
        #expect(corrected.suggestions.stages[0].evidence.first?.kind == .reviewedInterpretation)
        #expect(corrected.suggestions.stages[0].evidence.first?.reviewIDs==[correctedReview.id])
        let dismissedReview=try await library.reviewTripCandidate(tripID:trip,analysisID:analysis.id,candidateID:activity.id,
            decision:.dismissed,title:"이 이동 해석은 거부",mode:.unknown,reason:"근거 부족으로 다시 미확인")
        let dismissed=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        #expect(dismissed.suggestions.stages.map(\.mode)==[.unknown,.walking])
        #expect(dismissed.suggestions.stages.first?.evidence.allSatisfy { $0.kind == .conflictOrGap } == true)
        #expect(dismissed.intervalReviews==[dismissedReview] && dismissed.reference.intervalReviewIDs==[dismissedReview.id])
    }

    @Test func activityReviewChangedAfterRoutePreviewRejectsStaleSuggestionAcceptance() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,_)=try await setup(f)
        let proposed=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        let dataset=try #require(try await library.routingSnapshot().datasets.first)
        let boundaries=proposed.suggestions.stages.map { RecallRouteStageBoundary(endObservationID:$0.observationIDs.last!,mode:$0.mode) }
        let prepared=try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
            boundaries:boundaries,maximumSnapDistance:5,modeSuggestion:proposed.reference)
        let workspace=try await library.tripWorkspace(tripID:trip)
        let activity=try #require(workspace.intervals.first { $0.providerType=="IN_PASSENGER_VEHICLE" })
        _=try await library.reviewTripCandidate(tripID:trip,analysisID:proposed.analysisID,candidateID:activity.id,
            decision:.dismissed,title:"이동 해석 거부",mode:.unknown,reason:"미리보기 이후 검토 변경")
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid").map(FileDigest.sha256)
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:RecallRouteStageAcceptanceTests().choices(prepared),reason:"오래된 수단 제안")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid").map(FileDigest.sha256)==before)
    }

    @Test func laterActivityReviewChangeIsVisibleWithoutReplacingTheHumanRouteHistory() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,trip,movement,_)=try await setup(f)
        let proposed=try await library.prepareRecallModeSuggestions(tripID:trip,movementID:movement)
        let dataset=try #require(try await library.routingSnapshot().datasets.first)
        let boundaries=proposed.suggestions.stages.map { RecallRouteStageBoundary(endObservationID:$0.observationIDs.last!,mode:$0.mode) }
        let prepared=try await library.prepareRecallRouteStages(tripID:trip,movementID:movement,datasetID:dataset.id,
            boundaries:boundaries,maximumSnapDistance:5,modeSuggestion:proposed.reference)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:RecallRouteStageAcceptanceTests().choices(prepared),reason:"제안 참고 후 명시적으로 검토")
        let workspace=try await library.tripWorkspace(tripID:trip)
        let activity=try #require(workspace.intervals.first { $0.providerType=="IN_PASSENGER_VEHICLE" })
        _=try await library.reviewTripCandidate(tripID:trip,analysisID:proposed.analysisID,candidateID:activity.id,
            decision:.dismissed,title:"활동 해석 다시 검토",mode:.unknown,reason:"저장 이후 해석 근거 거부")
        let map=try await library.recallMapSnapshot(tripID:trip,includeRoadCandidates:true)
        #expect(map.map.warnings.contains { $0.contains("제안") && $0.contains("검토") && $0.contains("바뀌") })
        #expect(map.map.layers.filter { $0.kind != .sampleTrace }.count==2)
        #expect(try await library.recallRoutePartitions(tripID:trip)==[saved])
    }
}
