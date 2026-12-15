import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteStageAcceptanceTests {
    func preview(_ library: LibrarySession, _ workspace: TripWorkspace, _ movement: MovementCandidate,
        _ network: NetworkDataset, _ points: [TrackObservation]) async throws -> RecallRouteStagePreview {
        try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,datasetID:network.id,
            boundaries:[.init(endObservationID:points[2].id,mode:.road),.init(endObservationID:points.last!.id,mode:.walking)],maximumSnapDistance:5)
    }
    func choices(_ preview: RecallRouteStagePreview) -> [RecallRouteStageChoice] {
        preview.stages.map { item in
            RecallRouteStageChoice(stageID:item.id,pathID:item.proposal?.options.first { $0.path.feasibleUnderProfile == true }?.id)
        }
    }

    @Test func acceptedVehicleWalkingReplacesWholeModeWithRetainedHistoryAndTwoMapJournalPaths() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let old=try await library.proposeRoadRoute(tripID:workspace.revision.trip.id,movementID:movement.id,
            datasetID:network.id,mode:.driving,maximumSnapDistance:200)
        let oldPath=try #require(old.options.first { $0.path.feasibleUnderProfile == true })
        let oldReview=try await library.reviewRoadRoute(proposalID:old.id,pathID:oldPath.id,reason:"기존 전체 차량 가설")
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"기록된 기준에서 차량 하차 후 걷기로 정정")
        #expect(saved.stages.count==2 && saved.stages.map(\.stage.mode)==[.road,.walking])
        #expect(saved.supersedesID == nil && saved.analysisID == workspace.analysis?.id)
        let routing=try await library.routingSnapshot()
        #expect(routing.proposals.contains(old) && routing.reviews.contains(oldReview))
        #expect(routing.review(for:old.id)?.pathID == nil)
        let selected=Set(saved.stages.compactMap(\.proposalID))
        #expect(selected.count==2)
        let reopened=try LibrarySession.open(at:f.library)
        #expect(try await reopened.recallRoutePartitions(tripID:workspace.revision.trip.id)==[saved])
        let map=try await reopened.recallMapSnapshot(tripID:workspace.revision.trip.id,includeRoadCandidates:true)
        let paths=map.map.layers.filter { $0.kind != .sampleTrace }
        #expect(paths.count==2 && paths.allSatisfy { $0.kind == .reviewedHypothesis })
        #expect(Set(paths.compactMap(\.roadProposalID))==selected)
        let day=try await reopened.startJournalDay(tripID:workspace.revision.trip.id,day:"2026-06-14")
        let sources=day.revision.sources.routes ?? []
        #expect(Set(sources.map(\.proposalID))==selected)
        #expect(Set(sources.flatMap(\.parts).map(\.mode))==["driving","walking"])
        // A new one-mode computation after stage acceptance must not refill the movement.
        let later=try await reopened.proposeRoadRoute(tripID:workspace.revision.trip.id,movementID:movement.id,
            datasetID:network.id,mode:.walking,maximumSnapDistance:200)
        #expect(!later.options.isEmpty)
        let laterMap=try await reopened.recallMapSnapshot(tripID:workspace.revision.trip.id,includeRoadCandidates:true)
        #expect(laterMap.map.layers.filter { $0.kind != .sampleTrace }.count==2)
        await #expect(throws:(any Error).self) {
            try await reopened.reviewRoadRoute(proposalID:later.id,pathID:later.options.first!.id,reason:"구간 밖 전체 수단을 덮어쓰면 안 됨")
        }
    }

    @Test func savingStagesReadsOnlyThisTripsRoads() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        // Another trip's road record that does not read as a road: reading every road of the library fails on it.
        try await library.insertForTests(RoutingMemoTests.Payload(movementID:UUID(),tripID:UUID()),id:UUID(),kind:"roadProposal")
        await #expect(throws:(any Error).self) { _ = try await library.routingSnapshot() }
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"이 여행의 길만 읽어 저장")
        let states=try await library.recallRoutePartitionStates(tripID:workspace.revision.trip.id)
        #expect(states.map(\.revision)==[saved])
    }

    @Test func retractedStagesLeaveTheMoveWithoutStagesAndKeepTheirHistory() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let tripID=workspace.revision.trip.id
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"차량에서 도보로 전환")
        let retracted=try await library.retractRecallRoutePartition(id:saved.id,reason:"자동 경로로 되돌림")
        #expect(retracted.isRetracted==true && retracted.supersedesID==saved.id && retracted.stages==saved.stages)
        #expect(try await library.recallRoutePartitionStates(tripID:tripID).isEmpty)
        let routing=try await library.routingSnapshot()
        for id in saved.stages.compactMap(\.proposalID) { #expect(routing.review(for:id)?.pathID==nil) }
        let map=try await library.recallMapSnapshot(tripID:tripID,includeRoadCandidates:true)
        #expect(!map.map.layers.contains { $0.kind == .reviewedHypothesis })
        // The move is open to a one-mode road again, which a staged move turns away.
        let later=try await library.proposeRoadRoute(tripID:tripID,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:200)
        let laterPath=try #require(later.options.first { $0.path.feasibleUnderProfile == true })
        _=try await library.reviewRoadRoute(proposalID:later.id,pathID:laterPath.id,reason:"되돌린 뒤 도보")
        // Taken back once only, and stages can be saved on the move again afterwards.
        await #expect(throws:(any Error).self) { try await library.retractRecallRoutePartition(id:saved.id,reason:"두 번째") }
        let again=try await preview(library,workspace,movement,network,points)
        #expect(again.previousPartitionID==nil)
        let next=try await library.acceptRecallRouteStages(again,choices:choices(again),reason:"다시 나눔")
        #expect(try await library.recallRoutePartitionStates(tripID:tripID).map(\.revision)==[next])
        let reopened=try LibrarySession.open(at:f.library)
        #expect(try await reopened.recallRoutePartitions(tripID:tripID)==[saved,retracted,next])
    }

    @Test func stagesTakenBackComeBackWithTheirRoadsAndAPinOverThem() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let tripID=workspace.revision.trip.id
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"차량에서 도보로 전환")
        let input=try await library.prepareRecallRouteStages(tripID:tripID,movementID:movement.id,datasetID:nil,
            boundaries:[.init(endObservationID:movement.pointIDs.last!,mode:.unknown)]).input
        let pins=[RecallRoutePin(title:"출발",coordinate:input.points[0].coordinate,afterObservationID:nil),
            RecallRoutePin(title:"도착",coordinate:input.points.last!.coordinate,afterObservationID:input.points.last!.id)]
        let spec=RecallPinnedRouteSpec(pins:pins,ignoredObservationIDs:[],exclusions:[],mode:.walking,provider:.manualDrawing,
            drawing:[input.points[0].coordinate,input.points.last!.coordinate])
        let pinPreview=try await library.prepareRecallPinnedRoute(tripID:tripID,movementID:movement.id,spec:spec)
        let pin=try await library.acceptRecallPinnedRoute(pinPreview,pathID:pinPreview.paths.first?.id,reason:"단계 위에 핀")
        #expect(pin.partitionID==saved.id)
        let before=try await library.recallMapSnapshot(tripID:tripID,includeRoadCandidates:true).map.layers.filter { $0.kind == .reviewedHypothesis }
        let choicesBefore=try await library.recallRoutePartitionStates(tripID:tripID).first?.choices.map(\.pathID)
        #expect(choicesBefore?.contains { $0 != nil } == true)
        let pinBefore=try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:movement.id)
        #expect(pinBefore==pin.id)
        // 자동 경로로 되돌리기: the pin first, then the stages under it.
        let pinBack=try await library.retractRecallPinnedRoute(id:pin.id,reason:"자동 경로로 되돌림")
        let stagesBack=try await library.retractRecallRoutePartition(id:saved.id,reason:"자동 경로로 되돌림")
        #expect(try await library.recallRoutePartitionStates(tripID:tripID).isEmpty)
        #expect(try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:movement.id)==nil)
        // ⌘Z: the stages, then the pin, in the reverse order.
        let stages=try await library.restoreRecallRoutePartition(id:stagesBack.id,reason:"되돌리기 취소")
        #expect(stages.isRetracted != true && stages.supersedesID==stagesBack.id && stages.stages==saved.stages)
        let states=try await library.recallRoutePartitionStates(tripID:tripID)
        #expect(states.map(\.revision)==[stages] && states.first?.choices.map(\.pathID)==choicesBefore)
        let restoredPin=try await library.restoreRecallPinnedRoute(id:pinBack.id,reason:"되돌리기 취소")
        #expect(!restoredPin.isRetracted && restoredPin.partitionID==stages.id && restoredPin.spec==spec)
        #expect(try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:movement.id)==restoredPin.id)
        let after=try await library.recallMapSnapshot(tripID:tripID,includeRoadCandidates:true).map.layers.filter { $0.kind == .reviewedHypothesis }
        #expect(after.map(\.geometry)==before.map(\.geometry))
        // Put back once only, and the history keeps every row.
        await #expect(throws:(any Error).self) { try await library.restoreRecallRoutePartition(id:stagesBack.id,reason:"두 번째") }
        await #expect(throws:(any Error).self) { try await library.restoreRecallPinnedRoute(id:pinBack.id,reason:"두 번째") }
        #expect(try await library.recallRoutePartitions(tripID:tripID)==[saved,stagesBack,stages])
    }

    /// ⌘Z of 자동 경로로 되돌리기 after the trip was worked out again: a new analysis never takes the retracted
    /// rows along, so the stages and the pin over them are put back on the same move of the analysis standing now.
    @Test func stagesAndAPinTakenBackComeBackOnTheAnalysisWorkedOutSince() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let tripID=workspace.revision.trip.id
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"차량에서 도보로 전환")
        let input=try await library.prepareRecallRouteStages(tripID:tripID,movementID:movement.id,datasetID:nil,
            boundaries:[.init(endObservationID:movement.pointIDs.last!,mode:.unknown)]).input
        let pins=[RecallRoutePin(title:"출발",coordinate:input.points[0].coordinate,afterObservationID:nil),
            RecallRoutePin(title:"도착",coordinate:input.points.last!.coordinate,afterObservationID:input.points.last!.id)]
        let spec=RecallPinnedRouteSpec(pins:pins,ignoredObservationIDs:[],exclusions:[],mode:.walking,provider:.manualDrawing,
            drawing:[input.points[0].coordinate,input.points.last!.coordinate])
        let pinPreview=try await library.prepareRecallPinnedRoute(tripID:tripID,movementID:movement.id,spec:spec)
        let pin=try await library.acceptRecallPinnedRoute(pinPreview,pathID:pinPreview.paths.first?.id,reason:"단계 위에 핀")
        let choicesBefore=try await library.recallRoutePartitionStates(tripID:tripID).first?.choices.map(\.pathID)
        #expect(choicesBefore?.allSatisfy { $0 != nil } == true)
        let pinBack=try await library.retractRecallPinnedRoute(id:pin.id,reason:"자동 경로로 되돌림")
        let stagesBack=try await library.retractRecallRoutePartition(id:saved.id,reason:"자동 경로로 되돌림")
        // The trip is worked out again: its window ends a minute later, the track and its move stay the same.
        let trip=workspace.revision.trip
        _ = try await library.saveTrip(id:tripID,title:trip.title,start:trip.start,end:trip.end.addingTimeInterval(60),
            timeZoneID:trip.timeZoneID,photoIDs:[],evidenceSourceIDs:trip.evidenceSourceIDs)
        let again=try await library.analyzeTrip(tripID:tripID)
        #expect(again.id != saved.analysisID)
        #expect(try await library.recallRoutePartitionStates(tripID:tripID).isEmpty)
        #expect(try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:movement.id,start:movement.start,end:movement.end)==nil)
        let stages=try await library.restoreRecallRoutePartition(id:stagesBack.id,reason:"되돌리기 취소")
        #expect(stages.analysisID==again.id && stages.stages.map(\.stage.mode)==[.road,.walking])
        let states=try await library.recallRoutePartitionStates(tripID:tripID)
        #expect(states.map(\.revision)==[stages])
        // Each stage comes back on its road, not as an unknown stage.
        #expect(states.first?.choices.allSatisfy { $0.pathID != nil } == true && states.first?.unknownStageCount == 0)
        // Stages standing on the move now are never overwritten by the earlier analysis's row.
        await #expect(throws:(any Error).self) { try await library.restoreRecallRoutePartition(id:stagesBack.id,reason:"두 번째") }
        let restoredPin=try await library.restoreRecallPinnedRoute(id:pinBack.id,reason:"되돌리기 취소")
        #expect(restoredPin.analysisID==again.id && restoredPin.partitionID==stages.id && !restoredPin.isRetracted)
        #expect(try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:restoredPin.movementID)==restoredPin.id)
        // ⇧⌘Z takes back the rows put back now, on the analysis they stand on.
        _ = try await library.retractRecallPinnedRoute(id:restoredPin.id,reason:"다시 되돌림")
        _ = try await library.retractRecallRoutePartition(id:stages.id,reason:"다시 되돌림")
        #expect(try await library.recallRoutePartitionStates(tripID:tripID).isEmpty)
        #expect(try await library.activeRecallPinnedRouteID(tripID:tripID,movementID:restoredPin.movementID)==nil)
    }

    @Test func competingPartitionAcceptanceCannotOverwriteNewerHumanChoice() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let first=try await preview(library,workspace,movement,network,points)
        let other=try LibrarySession.open(at:f.library)
        let second=try await preview(other,workspace,movement,network,points)
        let accepted=try await other.acceptRecallRouteStages(second,choices:choices(second),reason:"다른 창에서 먼저 검토")
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(first,choices:choices(first),reason:"오래된 창의 검토")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        #expect(try await library.recallRoutePartitions(tripID:workspace.revision.trip.id)==[accepted])
    }

    @Test func failedFinalPartitionWriteRollsBackProposalsAndReviews() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let prepared=try await preview(library,workspace,movement,network,points)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        try db.execute("CREATE TRIGGER reject_generated_partition BEFORE INSERT ON entities WHEN NEW.kind='recallRoutePartition' BEGIN SELECT RAISE(ABORT,'generated final write failure'); END")
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"실패 시 전체 취소")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        #expect(try await library.routingSnapshot().proposals.isEmpty)
    }

    @Test func uncertainTransferRequiresExplicitUnknownAndNeverGainsAConnector() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f,offsetTransfer:true)
        let prepared=try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,datasetID:network.id,
            boundaries:[.init(endObservationID:points[2].id,mode:.road),.init(endObservationID:points.last!.id,mode:.walking)],maximumSnapDistance:30)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"공백을 무시하면 안 됨")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"22m 전환 공백은 미확인 유지",allowUnknownTransfers:true)
        #expect(saved.transfers.count==1 && saved.transfers[0].state == .unknownGap)
        let map=try await library.recallMapSnapshot(tripID:workspace.revision.trip.id,includeRoadCandidates:true)
        #expect(map.map.layers.filter { $0.kind != .sampleTrace }.count==2)
        #expect(map.map.warnings.contains { $0.contains("전환") && $0.contains("미확인") })
        #expect(map.map.unknownPartCount>=1)
    }

    @Test func changedStageModesKeepHistoryAndUnknownStagesDoNotRefill() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let first=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(first,choices:choices(first),reason:"차량에서 도보로 전환")
        let changed=try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,datasetID:network.id,
            boundaries:[.init(endObservationID:points.last!.id,mode:.unknown)],maximumSnapDistance:5)
        #expect(changed.previousPartitionID==saved.id)
        let next=try await library.acceptRecallRouteStages(changed,choices:choices(changed),reason:"수단 근거 부족으로 모두 미확인")
        #expect(next.supersedesID==saved.id && next.stages[0].proposalID==nil)
        let history=try await library.recallRoutePartitions(tripID:workspace.revision.trip.id)
        #expect(history==[saved,next])
        _=try await library.proposeRoadRoute(tripID:workspace.revision.trip.id,movementID:movement.id,datasetID:network.id,mode:.walking,maximumSnapDistance:200)
        let map=try await library.recallMapSnapshot(tripID:workspace.revision.trip.id,includeRoadCandidates:true)
        #expect(map.map.layers.allSatisfy { $0.kind == .sampleTrace })
        #expect(map.map.unknownPartCount>=1)
        let reopened=try LibrarySession.open(at:f.library)
        #expect(try await reopened.recallRoutePartitions(tripID:workspace.revision.trip.id)==history)
    }

    @Test func sameModeSplitCannotBypassCrossBoundaryTurnsAndForeignChoicesWriteNothing() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        await #expect(throws:(any Error).self) {
            try await library.prepareRecallRouteStages(tripID:workspace.revision.trip.id,movementID:movement.id,datasetID:network.id,
                boundaries:[.init(endObservationID:points[2].id,mode:.walking),.init(endObservationID:points.last!.id,mode:.walking)])
        }
        let prepared=try await preview(library,workspace,movement,network,points)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let wrong=[RecallRouteStageChoice(stageID:prepared.stages[0].id,pathID:UUID()),choices(prepared)[1]]
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:wrong,reason:"다른 경로 ID는 거부")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }

    @Test func laterPathReviewChangesCurrentTransferButKeepsOriginalPartitionHistory() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let prepared=try await preview(library,workspace,movement,network,points)
        let saved=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"차량→도보 가설")
        #expect(saved.transfers.first?.state == .sharedNetworkPosition)
        let id=try #require(saved.stages.first?.proposalID)
        _=try await library.reviewRoadRoute(proposalID:id,pathID:nil,reason:"차량 경로 근거를 다시 확인할 때까지 미확인")
        let states=try await library.recallRoutePartitionStates(tripID:workspace.revision.trip.id)
        #expect(states.count==1 && states[0].unknownStageCount==1)
        #expect(states[0].transfers.first?.state == .unavailable && states[0].transfers.first?.fromPathID == nil)
        #expect(states[0].revision==saved)
        let map=try await library.recallMapSnapshot(tripID:workspace.revision.trip.id,includeRoadCandidates:true)
        #expect(map.map.layers.filter { $0.kind != .sampleTrace }.count==1)
        #expect(map.map.unknownPartCount>=2)
    }

    @Test func cancellationAndChangedRawSourceAfterPreviewCannotWritePartialStages() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let prepared=try await preview(library,workspace,movement,network,points)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let selected=choices(prepared)
        let task=Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await library.acceptRecallRouteStages(prepared,choices:selected,reason:"취소한 검토")
        }
        await #expect(throws:CancellationError.self) { try await task.value }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?",[.data(Data("changed generated GPX".utf8)),.text(points[0].sourceID.uuidString)])
        await #expect(throws:(any Error).self) {
            try await library.acceptRecallRouteStages(prepared,choices:selected,reason:"미리보기 이후 원본 손상")
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
    }

    @Test func staleAdvancedPathReviewCannotOverwriteNewStageChoiceAndFailedWriteRollsBack() async throws {
        let f=try ArchiveFixture();defer{f.clean()}
        let (library,workspace,movement,network,points)=try await RecallRouteStagePreviewTests().setup(f)
        let prepared=try await preview(library,workspace,movement,network,points)
        let first=try await library.acceptRecallRouteStages(prepared,choices:choices(prepared),reason:"처음 구간 검토")
        let stage=try #require(first.stages.first),id=try #require(stage.proposalID),path=try #require(stage.pathID)
        let other=try LibrarySession.open(at:f.library)
        let newer=try await other.reviewRoadRoute(proposalID:id,pathID:nil,reason:"다른 창의 최신 검토",expectedReviewID:stage.reviewID)
        let db=try Database(url:f.library.appendingPathComponent("Archive.sqlite"),create:false)
        let before=try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws:(any Error).self) {
            try await library.reviewRoadRoute(proposalID:id,pathID:path,reason:"오래된 경로 창",expectedReviewID:stage.reviewID)
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        try db.execute("CREATE TRIGGER reject_generated_road_review BEFORE INSERT ON entities WHEN NEW.kind='roadReview' BEGIN SELECT RAISE(ABORT,'generated review write failure'); END")
        await #expect(throws:(any Error).self) {
            try await library.reviewRoadRoute(proposalID:id,pathID:path,reason:"실패 시 취소",expectedReviewID:newer.id)
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid")==before)
        try db.execute("DROP TRIGGER reject_generated_road_review")
        // A subsequent successful write proves the failed transaction released its lock.
        let accepted=try await library.reviewRoadRoute(proposalID:id,pathID:path,reason:"최신 상태에서 명시적 복구",expectedReviewID:newer.id)
        #expect(accepted.supersedesID==newer.id)
    }
}
