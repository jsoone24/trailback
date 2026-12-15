import Foundation
import JourneyCore

/// Authored inputs only. Local travel days keep source intervals distinct.
enum TransportWorkflowAcceptance {
    struct Failure: LocalizedError {
        let step: String
        var errorDescription: String? { "Transport fixture failed: " + step }
    }

    static func verify(root: URL, scaleCoverage: Bool = false) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try DemoNetwork.write(to: root)
        let gtfs = try DemoTransit.write(to: root)
        let ferryFeed = root.appendingPathComponent("Synthetic-Ferry-GTFS")
        try FileManager.default.copyItem(at: gtfs, to: ferryFeed)
        let ferryRoutes = ferryFeed.appendingPathComponent("routes.txt")
        let routes = try String(contentsOf: ferryRoutes, encoding: .utf8)
        try routes.replacingOccurrences(of: "Fixture Rail,2", with: "Fixture Ferry,4")
            .write(to: ferryRoutes, atomically: true, encoding: .utf8)
        try "service_id,date,exception_type\ns,20260616,1\n"
            .write(to: ferryFeed.appendingPathComponent("calendar_dates.txt"), atomically: true, encoding: .utf8)
        let ferryTrack = root.appendingPathComponent("Mixed-ferry.gpx")
        let railTrack = root.appendingPathComponent("Synthetic-transit-track.gpx")
        try String(contentsOf: railTrack, encoding: .utf8).replacingOccurrences(of: "2026-06-14", with: "2026-06-16")
            .write(to: ferryTrack, atomically: true, encoding: .utf8)
        let unshapedFeed = root.appendingPathComponent("Synthetic-Unshaped-Ferry-GTFS")
        try FileManager.default.copyItem(at: ferryFeed, to: unshapedFeed)
        try FileManager.default.removeItem(at: unshapedFeed.appendingPathComponent("shapes.txt"))
        try "route_id,service_id,trip_id\nr,s,rail\nb,s,bus\n"
            .write(to: unshapedFeed.appendingPathComponent("trips.txt"), atomically: true, encoding: .utf8)
        try "service_id,date,exception_type\ns,20260617,1\n"
            .write(to: unshapedFeed.appendingPathComponent("calendar_dates.txt"), atomically: true, encoding: .utf8)
        let unshapedTrack = root.appendingPathComponent("Mixed-unshaped-ferry.gpx")
        try String(contentsOf: railTrack, encoding: .utf8).replacingOccurrences(of: "2026-06-14", with: "2026-06-17")
            .write(to: unshapedTrack, atomically: true, encoding: .utf8)
        let roadTrack = root.appendingPathComponent("Mixed-road.gpx")
        let roadSamples = """
        <gpx><trk><trkseg>
        <trkpt lat='37' lon='127'><time>2026-06-13T00:00:00Z</time></trkpt>
        <trkpt lat='37.004' lon='127.004'><time>2026-06-13T00:09:00Z</time></trkpt>
        </trkseg></trk></gpx>
        """
        try Data(roadSamples.utf8).write(to: roadTrack, options: .withoutOverwriting)
        let airTrack = root.appendingPathComponent("Mixed-flight.gpx")
        let points = [(0, 127.0), (1, 127.1), (10, 127.9), (11, 128.0)]
        let track = points.map { minute, longitude in
            "<trkpt lat='37' lon='\(longitude)'><time>2026-06-15T00:\(String(format: "%02d", minute)):00Z</time></trkpt>"
        }.joined()
        try Data("<gpx><trk><trkseg>\(track)</trkseg></trk></gpx>".utf8).write(to: airTrack, options: .withoutOverwriting)
        let declaration = root.appendingPathComponent("Mixed-flight.txt")
        try Data("Authored synthetic TEST001 declaration; no real booking, boarding or operation.".utf8)
            .write(to: declaration, options: .withoutOverwriting)

        let library = try LibrarySession.create(at: root.appendingPathComponent("Demo.journeylibrary"), title: "Synthetic multimodal journey")
        let road = try await library.importEvidence(at: roadTrack)
        let rail = try await library.importEvidence(at: root.appendingPathComponent("Synthetic-transit-track.gpx"))
        let air = try await library.importEvidence(at: airTrack)
        let ferry = try await library.importEvidence(at: ferryTrack)
        let unshaped = try await library.importEvidence(at: unshapedTrack)
        let railDay = Date(timeIntervalSince1970: 1_781_395_200)
        let departure = railDay.addingTimeInterval(86_400)
        let ferryDay = departure.addingTimeInterval(86_400)
        let unshapedDay = ferryDay.addingTimeInterval(86_400)
        let trip = try await library.saveTrip(title: "합성 도보 · 철도 · 항공 · 페리", start: railDay.addingTimeInterval(-86_400),
            end: unshapedDay.addingTimeInterval(3_600), timeZoneID: "Asia/Seoul", photoIDs: [], evidenceSourceIDs: [road.id, rail.id, air.id, ferry.id, unshaped.id])
        let id = trip.trip.id
        let analysis = try await library.analyzeTrip(tripID: id)
        guard let roadMovement = analysis.movements.first(where: { $0.start < railDay }) else { throw Failure(step: "road movement") }
        let network = try await library.importNetwork(at: root.appendingPathComponent("Synthetic-network.osm"), origin: .synthetic)
        let roadProposal = try await library.proposeRoadRoute(tripID: id, movementID: roadMovement.id, datasetID: network.id, mode: .walking)
        let walkPaths = roadProposal.options.map(\.path).filter { $0.feasibleUnderProfile == true }
        guard let originalPath = walkPaths.first,
              let roadPath = walkPaths.dropFirst().first(where: { candidate in
                  candidate.geometry.count >= 3 && candidate.geometry.dropFirst().dropLast().contains { interior in
                      originalPath.geometry.allSatisfy { GeoMath.distance(interior, $0) > 50 }
                  }
              }) else { throw Failure(step: "visibly divergent feasible walking alternatives") }
        let originalReview = try await library.reviewRoadRoute(proposalID: roadProposal.id, pathID: originalPath.id, reason: "Initial synthetic walking review")
        let correctedReview = try await library.reviewRoadRoute(proposalID: roadProposal.id, pathID: roadPath.id,
            reason: "Select a different feasible walking route", expectedReviewID: originalReview.id)
        guard correctedReview.supersedesID == originalReview.id else { throw Failure(step: "linked correction history") }


        let feed = try await library.importTransit(folder: gtfs, attribution: "Authored synthetic GTFS")
        let observations = try await library.snapshot().temporal.points.filter { $0.sourceID == rail.id && $0.timestamp <= railDay.addingTimeInterval(600) }
        let transit = try await library.proposeTransitRoute(tripID: id, datasetID: feed.id, from: "A", to: "B",
            serviceDay: "20260614", includedObservationIDs: observations.map(\.id))
        guard let railOption = transit.options.first(where: \.fitsEndpointConstraints),
              let railGeometry = railOption.legs.first?.geometry, railGeometry.count == 3 else { throw Failure(step: "retained rail shape") }
        _ = try await library.reviewTransitRoute(proposalID: transit.id, optionID: railOption.id, reason: "Synthetic timetable and shape")

        let evidence = try await library.importFlightEvidence(at: declaration, tripID: id,
            annotation: .init(label: "TEST001 synthetic", departure: departure, arrival: departure.addingTimeInterval(660),
                from: try GeoCoordinate(latitude: 37, longitude: 127), to: try GeoCoordinate(latitude: 37, longitude: 128),
                attribution: "Authored synthetic declaration"))
        let flight = try await library.proposeFlightRoute(tripID: id, evidenceID: evidence.id, kind: .recordedTrackSamples)
        _ = try await library.reviewFlightRoute(proposalID: flight.id, keep: true, reason: "Synthetic reported samples, not actual flight identity")
        let ferryDataset = try await library.importTransit(folder: ferryFeed, attribution: "Authored synthetic ferry GTFS")
        let ferryObservations = try await library.snapshot().temporal.points.filter {
            $0.sourceID == ferry.id && $0.timestamp <= ferryDay.addingTimeInterval(600)
        }
        let ferryProposal = try await library.proposeTransitRoute(tripID: id, datasetID: ferryDataset.id, from: "A", to: "B",
            serviceDay: "20260616", includedObservationIDs: ferryObservations.map(\.id))
        guard let ferryOption = ferryProposal.options.first(where: \.fitsEndpointConstraints),
              let ferryLeg = ferryOption.legs.first, ferryLeg.mode == .ferry,
              let ferryGeometry = ferryLeg.geometry, ferryGeometry.count == 3 else { throw Failure(step: "retained ferry shape") }
        _ = try await library.reviewTransitRoute(proposalID: ferryProposal.id, optionID: ferryOption.id, reason: "Synthetic ferry shape, boarding not established")
        let unshapedDataset = try await library.importTransit(folder: unshapedFeed, attribution: "Synthetic ferry timetable without shape")
        let unshapedObservations = try await library.snapshot().temporal.points.filter {
            $0.sourceID == unshaped.id && $0.timestamp <= unshapedDay.addingTimeInterval(600)
        }
        let unshapedProposal = try await library.proposeTransitRoute(tripID: id, datasetID: unshapedDataset.id, from: "A", to: "B",
            serviceDay: "20260617", includedObservationIDs: unshapedObservations.map(\.id))
        guard let unshapedOption = unshapedProposal.options.first(where: \.fitsEndpointConstraints),
              let unshapedLeg = unshapedOption.legs.first, unshapedLeg.mode == .ferry,
              unshapedLeg.geometry == nil else { throw Failure(step: "timetable-only ferry must not have geometry") }
        _ = try await library.reviewTransitRoute(proposalID: unshapedProposal.id, optionID: unshapedOption.id,
            reason: "Keep synthetic timetable without drawing an invented path")
        let reopened = try LibrarySession.open(at: library.url)
        let presentation = try await reopened.recallMapSnapshot(tripID: id)
        guard presentation.reviewedRoadModes[roadMovement.id] == [.walking] else {
            throw Failure(step: "reviewed walking mode available to the timeline after reopen")
        }
        let map = presentation.map
        let reviewed = map.layers.filter { $0.kind == .reviewedHypothesis }
        let airLayers = reviewed.filter { $0.start >= departure && $0.start < ferryDay }
        guard reviewed.contains(where: { $0.geometry == roadPath.geometry && $0.movementID == roadMovement.id }),
              !reviewed.contains(where: { $0.geometry == originalPath.geometry }),
              reviewed.contains(where: { $0.geometry == railGeometry && $0.transportMode == "rail" }),
              reviewed.contains(where: { $0.start == ferryDay && $0.geometry == ferryGeometry && $0.transportMode == "ferry" }),
              !map.layers.contains(where: { $0.start >= unshapedDay }),
              map.unknownSpans.filter({ $0.start >= unshapedDay }).map(\.count) == [1],
              airLayers.count == 2, airLayers.allSatisfy({ $0.geometry.count == 2 && $0.transportMode == "flight" }),
              map.unknownPartCount >= 2 else { throw Failure(step: "reopened Recall layers and unbridged gap: \(map.warnings)") }
        if scaleCoverage {
            // Disjoint from the trip: models a library retaining maps from earlier trips.
            for dataset in 0..<8 {
                let file = root.appendingPathComponent("Synthetic-unrelated-\(dataset).osm")
                var xml = "<osm version='0.6'>"
                for index in 0..<10_000 {
                    let a = index * 2 + 1, b = a + 1
                    let latitude = 10.0 + Double(dataset) + Double(index) / 100_000
                    xml += "<node id='\(a)' lat='\(latitude)' lon='30'/><node id='\(b)' lat='\(latitude)' lon='30.001'/>"
                    xml += "<way id='\(index + 1)'><nd ref='\(a)'/><nd ref='\(b)'/><tag k='highway' v='residential'/></way>"
                }
                try Data((xml + "</osm>").utf8).write(to: file, options: .withoutOverwriting)
                _ = try await library.importNetwork(at: file, origin: .synthetic)
            }
            print("Coverage scale fixture: eight unrelated networks, 160,000 synthetic nodes")
        }
        // A separate session keeps the first lookup independent of map-warmed caches.
        let coverageSession = try LibrarySession.open(at: library.url)
        let clock = ContinuousClock()
        let coldStart = clock.now
        let coverage = try await coverageSession.recallRouteCoverage(tripID: id)
        let cold = coldStart.duration(to: clock.now)
        let warmStart = clock.now
        let repeatedCoverage = try await coverageSession.recallRouteCoverage(tripID: id)
        let warm = warmStart.duration(to: clock.now)
        guard coverage.records.map(\.id) == repeatedCoverage.records.map(\.id),
              coverage.records.map(\.state) == repeatedCoverage.records.map(\.state),
              coverage.warnings == repeatedCoverage.warnings else {
            throw Failure(step: "fresh and repeated coverage agree")
        }
        print("Coverage timing (fresh session / repeated, \(coverage.records.count) synthetic intervals): \(cold) / \(warm)")
        if scaleCoverage {
            let profileSession = try LibrarySession.open(at: library.url)
            let datasets = try await profileSession.networkDatasets()
            var readAndHash = Duration.zero, parse = Duration.zero, extent = Duration.zero
            var bytes = 0
            for dataset in datasets {
                let readStart = clock.now
                let raw = try await profileSession.rawNetwork(datasetID: dataset.id)
                readAndHash += readStart.duration(to: clock.now)
                bytes += raw.count
                let parseStart = clock.now
                let graph = try OSMNetworkParser.parse(raw, includeTransportWays: dataset.includesTransportWays ?? false)
                parse += parseStart.duration(to: clock.now)
                let extentStart = clock.now
                _ = try NetworkCoverageExtent(network: graph)
                extent += extentStart.duration(to: clock.now)
            }
            print("Coverage phase timing (\(datasets.count) datasets, \(bytes) bytes; separate pass): read+SHA-256 \(readAndHash), XML parse \(parse), extent \(extent)")
        }
        guard coverage.records.contains(where: {
            $0.start == unshapedDay && $0.state == .partial && $0.detail.contains("페리 운항표")
        }) else { throw Failure(step: "timetable-only ferry must explain its missing shape in coverage") }
        print("PASS: one reopened trip with reviewed walking, rail, ferry and two flight sample parts; \(map.unknownPartCount) unknown parts")
        print(library.url.path)
    }
}
