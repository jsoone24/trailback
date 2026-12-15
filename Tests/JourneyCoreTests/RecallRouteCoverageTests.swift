import Foundation
import Testing
@testable import JourneyCore

struct RecallRouteCoverageTests {
    @Test func targetedDrivingRecheckKeepsWalkingAndIsIdempotent() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "A.jpg")
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let id = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let url = f.root.appendingPathComponent("Road.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: url)
        let source = try await library.importNetwork(at: url, origin: .synthetic)
        let walking = try await library.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: source.id, mode: .walking)
        var old = try await library.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: source.id, mode: .driving)
        old.drivingTimingVersion = nil
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let database = try Database(url: archive, create: false)
        try database.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONEncoder().encode(old)), .text(old.id.uuidString)])
        let reopened = try LibrarySession.open(at: f.library)
        let plan = try await reopened.prepareRecallDrivingRecheck(tripID: id, revisionID: analysis.tripRevisionID, analysisID: analysis.id)
        #expect(plan.count == 1)
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movement.start) })
        let baseline = try await reopened.currentDrivingRecheckCoverage(plan: plan, day: day)
        #expect(baseline.records.first { $0.id == movement.id }?.state == .candidate)
        let batch = try #require(plan.batches.first)
        let before = try FileDigest.sha256(of: archive)
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await reopened.recheckRecallDrivingBatch(batch, plan: plan)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try FileDigest.sha256(of: archive) == before)
        let result = try await reopened.recheckRecallDrivingBatch(batch, plan: plan)
        #expect(result.checked == 1 && result.candidates == 1 && result.skipped == 0)
        let final = try await reopened.currentDrivingRecheckCoverage(plan: plan, day: day)
        let comparison = try RecallDrivingDayComparison(day: day, before: baseline, after: final, recalculated: result.checked)
        #expect(comparison.recalculated == 1 && comparison.newCandidates.isEmpty) // Existing walk already explains this interval.
        let saved = try await reopened.routingSnapshot()
        #expect(saved.reviews.isEmpty && saved.proposals.contains(walking) && saved.proposals.contains(old))
        let fresh = try #require(saved.proposals.first { $0.mode == .driving && $0.hasCurrentTiming })
        #expect(fresh.points == old.points && fresh.datasetID == old.datasetID)
        let alternatives = try await reopened.recallRoadModeAlternatives(tripID: id, displayedProposalID: walking.id)
        #expect(Set(alternatives.compactMap(\.roadProposalID)) == [walking.id, fresh.id])
        let after = try FileDigest.sha256(of: archive)
        #expect(try await reopened.recheckRecallDrivingBatch(batch, plan: plan).checked == 0)
        #expect(try await reopened.prepareRecallDrivingRecheck(tripID: id, revisionID: analysis.tripRevisionID, analysisID: analysis.id).count == 0)
        #expect(try FileDigest.sha256(of: archive) == after)
    }

    @Test func olderDrivingTimingStaysInReviewHistoryButCannotBeReusedOrRendered() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "A.jpg")
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let id = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let url = f.root.appendingPathComponent("Road.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: url)
        let source = try await library.importNetwork(at: url, origin: .synthetic)
        var saved = try await library.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: source.id, mode: .driving)
        let option = try #require(saved.options.first)
        let review = try await library.reviewRoadRoute(proposalID: saved.id, pathID: option.id, reason: "Synthetic historical review")
        saved.drivingTimingVersion = nil
        let database = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("UPDATE entities SET payload=? WHERE id=?", [.data(JSONEncoder().encode(saved)), .text(saved.id.uuidString)])
        let reopened = try LibrarySession.open(at: f.library)
        #expect(try await reopened.routingSnapshot().review(for: saved.id) == review)
        #expect(try await reopened.prepareRecallDrivingRecheck(tripID: id, revisionID: analysis.tripRevisionID, analysisID: analysis.id).count == 0)
        #expect(try await reopened.recallMapSnapshot(tripID: id, includeRoadCandidates: true).map.layers.allSatisfy { $0.roadProposalID != saved.id })
        let coverage = try await reopened.recallRouteCoverage(tripID: id)
        #expect(coverage.records.first { $0.id == movement.id }?.detail.contains("이전 차량 속도") == true)
        await #expect(throws: LibraryError.self) {
            try await reopened.reviewRoadRoute(proposalID: saved.id, pathID: option.id, reason: "Cannot reuse older timing")
        }
        let recalculated = try await reopened.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: source.id, mode: .driving)
        #expect(recalculated.id != saved.id && recalculated.hasCurrentTiming)
        #expect(try await reopened.recallMapSnapshot(tripID: id, includeRoadCandidates: true).map.layers.contains { $0.roadProposalID == recalculated.id })
        #expect(try await reopened.routingSnapshot().review(for: saved.id) == review)
    }

    @Test func acceptedMovementModeSelectsMatchingMapAndCalculationWithoutPromotingItToObserved() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        let photo = try helper.photo(f, "A.jpg")
        let digest = try FileDigest.sha256(of: photo)
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let road = f.root.appendingPathComponent("Road.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: road)
        let source = try await library.importNetwork(at: road, origin: .synthetic)
        let walking = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: source.id, mode: .walking)
        let driving = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: source.id, mode: .driving)
        func select(_ mode: TravelMode, in session: LibrarySession) async throws {
            _ = try await session.reviewTripCandidate(tripID: tripID, analysisID: analysis.id, candidateID: movement.id,
                decision: .accepted, title: "Synthetic reviewed mode", mode: mode, reason: "Authored evidence")
        }
        func lines(_ session: LibrarySession) async throws -> [RecallMapLayer] {
            try await session.recallMapSnapshot(tripID: tripID, includeRoadCandidates: true).map.layers.filter { $0.roadProposalID != nil }
        }
        #expect(try await lines(library).compactMap(\.roadProposalID) == [walking.id])
        try await select(.road, in: library)
        let reopened = try LibrarySession.open(at: f.library)
        let vehicle = try #require(try await lines(reopened).first)
        #expect(vehicle.roadProposalID == driving.id && vehicle.kind == .unreviewedHypothesis)
        #expect(vehicle.displaying(dayKey: "local-day").movementID == movement.id)
        let selected = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(selected.records.first { $0.id == movement.id }?.proposalID == driving.id)
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let beforeComparison = try FileDigest.sha256(of: archive)
        let comparison = try await reopened.recallRoadModeAlternatives(tripID: tripID, displayedProposalID: driving.id)
        #expect(Set(comparison.compactMap(\.roadMode)) == [.walking, .driving])
        #expect(Set(comparison.compactMap(\.roadProposalID)) == [walking.id, driving.id])
        #expect(comparison.allSatisfy {
            $0.kind == .unreviewedHypothesis && $0.observationIDs == driving.points.map(\.id) && $0.movementID == movement.id
        })
        for layer in comparison {
            let proposal = layer.roadMode == .walking ? walking : driving
            let option = try #require(proposal.options.first { layer.id.hasSuffix($0.id.uuidString) })
            let timing = try #require(layer.displaying(dayKey: "other day").roadTiming)
            #expect(timing.distanceMeters == option.path.distanceMeters)
            #expect(timing.minimumSeconds == option.path.minimumDurationUnderProfile)
            #expect(timing.repeatedDirectedEdges == option.path.repeatedDirectedEdgeCount)
        }
        #expect(comparison.first { $0.roadMode == .driving }?.geometry == vehicle.geometry)
        #expect(try await lines(reopened).compactMap(\.roadProposalID) == [driving.id])
        #expect(try FileDigest.sha256(of: archive) == beforeComparison)

        // A path already reviewed before a later correction must not mask the new mode.
        try await select(.walking, in: reopened)
        let walkPath = try #require(walking.options.first).id
        let past = try await reopened.reviewRoadRoute(proposalID: walking.id, pathID: walkPath, reason: "Synthetic earlier walk")
        try await select(.road, in: reopened)
        let afterCorrection = try LibrarySession.open(at: f.library)
        let corrected = try await lines(afterCorrection)
        #expect(corrected.count == 1 && corrected.first?.roadProposalID == driving.id && corrected.first?.kind == .unreviewedHypothesis)
        #expect(try await afterCorrection.routingSnapshot().review(for: walking.id)?.id == past.id)
        let correctedCoverage = try await afterCorrection.recallRouteCoverage(tripID: tripID)
        #expect(correctedCoverage.records.first { $0.id == movement.id }?.proposalID == driving.id)
        await #expect(throws: LibraryError.self) {
            try await afterCorrection.reviewRoadRoute(proposalID: walking.id, pathID: walkPath, reason: "Conflicting selection")
        }

        try await select(.cycling, in: reopened)
        #expect(try await lines(reopened).isEmpty)
        let pending = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(pending.records.first { $0.id == movement.id }?.state == .notCalculated)
        let plan = try await reopened.prepareRegionalRecallRoadRouting(tripID: tripID)
        let tasks = plan.assignments.map(\.task).filter { $0.movementID == movement.id }
        #expect(tasks.map(\.mode) == [.cycling])
        let bike = try #require(try await reopened.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: source.id, tasks: tasks).first)
        #expect(try await lines(reopened).compactMap(\.roadProposalID) == [bike.id])

        try await select(.rail, in: reopened)
        #expect(try await lines(reopened).isEmpty)
        let rail = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(rail.records.first { $0.id == movement.id }?.state == .needsEvidence)
        let railPlan = try await reopened.prepareRegionalRecallRoadRouting(tripID: tripID)
        #expect(!railPlan.assignments.contains { $0.task.movementID == movement.id })

        try await select(.unknown, in: reopened)
        #expect(try await lines(reopened).compactMap(\.roadProposalID) == [walking.id])
        #expect(try await reopened.routingSnapshot().proposals.count == 3)
        #expect(try FileDigest.sha256(of: photo) == digest)
    }

    @Test func dailyCoverageComparisonPreservesTravelBoundariesAndCountsOnlyDrawableReviewedTransport() throws {
        let first = TripTests.start, boundary = first.addingTimeInterval(60), end = first.addingTimeInterval(120)
        let days = [TripRecallDay(id: "day-1", number: 1, interval: .init(start: first, end: boundary)),
                    TripRecallDay(id: "day-2", number: 2, interval: .init(start: boundary, end: end))]
        func record(_ state: RecallRouteCoverage.State, from: Date, to: Date) -> RecallRouteCoverage {
            .init(id: UUID(), start: from, end: to, kind: .movement, state: state, detail: "fixture", availableDatasetIDs: [], proposalID: nil)
        }
        let crossing = record(.calculationFailed, from: boundary.addingTimeInterval(-1), to: boundary.addingTimeInterval(1))
        let snapshot = RecallRouteCoverageSnapshot(tripRevisionID: UUID(), analysisID: UUID(), records: [
            record(.restrictedAccess, from: first, to: boundary), crossing, record(.calculatedTimeConflict, from: boundary, to: end)
        ], warnings: [])
        let points = [try GeoCoordinate(latitude: 1, longitude: 1), try GeoCoordinate(latitude: 1, longitude: 1.1)]
        let ferry = RecallMapLayer(id: "ferry", dayKey: nil, start: first, end: boundary, geometry: points,
            observationIDs: [], kind: .reviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil, transportMode: "ferry")
        let unknown = RecallMapLayer(id: "unknown", dayKey: nil, start: boundary, end: end, geometry: [],
            observationIDs: [], kind: .reviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil, transportMode: "rail")
        let unreviewed = RecallMapLayer(id: "unreviewed", dayKey: nil, start: boundary, end: end, geometry: points,
            observationIDs: [], kind: .unreviewedHypothesis, title: "fixture", attribution: "fixture", licenseURL: nil, transportMode: "flight")
        let map = RecallMapSnapshot(layers: [ferry, unknown, unreviewed], gapCount: 0, unknownPartCount: 1, multiDayRouteCount: 0, warnings: [])
        let result = snapshot.dailySummaries(for: days, map: map)
        #expect(result.map(\.id) == days.map(\.id))
        #expect(result.map { $0[.restrictedAccess] } == [1, 0])
        #expect(result.map { $0[.calculationFailed] } == [1, 1])
        #expect(result.map { $0[.calculatedTimeConflict] } == [0, 1])
        #expect(result.map(\.reviewedTransportCount) == [1, 0])
        #expect(snapshot.dailySummaries(for: days, map: nil).allSatisfy { $0.reviewedTransportCount == nil })
    }

    @Test func retainedRoadBatchRejectsDuplicateIntervalsAndRollsBackIfSecondInsertFails() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let library = try LibrarySession.create(at: f.library, title: "Two generated movements")
        let track = f.root.appendingPathComponent("Two.gpx")
        try Data("""
        <gpx><trk><trkseg><trkpt lat="0" lon="0"><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat="0" lon="0.002"><time>2026-06-14T00:05:00Z</time></trkpt></trkseg>
        <trkseg><trkpt lat="0.01" lon="0"><time>2026-06-14T00:20:00Z</time></trkpt>
        <trkpt lat="0.01" lon="0.002"><time>2026-06-14T00:25:00Z</time></trkpt></trkseg></trk></gpx>
        """.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Two intervals", start: TripTests.start, end: TripTests.start.addingTimeInterval(1800),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let id = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: id)
        let movements = analysis.movements.filter { $0.pointIDs.count == 2 && $0.end.timeIntervalSince($0.start) == 300 }
        try #require(movements.count == 2)
        func source(_ name: String, longitude: String) async throws -> NetworkDataset {
            let url = f.root.appendingPathComponent(name)
            try Data("""
            <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="\(longitude)"/>
            <node id="3" lat="0.01" lon="0"/><node id="4" lat="0.01" lon="\(longitude)"/>
            <way id="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
            <way id="2"><nd ref="3"/><nd ref="4"/><tag k="highway" v="residential"/></way></osm>
            """.utf8).write(to: url)
            return try await library.importNetwork(at: url, origin: .synthetic)
        }
        let small = try await source("Small.osm", longitude: "0.0001")
        for movement in movements {
            for mode in [RoadMode.walking, .driving] {
                let attempt = try await library.proposeRoadRoute(tripID: id, movementID: movement.id, datasetID: small.id,
                    mode: mode, maximumSnapDistance: 20)
                #expect(attempt.options.isEmpty)
            }
        }
        // An inventory warmed by the overview must not hide a new source imported by another connection.
        let other = try LibrarySession.open(at: f.library)
        _ = try await other.recallRouteCoverage(tripID: id)
        let comparisonDay = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movements[0].start) })
        let originalInventory = try await other.prepareDayRetainedRoadInventory(tripID: id, expectedRevisionID: trip.id,
            analysisID: analysis.id, day: comparisonDay)
        _ = try await source("Full.osm", longitude: "0.002")
        let changedInventory = try await other.prepareDayRetainedRoadInventory(tripID: id, expectedRevisionID: trip.id,
            analysisID: analysis.id, day: comparisonDay)
        #expect(originalInventory.version != nil && changedInventory.version != nil && originalInventory.version != changedInventory.version)
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let hash = try FileDigest.sha256(of: archive)
        let ids = Set(movements.map(\.id))
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movements[0].start) })
        let inventory = try await library.prepareDayRetainedRoadAlternatives(tripID: id, expectedRevisionID: trip.id,
            analysisID: analysis.id, day: day)
        let reloaded = try await other.prepareDayRetainedRoadAlternatives(tripID: id, expectedRevisionID: trip.id, analysisID: analysis.id, day: day)
        #expect(reloaded.map(\.id) == inventory.map(\.id))
        #expect(reloaded.map { Set($0.availableDatasetIDs) } == inventory.map { Set($0.availableDatasetIDs) })
        let freshOverview = try await other.recallRouteCoverage(tripID: id)
        let warmed = try await other.prepareDayRetainedRoadAlternatives(tripID: id, expectedRevisionID: trip.id, analysisID: analysis.id, day: day)
        #expect(warmed.map(\.id) == freshOverview.records.filter { $0.canRetryRetainedRoad && day.overlaps(start: $0.start, end: $0.end) }.map(\.id))
        #expect(warmed.map(\.state) == inventory.map(\.state))
        #expect(inventory.map(\.start) == inventory.map(\.start).sorted())
        #expect(ids.isSubset(of: Set(inventory.map(\.id))))
        await #expect(throws: LibraryError.self) {
            try await library.prepareDayRetainedRoadAlternatives(tripID: id, expectedRevisionID: UUID(), analysisID: analysis.id, day: day)
        }
        // The hops of one source are matched side by side and give, apart from fresh ids, what one by one gives.
        func described(_ row: RetainedRoadTrial.Result) -> String {
            let text = "\(row.movementID) \(row.mode) \(row.datasetID) \(row.sourceTitle) \(row.radiusMeters) \(String(describing: row.candidate))" +
                " \(row.portions) \(String(describing: row.pace)) \(String(describing: row.timing)) \(String(describing: row.timingBasis))" +
                " \(String(describing: row.reason))"
            return row.candidate.map { text.replacingOccurrences(of: $0.id.uuidString, with: "path") } ?? text
        }
        var widths: [[String]] = []
        for width in [1, 4] {
            await library.useRoutingWorkers(width)
            let page = try await library.previewRetainedRoadAlternatives(tripID: id, analysisID: analysis.id, movementIDs: ids, limit: 48)
            widths.append(page.results.map(described) + ["\(page.untestedCount)"])
        }
        #expect(widths[0] == widths[1] && widths[0].count == 5)
        let trial = try await library.previewRetainedRoadAlternatives(tripID: id, analysisID: analysis.id, movementIDs: ids, limit: 48)
        let starts = Dictionary(uniqueKeysWithValues: movements.map { ($0.id, $0.start) })
        let rows = trial.results
        #expect(rows.map { starts[$0.movementID] } == rows.sorted {
            (starts[$0.movementID]!, $0.mode.rawValue) < (starts[$1.movementID]!, $1.mode.rawValue)
        }.map { starts[$0.movementID] })
        func key(_ row: RetainedRoadTrial.Result) -> String { "\(row.movementID):\(row.mode.rawValue):\(row.datasetID)" }
        var paged: [String] = []
        for offset in stride(from: 0, to: rows.count, by: 3) {
            let page = try await library.previewRetainedRoadAlternatives(tripID: id, analysisID: analysis.id, movementIDs: ids, offset: offset, limit: 3)
            paged += page.results.map(key)
            #expect(page.untestedCount == rows.count - paged.count)
        }
        #expect(paged == rows.map(key) && paged.count == Set(paged).count)
        #expect(try FileDigest.sha256(of: archive) == hash)
        let results = trial.results.filter { $0.candidate != nil && $0.mode == .walking }
        try #require(results.count == 2)
        #expect(Set(results.map(\.movementID)) == ids)
        await #expect(throws: LibraryError.self) { try await library.saveRetainedRoadAlternatives([results[0], results[0]]) }
        let db = try Database(url: archive, create: false)
        try db.execute("""
            CREATE TRIGGER reject_second_trial BEFORE INSERT ON entities WHEN NEW.kind='roadProposal'
            AND json_extract(CAST(NEW.payload AS TEXT), '$.movementID') = '\(results[1].movementID.uuidString)'
            BEGIN SELECT RAISE(ABORT,'second route insert failed'); END
            """)
        let before = try db.rows("SELECT payload FROM entities ORDER BY rowid")
        await #expect(throws: (any Error).self) { try await library.saveRetainedRoadAlternatives(results) }
        #expect(try db.rows("SELECT payload FROM entities ORDER BY rowid") == before)
        try db.execute("DROP TRIGGER reject_second_trial")
        let saved = try await library.saveRetainedRoadAlternatives(results)
        #expect(saved.map(\.movementID) == results.map(\.movementID))
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: id, includeRoadCandidates: true)
        #expect(Set(map.map.layers.compactMap(\.roadProposalID)) == Set(saved.map(\.id)))
    }

    @Test func retainedAlternateTrialIsReadOnlyAndSaveIsExactAndIdempotent() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        let photo = try helper.photo(f, "Start.jpg")
        _ = try helper.photo(f, "End.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let small = f.root.appendingPathComponent("Small.osm")
        try Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.0001"/>
        <node id="3" lat="0" lon="0.0019"/><node id="4" lat="0" lon="0.002"/>
        <way id="1"><nd ref="1"/><nd ref="2"/><tag k="highway" v="residential"/></way>
        <way id="2"><nd ref="3"/><nd ref="4"/><tag k="highway" v="residential"/></way></osm>
        """.utf8).write(to: small)
        let first = try await library.importNetwork(at: small, origin: .synthetic)
        let failed = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id,
            datasetID: first.id, mode: .walking, maximumSnapDistance: 25)
        #expect(failed.options.isEmpty && !failed.isPartial)
        let large = f.root.appendingPathComponent("Large.osm")
        let raw = Data(RoutingPersistenceTests.xml.utf8)
        try raw.write(to: large)
        let alternate = try await library.importNetwork(at: large, origin: .synthetic)
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let before = try FileDigest.sha256(of: archive)
        let original = try FileDigest.sha256(of: photo)
        let trial = try await library.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id])
        #expect(try FileDigest.sha256(of: archive) == before)
        #expect(trial.results.contains { $0.usesOriginalSource && $0.candidate == nil })
        let option = try #require(trial.results.first { $0.candidate != nil })
        #expect(option.mode == .walking && option.radiusMeters == 25 && !option.usesOriginalSource)
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movement.start) })
        let dayPreview = try #require(try await library.previewDayRetainedRoadAlternatives(tripID: tripID,
            expectedRevisionID: analysis.tripRevisionID, analysisID: analysis.id, day: day))
        #expect(dayPreview.records.map(\.id) == [movement.id])
        let firstPage = try #require(try await library.previewDayRetainedRoadAlternatives(tripID: tripID,
            expectedRevisionID: analysis.tripRevisionID, analysisID: analysis.id, day: day, initialLimit: 1))
        #expect(firstPage.trial.results.count == 1 && firstPage.trial.untestedCount > 0)
        let remainder = try await library.previewRetainedRoadAlternatives(tripID: tripID,
            analysisID: analysis.id, movementIDs: [movement.id], offset: 1, limit: 48)
        let paged = firstPage.trial.results + remainder.results
        #expect(remainder.untestedCount == 0 && paged.map(\.datasetID) == dayPreview.trial.results.map(\.datasetID))
        #expect(paged.map { $0.candidate?.geometry } == dayPreview.trial.results.map { $0.candidate?.geometry })

        let dayOption = try #require(dayPreview.trial.results.first { $0.candidate != nil })
        #expect(dayOption.datasetDigest == option.datasetDigest && dayOption.datasetID == option.datasetID)
        #expect(dayOption.candidate?.geometry == option.candidate?.geometry && dayOption.candidate?.wayIDs == option.candidate?.wayIDs)
        #expect(try FileDigest.sha256(of: archive) == before)
        await #expect(throws: LibraryError.self) {
            try await library.previewDayRetainedRoadAlternatives(tripID: tripID,
                expectedRevisionID: UUID(), analysisID: analysis.id, day: day)
        }
        let db = try Database(url: archive, create: false)
        // Even when the trial uses the other graph, do not trust previously
        // validated source bounds if another connection changed the original.
        let originalBytes = try await library.rawNetwork(datasetID: first.id)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed".utf8)), .text(first.id.uuidString)])
        let changed = try await library.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id])
        #expect(changed.results.isEmpty && changed.unavailableSourceCount == 1)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(originalBytes), .text(first.id.uuidString)])
        let restored = try await library.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id])
        #expect(restored.results.contains { $0.candidate != nil } && restored.unavailableSourceCount == 0)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(alternate.id.uuidString)])
        let corruptPreview = try await library.previewDayRetainedRoadAlternatives(tripID: tripID,
            expectedRevisionID: analysis.tripRevisionID, analysisID: analysis.id, day: day)
        #expect(corruptPreview?.trial.results.contains { $0.candidate != nil } != true)
        await #expect(throws: LibraryError.self) { try await library.saveRetainedRoadAlternative(option) }
        #expect(try await library.routingSnapshot().proposals.map(\.id) == [failed.id])
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(raw), .text(alternate.id.uuidString)])
        let saved = try await library.saveRetainedRoadAlternative(option)
        #expect(saved.points == failed.points && saved.maximumSnapDistance == 25 && saved.datasetID == alternate.id)
        #expect(saved.options.first?.path.geometry == option.candidate?.geometry)
        let duplicate = try await library.saveRetainedRoadAlternative(option)
        #expect(duplicate.id == saved.id)
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: tripID, includeRoadCandidates: true).map
        #expect(map.layers.contains { $0.roadProposalID == saved.id && $0.kind == .unreviewedHypothesis })
        #expect(try await reopened.routingSnapshot().proposals.map(\.id) == [failed.id, saved.id])
        _ = try await reopened.reviewRoadRoute(proposalID: saved.id, pathID: saved.options.first?.id, reason: "Generated review")
        await #expect(throws: LibraryError.self) { try await reopened.saveRetainedRoadAlternative(option) }
        #expect(try await reopened.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id]).results.isEmpty)
        // The map can be paging while another library connection, or this same
        // connection, changes the trip. Never keep serving the old revision.
        let now = try await reopened.saveTrip(id: tripID, title: "Changed elsewhere", start: trip.trip.start,
            end: trip.trip.end, timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs, evidenceSourceIDs: trip.trip.evidenceSourceIDs)
        await #expect(throws: LibraryError.self) {
            try await library.previewDayRetainedRoadAlternatives(tripID: tripID, expectedRevisionID: trip.id, analysisID: analysis.id, day: day)
        }
        _ = try await library.saveTrip(id: tripID, title: "Changed here", start: trip.trip.start, end: trip.trip.end,
            timeZoneID: trip.trip.timeZoneID, photoIDs: trip.trip.photoIDs, evidenceSourceIDs: trip.trip.evidenceSourceIDs)
        await #expect(throws: LibraryError.self) {
            try await library.previewDayRetainedRoadAlternatives(tripID: tripID, expectedRevisionID: now.id, analysisID: analysis.id, day: day)
        }
        #expect(try FileDigest.sha256(of: photo) == original)
    }

    @Test func railOnlyExtractDoesNotClaimRoadCoverageOrBlockAlternateRoadRetry() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "Start.jpg")
        _ = try helper.photo(f, "End.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let railway = f.root.appendingPathComponent("Rail.osm")
        try Data("""
        <osm><node id="1" lat="0" lon="0"/><node id="2" lat="0" lon="0.002"/>
        <way id="1"><nd ref="1"/><nd ref="2"/><tag k="railway" v="rail"/></way></osm>
        """.utf8).write(to: railway)
        let rail = try await library.importNetwork(at: railway, origin: .synthetic, includeTransportWays: true)
        let reopened = try LibrarySession.open(at: f.library)
        let storedRail = try #require(try await reopened.networkDatasets().first)
        #expect(storedRail.verifiedRoadSubsetMetadata?.result == .noRoads && !storedRail.needsCoveragePreparation)
        #expect(try await reopened.roadNetworkExtent(dataset: storedRail) == nil)
        let old = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id,
            datasetID: rail.id, mode: .walking, maximumSnapDistance: 25)
        #expect(old.options.isEmpty)
        let emptyPlan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID)
        #expect(emptyPlan.missingNetworkMovementIDs.contains(movement.id))
        let coverage = try await library.recallRouteCoverage(tripID: tripID)
        #expect(coverage.records.first { $0.id == movement.id }?.state == .missingNetwork)
        #expect(coverage.warnings.isEmpty)
        let road = f.root.appendingPathComponent("Road.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: road)
        let street = try await library.importNetwork(at: road, origin: .synthetic)
        let retryCoverage = try await library.recallRouteCoverage(tripID: tripID)
        let historical = try #require(retryCoverage.records.first { $0.id == movement.id })
        #expect(historical.state == .notCalculated && historical.calculationNotes.isEmpty)
        #expect(historical.detail.contains("현재 범위에 맞는 자료로는 아직 계산하지 않았습니다"))
        #expect(historical.canRetryRetainedRoad)
        #expect(historical.availableDatasetIDs == [street.id])
        let day = try #require(try TripRecallDay.days(for: trip.trip).first)
        let dayRetry = try await library.previewDayRetainedRoadAlternatives(tripID: tripID,
            expectedRevisionID: analysis.tripRevisionID, analysisID: analysis.id, day: day)
        #expect(dayRetry?.records.contains { $0.id == movement.id } == true)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: tripID, preferredDatasetID: rail.id)
        let task = try #require(plan.assignments.first { $0.task.movementID == movement.id })
        #expect(task.datasetIDs == [street.id])
        let trial = try await library.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id])
        try #require(trial.results.count == 1)
        let option = try #require(trial.results.first)
        #expect(!option.usesOriginalSource && option.candidate != nil)
        let saved = try await library.saveRetainedRoadAlternative(option)
        #expect(saved.datasetID == street.id && saved.points == old.points)
        let layers = try await library.recallMapSnapshot(tripID: tripID, includeRoadCandidates: true).map.layers
        let layer = try #require(layers.first { $0.roadProposalID == saved.id })
        #expect(layer.displaying(dayKey: "different-display-day").roadSourceTitle == street.title)
        #expect(try await library.network(datasetID: rail.id).ways.first?.tags["railway"] == "rail")
    }

    @Test func legacyFailureCanRecoverFromItsOriginalSourceAndReopenAsAReviewCandidate() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        _ = try helper.photo(f, "Start.jpg")
        _ = try helper.photo(f, "End.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await helper.trip(f)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let road = f.root.appendingPathComponent("Road.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: road)
        let source = try await library.importNetwork(at: road, origin: .synthetic)
        let current = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id,
            datasetID: source.id, mode: .walking, maximumSnapDistance: 25)
        try #require(current.options.contains { $0.path.feasibleUnderProfile == true })
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let db = try Database(url: archive, create: false)
        try db.execute("""
            UPDATE entities SET payload = CAST(json_set(CAST(payload AS TEXT), '$.options', json('[]'),
                '$.requestSignature', 'legacy-negative', '$.unknownReason', 'Legacy failure') AS BLOB) WHERE id = ?
            """, [.text(current.id.uuidString)])
        let before = try FileDigest.sha256(of: archive)
        let trial = try await library.previewRetainedRoadAlternatives(tripID: tripID, analysisID: analysis.id, movementIDs: [movement.id])
        #expect(try FileDigest.sha256(of: archive) == before)
        try #require(trial.results.count == 1)
        let option = try #require(trial.results.first)
        #expect(option.usesOriginalSource && option.candidate != nil)
        let saved = try await library.saveRetainedRoadAlternative(option)
        #expect(saved.id != current.id && saved.datasetID == source.id && saved.points == current.points)
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: tripID, includeRoadCandidates: true).map
        #expect(map.layers.contains { $0.roadProposalID == saved.id && $0.kind == .unreviewedHypothesis })
    }

    @Test func sourceExtentNeverRejectsASnappableSphericalEdgeInterior() async throws {
        for coordinates in [[(60.0, -5.0), (60.0, 5.0)], [(0.0, -170.0), (0.0, 0.0), (0.0, 170.0)]] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let library = try LibrarySession.create(at: f.library, title: "Generated spherical extent")
            let nodes = coordinates.enumerated().map { "<node id='\($0.offset + 1)' lat='\($0.element.0)' lon='\($0.element.1)'/>" }.joined()
            let refs = coordinates.indices.map { "<nd ref='\($0 + 1)'/>" }.joined()
            let file = f.root.appendingPathComponent("Generated.osm")
            try Data(("<osm>" + nodes + "<way id='1'>" + refs + "<tag k='highway' v='residential'/></way></osm>").utf8).write(to: file)
            let dataset = try await library.importNetwork(at: file, origin: .synthetic)
            let graph = try await library.network(datasetID: dataset.id)
            for (first, last) in zip(coordinates, coordinates.dropFirst()) {
                let a = try GeoCoordinate(latitude: first.0, longitude: first.1)
                let b = try GeoCoordinate(latitude: last.0, longitude: last.1)
                let interior = try #require(GeoMath.interpolate(a, b, fraction: 0.5))
                let attachment = try NetworkSnapper.attach([interior], to: graph, mode: .walking, maximumDistance: 1)
                #expect(!attachment.snaps[0].isEmpty)
                #expect(try await library.networkExtent(datasetID: dataset.id).contains(interior, marginMeters: 1))
            }
        }
    }

    @Test func completePhotoEndpointsWithGPSStageBoundaryAreNotMisclassifiedAsMissingTails() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let photos = PhotoGPSEvidenceTests()
        _ = try photos.photo(f, "A.jpg")
        _ = try photos.photo(f, "B.jpg", time: "2026:06:14 00:10:00", coordinate: (0, 0.004))
        let (library, initial) = try await photos.trip(f)
        let gpx = f.root.appendingPathComponent("Generated.gpx")
        try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0.00002'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.002'><time>2026-06-14T00:05:00Z</time></trkpt><trkpt lat='0' lon='0.004'><time>2026-06-14T00:10:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
        let source = try await library.importEvidence(at: gpx)
        _ = try await library.saveTrip(id: initial.trip.id, title: initial.trip.title, start: initial.trip.start,
            end: initial.trip.end, timeZoneID: "UTC", photoIDs: initial.trip.photoIDs, evidenceSourceIDs: [source.id])
        let analysis = try await library.analyzeTrip(tripID: initial.trip.id, includePhotoGPS: true)
        let workspace = try await library.tripWorkspace(tripID: initial.trip.id)
        let photoSource = try #require(workspace.observations.first { $0.origin == .photoGPS }?.sourceID)
        let movement = try #require(analysis.movements.first { $0.sourceID == photoSource })
        #expect(movement.pointIDs.count == 2)
        let file = f.root.appendingPathComponent("Generated.osm")
        try Data("<osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.002'/><node id='3' lat='0' lon='0.004'/><way id='1'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='foot' v='no'/></way><way id='2'><nd ref='2'/><nd ref='3'/><tag k='highway' v='footway'/></way></osm>".utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let original = try await library.prepareRecallRouteStages(tripID: initial.trip.id, movementID: movement.id,
            datasetID: dataset.id, boundaries: [.init(endObservationID: movement.pointIDs.last!, mode: .unknown)])
        #expect(original.input.points.count == 3)
        let preview = try await library.prepareRecallRouteStages(tripID: initial.trip.id, movementID: movement.id,
            datasetID: dataset.id, boundaries: [.init(endObservationID: original.input.points[1].id, mode: .road),
                .init(endObservationID: original.input.points[2].id, mode: .walking)], maximumSnapDistance: 5)
        _ = try await library.acceptRecallRouteStages(preview, choices: RecallRouteStageAcceptanceTests().choices(preview), reason: "Generated photo plus GPS stages")
        let result = try await library.recallRouteCoverage(tripID: initial.trip.id)
        #expect(result.records.first { $0.id == movement.id }?.state == .reviewed)
    }
    @Test func completeStagePartitionsAndUnknownTransfersHaveDifferentCoverage() async throws {
        for offset in [false, true] {
            let f = try ArchiveFixture(); defer { f.clean() }
            let (library, workspace, movement, dataset, points) = try await RecallRouteStagePreviewTests().setup(f, offsetTransfer: offset)
            let preview = try await library.prepareRecallRouteStages(tripID: workspace.revision.trip.id, movementID: movement.id,
                datasetID: dataset.id, boundaries: [.init(endObservationID: points[2].id, mode: .road),
                    .init(endObservationID: points[4].id, mode: .walking)], maximumSnapDistance: offset ? 30 : 5)
            #expect(preview.stages.allSatisfy { $0.proposal?.isPartial == true })
            let choices = RecallRouteStageAcceptanceTests().choices(preview)
            _ = try await library.acceptRecallRouteStages(preview, choices: choices,
                reason: "Generated complete-stage coverage", allowUnknownTransfers: offset)
            let coverage = try await library.recallRouteCoverage(tripID: workspace.revision.trip.id)
            #expect(coverage.records.first { $0.id == movement.id }?.state == (offset ? .partial : .reviewed))
        }
    }
    @Test func explicitlyUnknownStagesKeepCandidateLinesOffTheReopenedMap() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (library, workspace, movement, dataset, points) = try await RecallRouteStagePreviewTests().setup(f, offsetTransfer: false)
        let tripID = workspace.revision.trip.id
        let boundaries: [RecallRouteStageBoundary] = [.init(endObservationID: points[2].id, mode: .road),
            .init(endObservationID: points[4].id, mode: .walking)]
        let preview = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id,
            datasetID: dataset.id, boundaries: boundaries, maximumSnapDistance: 5)
        _ = try await library.acceptRecallRouteStages(preview, choices: RecallRouteStageAcceptanceTests().choices(preview),
            reason: "Generated first route review")
        let replacement = try await library.prepareRecallRouteStages(tripID: tripID, movementID: movement.id,
            datasetID: dataset.id, boundaries: boundaries, maximumSnapDistance: 5)
        _ = try await library.acceptRecallRouteStages(replacement,
            choices: replacement.stages.map { .init(stageID: $0.id, pathID: nil) },
            reason: "Generated route did not match the walk", allowUnknownTransfers: true)
        let reopened = try LibrarySession.open(at: f.library)
        let result = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(result.records.first { $0.id == movement.id }?.state == .userUnknown)
        let retained = try await reopened.tripWorkspace(tripID: tripID)
        #expect(retained.observations == workspace.observations)
        let presentation = try await reopened.recallPresentation(tripID: tripID)
        #expect(presentation.workspace.revision.id == presentation.map.tripRevisionID)
        #expect(presentation.workspace.analysis?.id == presentation.map.analysisID)
        #expect(presentation.map.map.layers.allSatisfy { $0.kind == .sampleTrace })
        #expect(presentation.partitions.count == 1 && presentation.partitions.first?.unknownStageCount == 2)
    }
    @Test func extentsWrapTheDatelineAndDoNotPromiseConnectedRoads() throws {
        let a = try GeoCoordinate(latitude: 10, longitude: 179.9)
        let b = try GeoCoordinate(latitude: 10.01, longitude: -179.9)
        let extent = try NetworkCoverageExtent(coordinates: [a, b])
        #expect(abs(extent.longitudeSpan - 0.2) < 0.000001)
        #expect(extent.contains(try GeoCoordinate(latitude: 10.005, longitude: 180)))
        #expect(!extent.contains(try GeoCoordinate(latitude: 10.005, longitude: 0)))
        #expect(!extent.contains(try GeoCoordinate(latitude: 20, longitude: 180)))
        #expect(throws: (any Error).self) { try NetworkCoverageExtent(coordinates: []) }
    }

    @Test func legacyUnreviewedPermitGeometryIsNotShownOrReused() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let photos = PhotoGPSEvidenceTests()
        _ = try photos.photo(f, "A.jpg")
        _ = try photos.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        let (library, trip) = try await photos.trip(f)
        let tripID = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 2 })
        let network = f.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: network)
        let dataset = try await library.importNetwork(at: network, origin: .synthetic)
        let old = try await library.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .driving)
        let archive = f.library.appendingPathComponent("Archive.sqlite")
        let before = try FileDigest.sha256(of: archive)
        let (previews, continuation) = AsyncStream<RecallPresentation>.makeStream(bufferingPolicy: .bufferingNewest(2))
        let loaded = try await library.recallPresentation(tripID: tripID) { _ = continuation.yield($0) }
        continuation.finish()
        var iterator = previews.makeAsyncIterator()
        let first = await iterator.next()
        let initial = try #require(first)
        let originalMap = loaded.map
        #expect(await iterator.next() == nil)
        #expect(initial.workspace.revision.id == loaded.workspace.revision.id)
        #expect(initial.workspace.observations == loaded.workspace.observations)
        #expect(initial.map.analysisID == originalMap.analysisID)
        #expect(!initial.map.map.layers.contains { $0.kind == .unreviewedHypothesis })
        #expect(originalMap.map.layers.contains { $0.roadProposalID == old.id })
        #expect(try FileDigest.sha256(of: archive) == before)

        // Recreate a legacy proposal whose provenance matches a permit-tagged
        // source: the previous profile allowed its specific vehicle override.
        let restricted = Data(RoutingPersistenceTests.xml.replacingOccurrences(of: "</way>",
            with: "<tag k='access' v='permit'/><tag k='motor_vehicle' v='yes'/></way>").utf8)
        try restricted.write(to: network)
        let replacement = try await library.importNetwork(at: network, origin: .synthetic)
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        try db.execute("""
            UPDATE entities SET payload = CAST(json_set(payload, '$.datasetID', ?, '$.datasetDigest', ?, '$.requestSignature', 'legacy-profile') AS BLOB) WHERE id = ?
            """, [.text(replacement.id.uuidString), .text(replacement.contentDigest), .text(old.id.uuidString)])
        let reopened = try LibrarySession.open(at: f.library)
        let map = try await reopened.recallMapSnapshot(tripID: tripID, includeRoadCandidates: true)
        #expect(!map.map.layers.contains { $0.roadProposalID == old.id })
        let restrictedCoverage = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(restrictedCoverage.records.first { $0.id == movement.id }?.state == .restrictedAccess)
        let recomputed = try await reopened.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: replacement.id, mode: .driving)
        #expect(recomputed.options.isEmpty)
        #expect(try await reopened.routingSnapshot().proposals.contains { $0.id == old.id })
        let allowed = try await reopened.proposeRoadRoute(tripID: tripID, movementID: movement.id, datasetID: dataset.id, mode: .driving)
        // Make the legacy restricted proposal rank ahead of the public route.
        try db.execute("""
            UPDATE entities SET payload = CAST(json_set(payload, '$.createdAt', json_extract(payload, '$.createdAt') + 60) AS BLOB) WHERE id = ?
            """, [.text(old.id.uuidString)])
        let allowedCoverage = try await reopened.recallRouteCoverage(tripID: tripID)
        #expect(allowedCoverage.records.first { $0.id == movement.id }?.proposalID == allowed.id)
    }

    @Test func roadFileTrialMatchesHopsSideBySideAsOneByOne() async throws {
        // A trip of many gaps along one road, with a stretch the file does not reach: the hops of each
        // mode matched on four workers give the trial one worker gives.
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Side-by-side road file trial")
        // Off the road beyond the file (9), too far off to reach a road (4), and a hop too fast to walk (12 to 13).
        let points = (0..<14).map { step -> String in
            let latitude = step == 9 ? 0.02 : step == 4 ? 0.0015 : 0.0
            let longitude = step == 13 ? 0.135 : step == 4 ? 0.072 : Double(step) * 0.01
            let time = TripTests.start.addingTimeInterval(Double(step) * 900 - (step == 13 ? 600 : 0))
            return "<trkpt lat='\(latitude)' lon='\(longitude)'><time>\(ISO8601DateFormatter().string(from: time))</time></trkpt>"
        }
        let track = fixture.root.appendingPathComponent("Gaps.gpx")
        try Data("<gpx><trk><trkseg>\(points.joined())</trkseg></trk></gpx>".utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Road file trial", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let osm = """
        <osm><node id='1' lat='0' lon='-0.01'/><node id='2' lat='0' lon='0.07'/><node id='3' lat='0' lon='0.14'/>
        <node id='4' lat='0.0004' lon='0.07'/><node id='5' lat='0.0004' lon='0.075'/><node id='6' lat='0' lon='0.095'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='50'/></way>
        <way id='11'><nd ref='2'/><nd ref='6'/><tag k='highway' v='residential'/><tag k='access' v='permit'/></way>
        <way id='13'><nd ref='6'/><nd ref='3'/><tag k='highway' v='residential'/><tag k='maxspeed' v='50'/></way>
        <way id='12'><nd ref='4'/><nd ref='5'/><tag k='highway' v='service'/><tag k='access' v='private'/></way></osm>
        """
        let roads = fixture.root.appendingPathComponent("Road.osm")
        try Data(osm.utf8).write(to: roads)
        func described(_ preview: RecallRoadSourcePreview) -> [String] {
            preview.outcomes.keys.sorted { $0.uuidString < $1.uuidString }.map { id in
                let modes = RoadMode.allCases.map { mode in
                    "\(mode) \(String(describing: preview.modeResults[id]?[mode])) \(String(describing: preview.candidateGeometry[id]?[mode]))" +
                    " \(String(describing: preview.timeSupportedPortions[id]?[mode])) \(String(describing: preview.attachmentSummaries[id]?[mode]))" +
                    " \(preview.attachments(movement: id, mode: mode))"
                }
                return "\(id) \(String(describing: preview.outcomes[id])) \(String(describing: preview.unmatchedAnchorCoverage[id])) \(modes)"
            }
        }
        var found: [[String]] = []
        for width in [1, 4] {
            await library.useRoutingWorkers(width)
            var trial: [String] = []
            for mode in RoadMode.allCases {
                let preview = try await library.previewTripRoadFile(at: roads, tripID: trip.trip.id, analysisID: analysis.id, mode: mode)
                trial += ["\(mode) \(preview.intervalCount) \(preview.outsideRegionIntervals)"] + described(preview)
            }
            found.append(trial)
        }
        #expect(found[0] == found[1])
        // Eight walks and nine drives are tried; the two on the road that needs a permit find no candidate.
        #expect(found[0].filter { !$0.contains("-") } == ["walking 8 4", "cycling 0 0", "driving 9 4"])
        #expect(found[0].count { $0.contains("noCandidate") } == 2)
    }

    @Test func roadFileTrialSkipsImpossibleWalkingButStillShowsDriving() async throws {
        let fixture = try ArchiveFixture()
        defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Mode-specific time bound")
        let gpx = """
        <gpx><trk><trkseg>
        <trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt>
        <trkpt lat='0' lon='0.04'><time>2026-06-14T00:15:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        let track = fixture.root.appendingPathComponent("Gap.gpx")
        try Data(gpx.utf8).write(to: track)
        let evidence = try await library.importEvidence(at: track)
        let trip = try await library.saveTrip(title: "Road file trial", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86400), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [evidence.id])
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id)
        let movement = try #require(analysis.movements.first { $0.kind == .gap })
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movement.start) })
        let osm = """
        <osm><node id='1' lat='0' lon='0'/><node id='2' lat='0' lon='0.04'/>
        <way id='10'><nd ref='1'/><nd ref='2'/><tag k='highway' v='residential'/><tag k='maxspeed' v='50'/></way></osm>
        """
        let roads = fixture.root.appendingPathComponent("Road.osm")
        try Data(osm.utf8).write(to: roads)
        let preview = try await library.previewRecallRoadSource(at: roads, tripID: trip.trip.id, analysisID: analysis.id, day: day)
        #expect(preview.outcomes[movement.id] == .candidates([.driving]))
        guard case .noCandidate(let reason) = preview.modeResults[movement.id]?[.walking] else {
            Issue.record("Expected a walking result with the explicit lower-bound reason")
            return
        }
        #expect(reason == RecallRoadSourcePreview.timeLowerBoundReason)
        #expect(preview.candidateGeometry[movement.id]?[.walking] == nil)
        #expect(preview.candidateGeometry[movement.id]?[.driving]?.count == 2)
        let snapshot = try await library.routingSnapshot()
        #expect(snapshot.datasets.isEmpty && snapshot.proposals.isEmpty)
        let dataset = try await library.importNetwork(at: roads, origin: .synthetic, expectedDigest: preview.sourceDigest)
        await #expect(throws: LibraryError.self) {
            try await library.proposeImportedTrialRoadRoutes(preview, datasetID: dataset.id,
                tripID: trip.trip.id, analysisID: UUID(), day: day)
        }
        #expect(try await library.routingSnapshot().proposals.isEmpty)
        let results = try await library.proposeImportedTrialRoadRoutes(preview, datasetID: dataset.id,
            tripID: trip.trip.id, analysisID: analysis.id, day: day)
        #expect(results == [movement.id])
        let repeated = try await library.proposeImportedTrialRoadRoutes(preview, datasetID: dataset.id,
            tripID: trip.trip.id, analysisID: analysis.id, day: day)
        #expect(repeated.isEmpty)
        let reopened = try LibrarySession.open(at: fixture.library)
        let routing = try await reopened.routingSnapshot()
        #expect(routing.proposals.map(\.mode) == [.driving] && routing.reviews.isEmpty)
        let map = try await reopened.recallMapSnapshot(tripID: trip.trip.id, includeRoadCandidates: true)
        #expect(map.map.layers.contains { $0.kind == .unreviewedHypothesis && $0.roadProposalID == routing.proposals.first?.id })
    }

    @Test func everyIntervalExplainsMissingDataUncomputedPartialAndReviewedPathsWithoutWriting() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let helper = PhotoGPSEvidenceTests()
        let a = try helper.photo(f, "A.jpg")
        _ = try helper.photo(f, "B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.002))
        _ = try helper.photo(f, "C.jpg", time: "2026:06:14 00:10:00", coordinate: (0.002, 0.002))
        let originalHash = try FileDigest.sha256(of: a)
        let (library, trip) = try await helper.trip(f)
        let analysis = try await library.analyzeTrip(tripID: trip.trip.id, includePhotoGPS: true)
        let movement = try #require(analysis.movements.first { $0.pointIDs.count == 3 })
        let db = try Database(url: f.library.appendingPathComponent("Archive.sqlite"), create: false)
        func rows() throws -> [Data] { try db.rows("SELECT payload FROM entities ORDER BY id") }
        func record(_ snapshot: RecallRouteCoverageSnapshot) throws -> RecallRouteCoverage {
            #expect(Set(snapshot.records.map(\.id)) == Set(analysis.movements.map(\.id)))
            return try #require(snapshot.records.first { $0.id == movement.id })
        }
        var before = try rows()
        let missing = try record(await library.recallRouteCoverage(tripID: trip.trip.id))
        #expect(missing.state == .missingNetwork && missing.availableDatasetIDs.isEmpty)
        #expect(try rows() == before)
        let file = f.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let day = try #require(TripRecallDay.days(for: trip.trip).first { $0.contains(movement.start) })
        let preview = try await library.previewRecallRoadSource(at: file, tripID: trip.trip.id,
            analysisID: analysis.id, day: day)
        #expect(preview.intervalCount >= 1)
        guard case .candidates(let modes) = preview.outcomes[movement.id] else {
            Issue.record("Expected an eligible result for this exact movement")
            return
        }
        #expect(!modes.isEmpty)
        let expectedGeometry = [
            try GeoCoordinate(latitude: 0, longitude: 0),
            try GeoCoordinate(latitude: 0, longitude: 0.002),
            try GeoCoordinate(latitude: 0.002, longitude: 0.002)
        ]
        for mode in modes {
            guard case .candidate(let distance, let minimum) = preview.modeResults[movement.id]?[mode] else {
                Issue.record("Feasible mode must retain its distance and minimum duration")
                continue
            }
            #expect(distance > 0 && minimum > 0)
            // The first photo is a couple of metres off the first node (a position at exactly (0, 0) is no position).
            let geometry = try #require(preview.candidateGeometry[movement.id]?[mode])
            #expect(Array(geometry.dropFirst()) == Array(expectedGeometry.dropFirst()))
            #expect(try GeoMath.distance(#require(geometry.first), expectedGeometry[0]) < 5)
        }
        #expect(try rows() == before)
        #expect(try await library.networkDatasets().isEmpty)
        let outsideFile = f.root.appendingPathComponent("Outside.osm")
        let outsideXML = RoutingPersistenceTests.xml
            .replacingOccurrences(of: "lat='0'", with: "lat='1'")
            .replacingOccurrences(of: "lat='0.002'", with: "lat='1.002'")
        try Data(outsideXML.utf8).write(to: outsideFile)
        let outside = try await library.previewRecallRoadSource(at: outsideFile, tripID: trip.trip.id,
            analysisID: analysis.id, day: day)
        #expect(outside.outcomes[movement.id] == .noCandidate)
        #expect(outside.unmatchedAnchorCoverage[movement.id] == false)
        let outsideModes = try #require(outside.attachmentSummaries[movement.id])
        let catalog = try await library.snapshot().photos
        let observations = try await library.tripWorkspace(tripID: trip.trip.id).observations
        let expectedPhotos = Set(catalog.map(\.id))
        #expect(!outsideModes.isEmpty && outsideModes.values.allSatisfy {
            $0.outsideExtent == 3 && $0.noMappedRoad == 0 && $0.excludedByProfile == 0 &&
            Set($0.failedPoints.compactMap(\.photoID)) == expectedPhotos &&
            $0.failedPoints.allSatisfy { $0.attachment == .outsideExtract }
        })
        for summary in outsideModes.values {
            #expect(summary.failedPoints.allSatisfy { point in
                observations.contains { $0.id == point.id && $0.timestamp == point.timestamp }
            })
        }
        let disconnectedFile = f.root.appendingPathComponent("Disconnected.osm")
        let disconnectedXML = RoutingPersistenceTests.xml.replacingOccurrences(of: "<nd ref='3'/>",
            with: "</way><way id='11'><nd ref='2'/><nd ref='3'/><tag k='access' v='no'/>")
            .replacingOccurrences(of: "<nd ref='2'/></way>", with: "<nd ref='2'/><tag k='highway' v='residential'/></way>")
        try Data(disconnectedXML.utf8).write(to: disconnectedFile)
        let disconnected = try await library.previewRecallRoadSource(at: disconnectedFile, tripID: trip.trip.id,
            analysisID: analysis.id, day: day)
        #expect(disconnected.outcomes[movement.id] == .noCandidate)
        #expect(disconnected.candidateGeometry[movement.id] == nil)
        #expect(disconnected.unmatchedAnchorCoverage[movement.id] == true)
        let restrictedModes = try #require(disconnected.attachmentSummaries[movement.id])
        let blockedPhoto = try #require(catalog.first { $0.filename == "C.jpg" })
        #expect(!restrictedModes.isEmpty && restrictedModes.values.allSatisfy {
            $0.excludedByProfile == 1 && $0.noMappedRoad == 0 && $0.outsideExtent == 0 &&
            $0.failedPoints.count == 1 && $0.failedPoints.first?.photoID == blockedPhoto.id &&
            $0.failedPoints.first?.attachment == .excludedByProfile
        })
        #expect(try rows() == before)
        try Data((RoutingPersistenceTests.xml + "\n").utf8).write(to: file)
        await #expect(throws: LibraryError.self) {
            try await library.importNetwork(at: file, origin: .synthetic, expectedDigest: preview.sourceDigest)
        }
        #expect(try rows() == before)
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic, expectedDigest: preview.sourceDigest)
        before = try rows()
        let uncomputed = try record(await library.recallRouteCoverage(tripID: trip.trip.id))
        #expect(uncomputed.state == .notCalculated && uncomputed.availableDatasetIDs == [dataset.id])
        let endpoints = try #require(uncomputed.endpointPair)
        let expectedFirst = try #require(catalog.first { $0.filename == "A.jpg" })
        let expectedLast = try #require(catalog.first { $0.filename == "C.jpg" })
        #expect(endpoints.earlier.photoID == expectedFirst.id)
        #expect(endpoints.later.photoID == expectedLast.id)
        #expect(endpoints.earlier.timestamp == uncomputed.start && endpoints.later.timestamp == uncomputed.end)
        #expect(uncomputed.calculationNotes.isEmpty)
        let pendingBatch = try await library.previewRecallRoadSource(at: file, tripID: trip.trip.id,
            analysisID: analysis.id, day: day, includingFailed: true)
        let pendingSelected = try await library.previewRecallRoadSource(at: file, tripID: trip.trip.id,
            analysisID: analysis.id, day: day, retrying: movement.id)
        #expect(pendingBatch.intervalCount == 1 && pendingBatch.walkingCandidateCount == 1)
        #expect(pendingSelected.outcomes == pendingBatch.outcomes)
        #expect(pendingSelected.candidateGeometry == pendingBatch.candidateGeometry)
        #expect(pendingSelected.attachmentSummaries == pendingBatch.attachmentSummaries)
        #expect(try rows() == before)
        let blockedFile = f.root.appendingPathComponent("Blocked.osm")
        let blockedXML = RoutingPersistenceTests.xml.replacingOccurrences(of: "</way>",
            with: "<tag k='bicycle' v='no'/></way>")
        try Data(blockedXML.utf8).write(to: blockedFile)
        let blockedDataset = try await library.importNetwork(at: blockedFile, origin: .synthetic)
        let failed = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id,
            datasetID: blockedDataset.id, mode: .cycling, maximumSnapDistance: 25)
        #expect(failed.options.isEmpty)
        let failureReason = try #require(failed.unknownReason)
        before = try rows()
        let failedRecord = try record(await library.recallRouteCoverage(tripID: trip.trip.id))
        #expect(failedRecord.state == .calculationFailed)
        #expect(failedRecord.proposalID == failed.id)
        #expect(failedRecord.calculationNote?.mode == .cycling)
        #expect(failedRecord.calculationNote?.maximumSnapDistance == 25)
        #expect(failedRecord.calculationNote?.reason == failureReason)
        #expect(try rows() == before)
        let retry = try await library.previewRecallRoadSource(at: file, tripID: trip.trip.id,
            analysisID: analysis.id, day: day, retrying: movement.id)
        #expect(retry.intervalCount == 1)
        #expect(retry.walkingCandidateCount == 1)
        let batch = try await library.previewRecallRoadSource(at: file, tripID: trip.trip.id,
            analysisID: analysis.id, day: day, includingFailed: true)
        #expect(batch.outcomes[movement.id] == retry.outcomes[movement.id])
        #expect(batch.candidateGeometry[movement.id] == retry.candidateGeometry[movement.id])
        #expect(try rows() == before)
        let workspace = try await library.tripWorkspace(tripID: trip.trip.id)
        let points = workspace.observations.sorted { $0.timestamp < $1.timestamp }
        let partial = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: dataset.id,
            mode: .walking, includedPointIDs: Array(points.prefix(2)).map(\.id))
        #expect(try record(await library.recallRouteCoverage(tripID: trip.trip.id)).state == .partial)
        let partialMap = try await library.recallMapSnapshot(tripID: trip.trip.id, includeRoadCandidates: true)
        let partialLayer = try #require(partialMap.map.layers.first { $0.roadProposalID == partial.id })
        #expect(partialLayer.title.contains("일부 구간"))
        let whole = try await library.proposeRoadRoute(tripID: trip.trip.id, movementID: movement.id, datasetID: dataset.id, mode: .driving)
        let completeMap = try await library.recallMapSnapshot(tripID: trip.trip.id, includeRoadCandidates: true)
        #expect(completeMap.map.layers.contains { $0.roadProposalID == whole.id && $0.kind == .unreviewedHypothesis })
        #expect(!completeMap.map.layers.contains { $0.roadProposalID == partial.id })
        #expect(try record(await library.recallRouteCoverage(tripID: trip.trip.id)).state == .candidate)
        let option = try #require(whole.options.first { $0.path.feasibleUnderProfile == true })
        _ = try await library.reviewRoadRoute(proposalID: whole.id, pathID: option.id, reason: "Generated coverage review")
        before = try rows()
        #expect(try record(await library.recallRouteCoverage(tripID: trip.trip.id)).state == .reviewed)
        let scoped = try await library.recallRouteCoverage(tripID: trip.trip.id, restrictingTo: day)
        #expect(scoped.records.first { $0.id == movement.id }?.state == .reviewed)
        #expect(scoped.records.first { $0.id == movement.id }?.proposalID == whole.id)
        let boundary = movement.start.addingTimeInterval(1)
        let crossing = TripRecallDay(id: "synthetic boundary", number: 2,
            interval: DateInterval(start: boundary, end: day.interval.end))
        let afterBoundary = try await library.recallRouteCoverage(tripID: trip.trip.id, restrictingTo: crossing)
        #expect(afterBoundary.records.first { $0.id == movement.id }?.proposalID == whole.id)
        #expect(afterBoundary.records.first { $0.id == movement.id }?.state == .reviewed)
        #expect(try rows() == before)
        #expect(try FileDigest.sha256(of: a) == originalHash)
        // Older and malformed derivative metadata must fall back to the same geometry.
        let originalPayload = try #require(db.rows("SELECT payload FROM entities WHERE id=?", [.text(dataset.id.uuidString)]).first)
        var payload = try #require(JSONSerialization.jsonObject(with: originalPayload) as? [String: Any])
        #expect(payload["coverageExtentV1"] != nil)
        let persisted = try await LibrarySession.open(at: f.library).networkExtent(datasetID: dataset.id)
        for value: Any? in [nil, "malformed"] {
            payload["coverageExtentV1"] = value
            try db.execute("UPDATE entities SET payload=? WHERE id=?",
                [.data(try JSONSerialization.data(withJSONObject: payload)), .text(dataset.id.uuidString)])
            let reopened = try LibrarySession.open(at: f.library)
            #expect(try await reopened.networkExtent(datasetID: dataset.id) == persisted)
        }
        let rawBefore = try await library.rawNetwork(datasetID: dataset.id)
        let maintenance = try LibrarySession.open(at: f.library)
        #expect(try await maintenance.prepareNetworkExtent(datasetID: dataset.id))
        #expect(try await maintenance.rawNetwork(datasetID: dataset.id) == rawBefore)
        let afterMaintenance = try rows()
        #expect(try await maintenance.prepareNetworkExtent(datasetID: dataset.id) == false)
        #expect(try rows() == afterMaintenance)
        #expect(try await LibrarySession.open(at: f.library).networkExtent(datasetID: dataset.id) == persisted)

        // Even a cached extent must fail closed when retained bytes change.
        _ = try await library.networkExtent(datasetID: dataset.id)
        try db.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("corrupt".utf8)), .text(dataset.id.uuidString)])
        await #expect(throws: (any Error).self) { try await library.networkExtent(datasetID: dataset.id) }
        #expect(try record(await library.recallRouteCoverage(tripID: trip.trip.id)).state == .sourceInvalid)
    }
}
