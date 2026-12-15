import Foundation
import Testing
@testable import JourneyCore

struct ScopedPhotoRouteRecalculationTests {
    @Test(arguments: [false, true]) func correctedDayCanBeRoutedWithoutLosingAnUnchangedReviewedRoad(photoOnly: Bool) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let later = photoOnly ? "2026:06:14 12:" : "2026:06:15 00:"
        let originals = [
            try helper.photo(fixture, "Day1-A.jpg"),
            try helper.photo(fixture, "Day1-B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.01)),
            try helper.photo(fixture, "Day2-A.jpg", time: later + "00:00", coordinate: (0, 0.002)),
            try helper.photo(fixture, "Day2-B.jpg", time: later + "05:00", coordinate: (0.002, 0.002))
        ]
        let hashes = try originals.map { try FileDigest.sha256(of: $0) }
        let library = try LibrarySession.create(at: fixture.library, title: "Two authored travel days")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Scoped correction", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86_400 + 600), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let id = trip.trip.id
        let days = try TripRecallDay.days(for: trip.trip)
        let file = fixture.root.appendingPathComponent("Generated.osm")
        try Data(RoutingPersistenceTests.xml.utf8).write(to: file)
        let dataset = try await library.importNetwork(at: file, origin: .synthetic)
        let old = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections)
        func movement(_ analysis: TripAnalysis, day: TripRecallDay) throws -> MovementCandidate {
            try #require(analysis.movements.first { (photoOnly ? ($0.kind == .movement && ($0.start.timeIntervalSince(trip.trip.start) >= 12*3600) == (day.number == 2)) : (day.contains($0.start) && day.contains($0.end))) && $0.pointIDs.count == 2 })
        }
        let broken = try await library.proposeRoadRoute(tripID: id, movementID: movement(old, day: days[0]).id,
            datasetID: dataset.id, mode: .walking, maximumSnapDistance: 30)
        #expect(broken.options.isEmpty)
        let stable = try await library.proposeRoadRoute(tripID: id, movementID: movement(old, day: days[1]).id,
            datasetID: dataset.id, mode: .walking, maximumSnapDistance: 30)
        let path = try #require(stable.options.first { $0.path.feasibleUnderProfile == true })
        let review = try await library.reviewRoadRoute(proposalID: stable.id, pathID: path.id, reason: "Verified synthetic route")
        let target = try #require(photos.first { $0.filename == "Day1-B.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID: target.id, expectedRevisionID: nil,
            placeName: "Authored anchor", coordinate: GeoCoordinate(latitude: 0, longitude: 0.002),
            radiusMeters: 20, reason: "Independent synthetic location evidence")
        let current = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections,
            preservingUnchangedRoadsOutside: photoOnly ? nil : days[0], recalculatingPhoto: photoOnly ? target.id : nil)
        let plan = try await library.prepareRegionalRecallRoadRouting(tripID: id, restrictingTo: photoOnly ? nil : days[0], usingPhoto: photoOnly ? target.id : nil)
        let selected = plan.assignments.filter { $0.datasetIDs.contains(dataset.id) }.map(\.task)
        #expect(!selected.isEmpty && selected.allSatisfy { $0.movementID == (try? movement(current, day: days[0]).id) })
        let proposed = try await library.proposeRegionalRecallRoadRoutes(plan: plan, datasetID: dataset.id, tasks: selected)
        #expect(proposed.contains { $0.options.contains { $0.path.feasibleUnderProfile == true } })
        let reopened = try LibrarySession.open(at: fixture.library)
        let saved = try await reopened.routingSnapshot()
        let carried = try #require(saved.proposals.first { $0.carriedFromProposalID == stable.id })
        #expect(carried.analysisID == current.id && carried.options == stable.options && carried.points != stable.points)
        #expect(saved.review(for: carried.id)?.carriedFromReviewID == review.id)
        #expect(saved.review(for: carried.id)?.pathID == path.id)
        #expect(saved.proposals.contains(broken) && saved.proposals.contains(stable))
        #expect(!saved.proposals.contains { $0.carriedFromProposalID == broken.id })
        let layers = try await reopened.recallMapSnapshot(tripID: id, includeRoadCandidates: true).map.layers
        #expect(layers.contains { $0.kind == .reviewedHypothesis && $0.geometry == path.path.geometry })
        #expect(layers.contains { $0.kind == .unreviewedHypothesis && $0.roadProposalID.map(Set(proposed.map(\.id)).contains) == true })
        #expect(try originals.map { try FileDigest.sha256(of: $0) } == hashes)
    }

    /// Unchanged roads carried side by side (their road files' digests worked out together) write the
    /// same rows in the same order as one at a time: a reviewed road and a plain one go along, the road
    /// whose kept bytes changed and the road of the recalculated day stay behind.
    @Test func unchangedRoadsCarriedSideBySideMatchOneAtATime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let helper = PhotoGPSEvidenceTests()
        let originals = [
            try helper.photo(fixture, "Day1-A.jpg"),
            try helper.photo(fixture, "Day1-B.jpg", time: "2026:06:14 00:05:00", coordinate: (0, 0.01)),
            try helper.photo(fixture, "Day2-A.jpg", time: "2026:06:15 00:00:00", coordinate: (0, 0.002)),
            try helper.photo(fixture, "Day2-B.jpg", time: "2026:06:15 00:05:00", coordinate: (0.002, 0.002))
        ]
        let library = try LibrarySession.create(at: fixture.library, title: "Carried side by side")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let photos = try await library.snapshot().photos
        let trip = try await library.saveTrip(title: "Carry", start: TripTests.start,
            end: TripTests.start.addingTimeInterval(86_400 + 600), timeZoneID: "UTC",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let id = trip.trip.id
        let days = try TripRecallDay.days(for: trip.trip)
        var datasets: [NetworkDataset] = []
        for way in 10...13 {
            let file = fixture.root.appendingPathComponent("Generated-\(way).osm")
            try Data(RoutingPersistenceTests.xml.replacingOccurrences(of: "way id='10'", with: "way id='\(way)'").utf8).write(to: file)
            datasets.append(try await library.importNetwork(at: file, origin: .synthetic))
        }
        let old = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections)
        func movement(_ analysis: TripAnalysis, day: TripRecallDay) throws -> MovementCandidate {
            try #require(analysis.movements.first { day.contains($0.start) && day.contains($0.end) && $0.pointIDs.count == 2 })
        }
        _ = try await library.proposeRoadRoute(tripID: id, movementID: movement(old, day: days[0]).id,
            datasetID: datasets[0].id, mode: .walking, maximumSnapDistance: 30)
        var kept: [RoadRouteProposal] = []
        for dataset in datasets {
            kept.append(try await library.proposeRoadRoute(tripID: id, movementID: movement(old, day: days[1]).id,
                datasetID: dataset.id, mode: .walking, maximumSnapDistance: 30))
        }
        let path = try #require(kept[0].options.first { $0.path.feasibleUnderProfile == true })
        _ = try await library.reviewRoadRoute(proposalID: kept[0].id, pathID: path.id, reason: "Verified synthetic route")
        try await library.changeKeptNetworkBytes(datasetID: datasets[2].id)
        let target = try #require(photos.first { $0.filename == "Day1-B.jpg" })
        _ = try await library.setPhotoPlaceAnchor(photoID: target.id, expectedRevisionID: nil,
            placeName: "Authored anchor", coordinate: GeoCoordinate(latitude: 0, longitude: 0.002),
            radiusMeters: 20, reason: "Independent synthetic location evidence")
        let current = try await library.analyzeTrip(tripID: id, photoEvidence: .exifGPSAndCorrections,
            preservingUnchangedRoadsOutside: days[0])
        let inTurn = try await library.carriedRoadRows(tripID: id, previous: old, analysis: current, outside: days[0], width: 1)
        #expect(inTurn.from == [kept[0].id, kept[1].id, kept[3].id])
        #expect(inTurn.rows.count == 4)
        for width in [2, 4, 8] {
            let sideBySide = try await library.carriedRoadRows(tripID: id, previous: old, analysis: current, outside: days[0], width: width)
            #expect(sideBySide.from == inTurn.from)
            #expect(sideBySide.rows == inTurn.rows)
        }
    }
}

extension LibrarySession {
    /// Makes a dataset's kept bytes differ from its digest.
    func changeKeptNetworkBytes(datasetID: UUID) throws {
        try database.execute("UPDATE evidence_raw SET bytes=? WHERE source_id=?", [.data(Data("changed".utf8)), .text(datasetID.uuidString)])
    }

    /// The road and review rows `carryUnchangedRecallRoads` writes at `width`, in the order written, each
    /// written id named by its place; nothing is kept.
    func carriedRoadRows(tripID: UUID, previous: TripAnalysis, analysis: TripAnalysis, outside day: TripRecallDay?,
                         width: Int) throws -> (from: [UUID?], rows: [String]) {
        let workspace = try tripWorkspace(tripID: tripID)
        try database.execute("BEGIN IMMEDIATE")
        defer { try? database.execute("ROLLBACK") }
        let before = Set(try database.entities("roadProposal", as: RoadRouteProposal.self).map(\.id))
            .union(try database.entities("roadReview", as: RoadRouteReview.self).map(\.id))
        try carryUnchangedRecallRoads(workspace: workspace, previous: previous, analysis: analysis, outside: day,
                                      excludingPhotos: [], width: width)
        let proposals = try database.entities("roadProposal", as: RoadRouteProposal.self).filter { !before.contains($0.id) }
        let reviews = try database.entities("roadReview", as: RoadRouteReview.self).filter { !before.contains($0.id) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var names: [String: String] = [:]
        for (index, proposal) in proposals.enumerated() { names[proposal.id.uuidString] = "proposal-\(index)" }
        for (index, review) in reviews.enumerated() { names[review.id.uuidString] = "review-\(index)" }
        let rows = try (proposals.map { try encoder.encode($0) } + reviews.map { try encoder.encode($0) }).map { data in
            names.reduce(String(decoding: data, as: UTF8.self)) { $0.replacingOccurrences(of: $1.key, with: $1.value) }
        }
        return (proposals.map(\.carriedFromProposalID), rows)
    }
}
