import Foundation
import Testing
@testable import JourneyCore

struct RecallTransitStageTests {
    @Test(arguments: [TravelMode.rail, .ferry])
    func nearButTinyTransportPathNeedsExplicitReviewAndDoesNotBeatLongerFit(mode: TravelMode) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, mode: mode, shapes: false)
        let tag = mode == .rail ? "<tag k='railway' v='rail'/>" : "<tag k='route' v='ferry'/>"
        func source(_ name: String, _ latitude: Double, _ start: Double, _ end: Double) async throws -> NetworkDataset {
            let file = fixture.root.appendingPathComponent(name)
            try Data("""
            <osm><node id='1' lat='\(latitude)' lon='\(start)'/><node id='2' lat='\(latitude)' lon='\(end)'/>
            <way id='5'><nd ref='1'/><nd ref='2'/>\(tag)</way></osm>
            """.utf8).write(to: file)
            return try await library.importNetwork(at: file, origin: .synthetic, includeTransportWays: true)
        }
        let weak = try await source("Short-nearby.osm", 0, 0.00085, 0.00115)
        let stronger = try await source("Continuous.osm", 0.0012, 0, 0.002)
        let tripID = workspace.revision.trip.id
        let boundary = [RecallRouteStageBoundary(endObservationID: try #require(movement.pointIDs.last), mode: mode)]
        let explicit = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id,
            datasetID: weak.id, boundaries: boundary, maximumSnapDistance: 150)
        let item = try #require(explicit.stages.first)
        let weakPath = item.transportPaths.first(where: \.feasibleUnderProfile)
        let path = try #require(weakPath)
        #expect(path.weakObservationFit)
        let ranked = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id,
            datasetID: nil, boundaries: boundary, maximumSnapDistance: 150, automaticallySelectSources: true)
        let selected = try #require(ranked.stages.first)
        let supportedPath = selected.transportPaths.first(where: \.feasibleUnderProfile)
        let supported = try #require(supportedPath)
        #expect(selected.sourceDataset?.id == stronger.id)
        #expect(!supported.weakObservationFit)
        #expect((supported.maximumObservationOffsetMeters ?? 0) > (path.maximumObservationOffsetMeters ?? .infinity))
        let db = fixture.library.appendingPathComponent("Archive.sqlite")
        let digest = try FileDigest.sha256(of: db)
        if mode == .ferry {
            let preview = try await library.previewFerryBetweenAnchors(tripID: tripID,
                departureID: try #require(movement.pointIDs.first), arrivalID: try #require(movement.pointIDs.last),
                datasetID: weak.id)
            let feasible = preview.paths.first(where: \.feasibleUnderProfile)
            let candidate = try #require(feasible)
            #expect(candidate.weakObservationFit)
            await #expect(throws: LibraryError.self) {
                try await library.saveFerryAnchorReview(tripID: tripID, preview: preview, pathID: candidate.id)
            }
        }
        let choice = [RecallRouteStageChoice(stageID: item.id, pathID: path.id)]
        await #expect(throws: LibraryError.self) {
            try await library.acceptRecallRouteStages(explicit, choices: choice, reason: "Synthetic candidate")
        }
        #expect(try FileDigest.sha256(of: db) == digest)
        let saved = try await library.acceptRecallRouteStages(explicit, choices: choice,
            reason: "Synthetic candidate, not a ride", allowWeakTransportGeometry: true)
        #expect(saved.stages.first?.transportPath?.weakObservationFit == true)
    }

    @Test(arguments: [true, false])
    func dayRailTrialKeepsShapeAndTimetableOnlyEvidenceSeparate(shapes: Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, shapes: shapes)
        let trip = workspace.revision.trip
        let analysis = try #require(workspace.analysis)
        _ = try await library.reviewTripCandidate(tripID: trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "Authored rail evidence", mode: .rail, reason: "Synthetic test fixture")
        let day = try #require(TripRecallDay.days(for: trip).first)
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        let trial = try await library.previewRecallRailDay(tripID: trip.id, analysisID: analysis.id, day: day)
        let row = try #require(trial.intervals.first)
        #expect(trial.eligibleCount == 1 && row.id == movement.id)
        if shapes {
            let option = try #require(row.options.first)
            #expect(option.geometry.first?[1] == (try GeoCoordinate(latitude: 0.001, longitude: 0.001)))
            #expect(row.preview?.stages.first?.transitOptions.first?.id == option.id)
        } else {
            #expect(row.options.isEmpty && row.outcome == .missingShape)
            #expect(row.preview?.stages.first?.transitOptions.isEmpty == true)
            #expect(row.notes.contains { $0.contains("형상이 없습니다") })
        }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        _ = try await library.reviewTripCandidate(tripID: trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "Authored road evidence", mode: .road, reason: "Synthetic explicit change")
        let excluded = try await library.previewRecallRailDay(tripID: trip.id, analysisID: analysis.id, day: day)
        #expect(excluded.intervals.isEmpty)
    }

    @Test func newRailTrialRechecksFeedAfterAnotherConnectionChangesItsBytes() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture)
        let trip = workspace.revision.trip
        let analysis = try #require(workspace.analysis)
        let initialDatasets = try await library.transitDatasets()
        let original = try #require(initialDatasets.first)
        let alternate = fixture.root.appendingPathComponent("Alternate-Publisher")
        try FileManager.default.createDirectory(at: alternate, withIntermediateDirectories: false)
        var files = GTFSTests.files
        files["agency.txt"] = Data("agency_id,agency_name,agency_url,agency_timezone\na,Alternate,https://example.org,Asia/Seoul\n".utf8)
        for (name, bytes) in files { try bytes.write(to: alternate.appendingPathComponent(name)) }
        let second = try await library.importTransit(folder: alternate, attribution: "Second synthetic timetable")
        _ = try await library.reviewTripCandidate(tripID: trip.id, analysisID: analysis.id, candidateID: movement.id,
            decision: .accepted, title: "Authored rail evidence", mode: .rail, reason: "Synthetic test fixture")
        let day = try #require(TripRecallDay.days(for: trip).first)
        func trial() async throws -> RecallRailDayTrial.Interval {
            let result = try await library.previewRecallRailDay(tripID: trip.id, analysisID: analysis.id, day: day)
            return try #require(result.intervals.first)
        }
        func sourceIDs(_ row: RecallRailDayTrial.Interval) -> Set<UUID> {
            Set(row.preview?.stages.first?.transitOptions.map(\.proposal.datasetID) ?? [])
        }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        let raw = try #require(try db.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(original.id.uuidString)]).first)
        #expect(sourceIDs(try await trial()) == [original.id, second.id])
        try db.execute("UPDATE evidence_raw SET bytes=x'00' WHERE source_id=?", [.text(original.id.uuidString)])
        let damaged = try await trial()
        #expect(sourceIDs(damaged) == [second.id])
        #expect(damaged.notes.contains { $0.contains(original.title) && $0.contains("SHA-256") })
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(original.id.uuidString)])
        #expect(sourceIDs(try await trial()) == [original.id, second.id])
    }

    func setup(_ fixture: ArchiveFixture, mode: TravelMode = .rail, shapes: Bool = true,
        startLatitude: Double = 0, importsTimetable: Bool = true, suppliesShapeDistances: Bool = true,
        lastObservationTime: String = "00:10:00") async throws -> (LibrarySession, TripWorkspace, MovementCandidate) {
        let folder = fixture.root.appendingPathComponent("Authored-GTFS")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        var files = GTFSTests.files
        if !shapes {
            files["shapes.txt"] = nil
            files["trips.txt"] = Data(String(decoding: files["trips.txt"]!, as: UTF8.self)
                .replacingOccurrences(of: ",rs", with: ",").replacingOccurrences(of: ",bs", with: ",").utf8)
        }
        if !suppliesShapeDistances {
            for name in ["stop_times.txt", "shapes.txt"] {
                if let data = files[name] {
                    let rows = String(decoding: data, as: UTF8.self).split(separator: "\n")
                    files[name] = Data((rows.map { $0.split(separator: ",").dropLast().joined(separator: ",") }.joined(separator: "\n") + "\n").utf8)
                }
            }
        }
        if mode == .ferry { files["routes.txt"] = Data(String(decoding: files["routes.txt"]!, as: UTF8.self).replacingOccurrences(of: "r,a,Rail,2", with: "r,a,Ferry,4").utf8) }
        for (name, bytes) in files { try bytes.write(to: folder.appendingPathComponent(name)) }
        let library = try LibrarySession.create(at: fixture.library, title: "Authored GTFS stages")
        if importsTimetable { _ = try await library.importTransit(folder: folder, attribution: "Synthetic supplied shape and schedule") }
        let file = fixture.root.appendingPathComponent("Authored-stations.gpx")
        let text = "<gpx><trk><trkseg><trkpt lat='\(startLatitude)' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T\(lastObservationTime)Z</time></trkpt></trkseg></trk></gpx>"
        try Data(text.utf8).write(to: file)
        let source = try await library.importEvidence(at: file)
        let trip = try await library.saveTrip(title: "Authored stage trip", start: TripTests.start, end: TripTests.start.addingTimeInterval(1800),
            timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [source.id])
        _ = try await library.analyzeTrip(tripID: trip.trip.id)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let movement = try #require(workspace.analysis?.movements.first)
        return (library, workspace, movement)
    }
    @Test(arguments: [true, false])
    func railAndFerryStagesRetainPublishedCurvedGeometryReviewAndReopen(suppliesShapeDistances: Bool) async throws {
        for mode in [TravelMode.rail, .ferry] {
            let fixture = try ArchiveFixture(); defer { fixture.clean() }
            let (library, workspace, movement) = try await setup(fixture, mode: mode, suppliesShapeDistances: suppliesShapeDistances)
            let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
            let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
            let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
                datasetID: nil, boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: mode)], automaticallySelectSources: true)
            let item = try #require(preview.stages.first), selected = try #require(item.transitOptions.first)
            #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
            #expect(selected.option.legs.first?.geometry?.count == 3)
            #expect(selected.option.legs.first?.geometry?[1] == (try GeoCoordinate(latitude: 0.001, longitude: 0.001)))
            let saved = try await library.acceptRecallRouteStages(preview, choices: [.init(stageID: item.id, pathID: selected.id)], reason: "제공한 노선 형상과 시각을 직접 검토")
            #expect(saved.stages.first?.transitProposalID != nil && saved.stages.first?.transitReviewID != nil)
            let reopened = try LibrarySession.open(at: fixture.library)
            let states = try await reopened.recallRoutePartitionStates(tripID: workspace.revision.trip.id)
            #expect(states.count == 1 && states.first?.unknownStageCount == 0)
            #expect(states.first?.stages.first?.transitOptions.first?.option.legs.first?.geometry?.count == 3)
            let map = try await reopened.recallMapSnapshot(tripID: workspace.revision.trip.id)
            #expect(map.map.layers.contains { $0.kind == .reviewedHypothesis && $0.geometry.count == 3 })
            let coverage = try await reopened.recallRouteCoverage(tripID: workspace.revision.trip.id)
            #expect(coverage.records.first { $0.id == movement.id }?.state == .reviewed)
            let journal = try await reopened.startJournalDay(tripID: workspace.revision.trip.id, day: "2026-06-14")
            #expect(journal.revision.sources.routes?.contains { $0.kind == .transit && $0.parts.first?.geometry?.count == 3 } == true)
        }
    }
    @Test func aRetractedRailStageLeavesNoTrainOnTheMapAndCanBeSavedAgain() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, mode: .rail, suppliesShapeDistances: true)
        let tripID = workspace.revision.trip.id
        func prepare() async throws -> (RecallRouteStagePreview, [RecallRouteStageChoice]) {
            let preview = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id, datasetID: nil,
                boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .rail)], automaticallySelectSources: true)
            let item = try #require(preview.stages.first), selected = try #require(item.transitOptions.first)
            return (preview, [.init(stageID: item.id, pathID: selected.id)])
        }
        let (preview, choices) = try await prepare()
        let saved = try await library.acceptRecallRouteStages(preview, choices: choices, reason: "열차로 저장")
        _ = try await library.retractRecallRoutePartition(id: saved.id, reason: "자동 경로로 되돌림")
        #expect(try await library.recallRoutePartitionStates(tripID: tripID).isEmpty)
        let map = try await library.recallMapSnapshot(tripID: tripID)
        #expect(!map.map.layers.contains { $0.kind == .reviewedHypothesis })
        let journal = try await library.startJournalDay(tripID: tripID, day: "2026-06-14")
        #expect(journal.revision.sources.routes?.contains { $0.kind == .transit } != true)
        // The withdrawn train does not stand in the way of stages saved on the move again.
        let (again, next) = try await prepare()
        let resaved = try await library.acceptRecallRouteStages(again, choices: next, reason: "다시 열차로 저장")
        #expect(try await library.recallRoutePartitionStates(tripID: tripID).map(\.revision) == [resaved])
    }
    @Test func aRailStageTakenBackComesBackWithItsTrain() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, mode: .rail, suppliesShapeDistances: true)
        let tripID = workspace.revision.trip.id
        let preview = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id, datasetID: nil,
            boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .rail)], automaticallySelectSources: true)
        let item = try #require(preview.stages.first), selected = try #require(item.transitOptions.first)
        let saved = try await library.acceptRecallRouteStages(preview, choices: [.init(stageID: item.id, pathID: selected.id)], reason: "열차로 저장")
        let retracted = try await library.retractRecallRoutePartition(id: saved.id, reason: "자동 경로로 되돌림")
        let restored = try await library.restoreRecallRoutePartition(id: retracted.id, reason: "되돌리기 취소")
        let states = try await library.recallRoutePartitionStates(tripID: tripID)
        #expect(states.map(\.revision) == [restored] && states.first?.unknownStageCount == 0)
        let map = try await library.recallMapSnapshot(tripID: tripID)
        #expect(map.map.layers.contains { $0.kind == .reviewedHypothesis })
    }
    @Test func publishedRouteDoesNotCoverTheMissingApproachToAStation() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, startLatitude: 0.0002)
        let tripID = workspace.revision.trip.id
        let preview = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id,
            datasetID: nil, boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .rail)], automaticallySelectSources: true)
        let stage = try #require(preview.stages.first)
        let path = try #require(stage.transitOptions.first)
        let reviewed = try await library.acceptRecallRouteStages(preview, choices: [.init(stageID: stage.id, pathID: path.id)], reason: "합성 승강장 접근 공백")
        let map = try await library.recallMapSnapshot(tripID: tripID)
        let layer = try #require(map.map.layers.first { $0.kind == .reviewedHypothesis })
        #expect(layer.geometry.count == 3)
        #expect(layer.geometry.first == (try GeoCoordinate(latitude: 0, longitude: 0)))
        #expect(map.map.unknownPartCount == 1)
        let journal = try await library.startJournalDay(tripID: tripID, day: "2026-06-14")
        let route = try #require(journal.revision.sources.routes?.first)
        #expect(route.parts.map(\.state) == [.inferred, .unknown])
        #expect(route.parts.last?.geometry == nil)
        let proposalID = try #require(reviewed.stages.first?.transitProposalID)
        let exported = try await library.exportReviewedTransitRoute(proposalID: proposalID, to: fixture.root)
        let document = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: exported)) as? [String: Any])
        let feature = try #require((document["features"] as? [[String: Any]])?.first)
        let properties = try #require(feature["properties"] as? [String: Any])
        let geometry = try #require(feature["geometry"] as? [String: Any])
        #expect(properties["unrepresentedConnections"] as? [String] == ["approach"])
        #expect((geometry["coordinates"] as? [[[Double]]])?.map(\.count) == [3])
        let coverage = try await library.recallRouteCoverage(tripID: tripID)
        #expect(coverage.records.first { $0.id == movement.id }?.state == .partial)
    }
    @Test func timetableWithoutShapeStaysUnknownInsteadOfAirportOrHarbourChord() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, mode: .ferry, shapes: false)
        let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
            datasetID: nil, boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .ferry)], automaticallySelectSources: true)
        #expect(preview.stages.first?.transitOptions.isEmpty == true && preview.stages.first?.transportPaths.isEmpty == true)
        #expect(preview.stages.first?.unknownReason?.contains("시간표 후보") == true)
        #expect(preview.warnings.contains { $0.contains("형상이 없습니다") })
        #expect(try await library.transitRouteSnapshot().proposals.isEmpty)
    }

    @Test func nearbyScheduledTimesDoNotTreatAShortBurstAsACompleteRide() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, lastObservationTime: "00:00:03")
        // Both scheduled endpoints are within the existing 600-second clock window.
        // Their 600-second ride cannot describe the three-second observed interval.
        let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id,
            movementID: movement.id, datasetID: nil,
            boundaries: [.init(endObservationID: try #require(movement.pointIDs.last), mode: .rail)], automaticallySelectSources: true)
        let stage = try #require(preview.stages.first)
        #expect(stage.transitOptions.isEmpty && stage.transportPaths.isEmpty)
        #expect(stage.timetableCheckedWithoutMatch && !stage.timetableWithoutShape)
        #expect(preview.warnings.contains { $0.contains("예정 소요시간") })
    }

    @Test func nearbyTimetableWithNoMatchingServiceIsDistinguishedFromNoData() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, importsTimetable: false)
        let folder = fixture.root.appendingPathComponent("Authored-GTFS")
        let calendar = folder.appendingPathComponent("calendar.txt")
        let contents = try String(contentsOf: calendar, encoding: .utf8)
        try contents.replacingOccurrences(of: #"2026[0-9]{4}"#, with: "20270101", options: .regularExpression)
            .write(to: calendar, atomically: true, encoding: .utf8)
        let exceptions = folder.appendingPathComponent("calendar_dates.txt")
        if FileManager.default.fileExists(atPath: exceptions.path) {
            let text = try String(contentsOf: exceptions, encoding: .utf8)
            try text.replacingOccurrences(of: "2026", with: "2027").write(to: exceptions, atomically: true, encoding: .utf8)
        }
        _ = try await library.importTransit(folder: folder, attribution: "Synthetic future timetable")
        let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
            datasetID: nil, boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .rail)], automaticallySelectSources: true)
        let stage = try #require(preview.stages.first)
        #expect(stage.transitOptions.isEmpty && stage.transportPaths.isEmpty)
        #expect(stage.timetableCheckedWithoutMatch)
        #expect(stage.unknownReason?.contains("시간표를 대조했지만") == true)
    }

    @Test func automaticPhysicalRailSourcePrefersCloserAnchorsOverLaterImport() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, importsTimetable: false)
        let analysisID = try #require(workspace.analysis?.id)
        let tripID = workspace.revision.trip.id
        _ = try await library.reviewTripCandidate(tripID: tripID, analysisID: analysisID,
            candidateID: movement.id, decision: .accepted, title: "Authored rail evidence", mode: .rail,
            reason: "Synthetic test fixture")
        let day = try #require(TripRecallDay.days(for: workspace.revision.trip).first)
        let missing = try await library.previewRecallRailDay(tripID: tripID, analysisID: analysisID, day: day)
        #expect(missing.intervals.first?.outcome == .noSource && missing.intervals.first?.preview != nil)
        let bounding = fixture.root.appendingPathComponent("Bounding-but-unmatched.osm")
        try Data("""
        <osm><node id='1' lat='0.003' lon='0'/><node id='2' lat='0.003' lon='0.002'/>
        <node id='3' lat='-0.003' lon='0'/><node id='4' lat='-0.003' lon='0.002'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='railway' v='rail'/></way>
        <way id='20'><nd ref='3'/><nd ref='4'/><tag k='railway' v='rail'/></way></osm>
        """.utf8).write(to: bounding)
        _ = try await library.importNetwork(at: bounding, origin: .synthetic, includeTransportWays: true)
        let unmatched = try await library.previewRecallRailDay(tripID: tripID, analysisID: analysisID, day: day)
        #expect(unmatched.intervals.first?.outcome == .unmatched && unmatched.intervals.first?.options.isEmpty == true)
        func addRail(_ name: String, latitude: Double) async throws -> NetworkDataset {
            let file = fixture.root.appendingPathComponent(name)
            try Data("""
            <osm><node id='1' lat='\(latitude)' lon='0'/><node id='2' lat='\(latitude)' lon='0.002'/>
            <way id='10'><nd ref='1'/><nd ref='2'/><tag k='railway' v='rail'/></way></osm>
            """.utf8).write(to: file)
            return try await library.importNetwork(at: file, origin: .synthetic, includeTransportWays: true)
        }
        let close = try await addRail("Closer.osm", latitude: 0.0001)
        let far = try await addRail("Later-Farther.osm", latitude: 0.001)
        #expect(far.importedAt > close.importedAt)
        let db = fixture.library.appendingPathComponent("Archive.sqlite")
        let before = try Data(contentsOf: db)
        let boundaries = [RecallRouteStageBoundary(endObservationID: movement.pointIDs.last!, mode: .rail)]
        let explicit = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id,
            movementID: movement.id, datasetID: far.id, boundaries: boundaries, maximumSnapDistance: 150)
        let automatic = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id,
            movementID: movement.id, datasetID: nil, boundaries: boundaries, maximumSnapDistance: 150,
            automaticallySelectSources: true)
        let chosen = try #require(automatic.stages.first)
        let nearPath = try #require(chosen.transportPaths.first { $0.feasibleUnderProfile })
        let farPath = try #require(explicit.stages.first?.transportPaths.first { $0.feasibleUnderProfile })
        #expect(chosen.sourceDataset?.id == close.id && chosen.transitOptions.isEmpty)
        #expect(nearPath.snaps.map(\.distanceMeters).max()! < farPath.snaps.map(\.distanceMeters).max()!)
        let trial = try await library.previewRecallRailDay(tripID: workspace.revision.trip.id, analysisID: analysisID, day: day)
        let row = try #require(trial.intervals.first)
        #expect(row.outcome == .candidate)
        #expect(row.preview?.stages.first?.sourceDataset?.id == close.id)
        #expect(row.options.first?.geometry == [nearPath.geometry])
        #expect(row.preview?.sourceDigests == automatic.sourceDigests)
        let file = fixture.root.appendingPathComponent("Closer.osm")
        let fileBytes = try Data(contentsOf: file)
        let fileTrial = try await library.previewRecallRailFile(at: file, tripID: tripID, analysisID: analysisID, day: day)
        let fileRow = try #require(fileTrial.intervals.first)
        #expect(fileTrial.testedFile?.name == "Closer.osm")
        #expect(fileRow.outcome == .candidate && fileRow.options.first?.geometry == [nearPath.geometry])
        #expect(fileRow.preview == nil)
        #expect(try Data(contentsOf: file) == fileBytes)
        #expect(try Data(contentsOf: db) == before)
        let preview = try #require(row.preview)
        let option = try #require(row.options.first)
        let stage = try #require(preview.stages.first)
        let saved = try await library.acceptRecallRouteStages(preview,
            choices: [.init(stageID: stage.id, pathID: option.id)], reason: "Reviewed the authored physical rail candidate")
        #expect(saved.movementID == movement.id)
        let afterSave = try await library.previewRecallRailDay(tripID: workspace.revision.trip.id, analysisID: analysisID, day: day)
        #expect(afterSave.intervals.isEmpty)
    }
    /// A day trial over several covering rail files, one of them damaged and one elsewhere: with four
    /// workers the covering files are parsed side by side ahead of their turn, and the trial is the one a
    /// single worker gives.
    @Test func dayRailTrialParsesCoveringFilesSideBySideWithTheSameResult() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let (library, workspace, movement) = try await setup(fixture, importsTimetable: false)
        let analysisID = try #require(workspace.analysis?.id)
        let tripID = workspace.revision.trip.id
        _ = try await library.reviewTripCandidate(tripID: tripID, analysisID: analysisID,
            candidateID: movement.id, decision: .accepted, title: "Authored rail evidence", mode: .rail,
            reason: "Synthetic test fixture")
        let day = try #require(TripRecallDay.days(for: workspace.revision.trip).first)
        var added: [NetworkDataset] = []
        for (index, latitude) in [0.0003, 0.0001, 0.0002, 0.0005, 5.0].enumerated() {
            let file = fixture.root.appendingPathComponent("Rail-\(index).osm")
            try Data("""
            <osm><node id='1' lat='\(latitude)' lon='0'/><node id='2' lat='\(latitude)' lon='0.002'/>
            <way id='10'><nd ref='1'/><nd ref='2'/><tag k='railway' v='rail'/></way></osm>
            """.utf8).write(to: file)
            added.append(try await library.importNetwork(at: file, origin: .synthetic, includeTransportWays: true))
        }
        let db = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("UPDATE evidence_raw SET bytes=x'00' WHERE source_id=?", [.text(added[2].id.uuidString)])
        struct Seen: Equatable {
            let unreadable: Int, eligible: Int, outcomes: [String], details: [String], notes: [[String]]
            let source: [UUID?], options: [[String]], geometry: [[[[GeoCoordinate]]]]
        }
        func trial(workers: Int) async throws -> Seen {
            await library.useRoutingWorkers(workers)
            let found = try await library.previewRecallRailDay(tripID: tripID, analysisID: analysisID, day: day)
            return Seen(unreadable: found.unreadableSourceCount, eligible: found.eligibleCount,
                outcomes: found.intervals.map(\.outcome.rawValue), details: found.intervals.map(\.detail),
                notes: found.intervals.map(\.notes), source: found.intervals.map { $0.preview?.stages.first?.sourceDataset?.id },
                options: found.intervals.map { $0.options.map { "\($0.title) \($0.hasGaps) \($0.weakProximity)" } },
                geometry: found.intervals.map { $0.options.map(\.geometry) })
        }
        let before = await library.areasParsedAhead()
        let wide = try await trial(workers: 4)
        // The three readable covering files were parsed ahead; the damaged one and the far one were not.
        #expect(await library.areasParsedAhead() - before == 3)
        #expect(wide.unreadable == 1 && wide.outcomes == ["candidate"] && wide.source == [added[1].id])
        #expect(try await trial(workers: 1) == wide)
        #expect(try await trial(workers: 4) == wide)
    }

    @Test func intermediateLocationsCannotBeSilentlyDiscardedByTimetableMatch() throws {
        let feed = try GTFSReader.parse(GTFSTests.files)
        let leg = try #require(try feed.scheduledLegs(from: "A", to: "B", day: .init("20260614")).first)
        let option = TransitRouteOption(id: UUID(), legs: [leg], transferMinimumSeconds: nil,
            startDistanceMeters: 0, endDistanceMeters: 0, startTimeErrorSeconds: 0, endTimeErrorSeconds: 0,
            fitsEndpointConstraints: true, assumptions: [])
        let points = try [(0.0, 0.0, 0.0), (300.0, 0.1, 0.1), (600.0, 0.0, 0.002)].map { seconds, latitude, longitude in
            TrackObservation(sourceID: UUID(), segmentID: "authored", timestamp: TripTests.start.addingTimeInterval(seconds),
                coordinate: try .init(latitude: latitude, longitude: longitude), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "synthetic")
        }
        #expect(try !TransitShapeObservationMatch.fits(points: points, option: option, radius: 100, tolerance: 60))
        #expect(try TransitShapeObservationMatch.fits(points: [points[0], points[2]], option: option, radius: 100, tolerance: 60))
    }
    @Test func lateDepartureWindowIsAppliedBeforeCandidateLimit() throws {
        var files = GTFSTests.files
        files["agency.txt"] = Data("agency_id,agency_name,agency_url,agency_timezone\na,Fixture,https://example.org,UTC\n".utf8)
        var trips = "route_id,service_id,trip_id,shape_id\n", calls = "trip_id,arrival_time,departure_time,stop_id,stop_sequence,shape_dist_traveled\n"
        for index in 0...110 {
            let start = index == 110 ? 21 * 3600 : index * 60, end = start + 600
            func time(_ value: Int) -> String { String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
            trips += "r,s,trip-\(index),rs\n"
            calls += "trip-\(index),\(time(start)),\(time(start)),A,1,0\ntrip-\(index),\(time(end)),\(time(end)),B,2,2\n"
        }
        files["trips.txt"] = Data(trips.utf8); files["stop_times.txt"] = Data(calls.utf8)
        let feed = try GTFSReader.parse(files), start = TripTests.start.addingTimeInterval(21 * 3600)
        let results = try feed.scheduledLegs(from: "A", to: "B", day: .init("20260614"), limit: 1,
            departureWindow: .init(start: start.addingTimeInterval(-60), end: start.addingTimeInterval(60)))
        #expect(results.count == 1 && results.first?.tripID == "trip-110")
    }
}
