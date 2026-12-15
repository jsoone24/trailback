import Foundation
import CryptoKit

extension LibrarySession {
    public func transitRouteSnapshot() throws -> TransitRouteSnapshot {
        try TransitRouteSnapshot(datasets: transitDatasets(), proposals: database.entities("transitProposal", as: TransitRouteProposal.self), reviews: database.entities("transitReview", as: TransitRouteReview.self))
    }

    @discardableResult public func proposeTransitRoute(tripID: UUID, datasetID: UUID, from: String, via: String? = nil, to: String, serviceDay: String,
        includedObservationIDs: [UUID]? = nil, maximumStopDistance: Double = 500, timeTolerance: Double = 600,
        persist: Bool = true) throws -> TransitRouteProposal {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale, maximumStopDistance.isFinite, (0...5000).contains(maximumStopDistance),
              timeTolerance.isFinite, (0...3600).contains(timeTolerance), let dataset = try transitDatasets().first(where: { $0.id == datasetID }) else {
            throw LibraryError.temporal(String(localized: "현재 여행 분석과 보관된 대중교통 자료를 선택하고, 출발·도착 지점의 거리와 시간 범위를 확인하세요."))
        }
        return try computeTransitRoute(workspace: workspace, analysis: analysis, dataset: dataset, feed: transitFeed(datasetID: datasetID),
            from: from, via: via, to: to, serviceDay: serviceDay, includedObservationIDs: includedObservationIDs,
            maximumStopDistance: maximumStopDistance, timeTolerance: timeTolerance,
            existing: transitRouteSnapshot().proposals, persist: persist)
    }

    /// Caller must verify raw feed bytes once in the surrounding read/write
    /// snapshot. Repeated endpoint/day queries reuse that exact immutable feed.
    func computeTransitRoute(workspace: TripWorkspace, analysis: TripAnalysis, dataset: TransitDataset, feed: GTFSFeed,
        from: String, via: String? = nil, to: String, serviceDay: String, includedObservationIDs: [UUID]?,
        maximumStopDistance: Double, timeTolerance: Double, existing: [TransitRouteProposal], persist: Bool) throws -> TransitRouteProposal {
        let tripID = workspace.revision.trip.id
        let eligible = workspace.observations.filter { $0.origin != .timelineDerived }
        let requested = Set(includedObservationIDs ?? eligible.map(\.id))
        let points = eligible.filter { requested.contains($0.id) }.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
        guard (2...2000).contains(points.count), points.count == requested.count, let first = points.first, let last = points.last else {
            throw LibraryError.temporal(String(localized: "이번 여행에서 기기나 사용자가 기록한 위치를 2~2,000개 선택하세요. 타임라인이 추정한 경로는 출발·도착 지점의 근거로 쓰지 않습니다."))
        }
        let day = try GTFSServiceDay(serviceDay)
        struct Request: Encodable {
            let version = "gtfs-endpoint-hypothesis-v3-ordered-shape"
            let analysis: UUID; let digest: String; let from: String; let via: String?; let to: String; let day: String
            let observations: [UUID]; let radius: Double; let tolerance: Double
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let request = Request(analysis: analysis.id, digest: dataset.contentDigest, from: from, via: via, to: to, day: day.value, observations: points.map(\.id), radius: maximumStopDistance, tolerance: timeTolerance)
        let signature = SHA256.hash(data: try encoder.encode(request)).map { String(format: "%02x", $0) }.joined()
        if let existing = existing.last(where: { $0.requestSignature == signature }) { return existing }
        var combinations: [(legs: [GTFSScheduledLeg], minimum: Int?, notes: [String])] = []
        let departureWindow = DateInterval(start: first.timestamp.addingTimeInterval(-timeTolerance), end: first.timestamp.addingTimeInterval(timeTolerance))
        let arrivalWindow = DateInterval(start: last.timestamp.addingTimeInterval(-timeTolerance), end: last.timestamp.addingTimeInterval(timeTolerance))
        if let via {
            let arriving = try feed.scheduledLegs(from: from, to: via, day: day, departureWindow: departureWindow)
            let departing = try feed.scheduledLegs(from: via, to: to, day: day, arrivalWindow: arrivalWindow)
            for a in arriving {
                try Task.checkCancellation()
                for b in departing {
                    if let connection = feed.connection(arriving: a, departing: b) { combinations.append((connection.legs, connection.minimumSeconds, connection.assumptions)) }
                }
            }
        } else { combinations = try feed.scheduledLegs(from: from, to: to, day: day,
            departureWindow: departureWindow, arrivalWindow: arrivalWindow).map { ([$0], nil, []) } }
        // Preserve a bounded incompatible comparison when no timetable fits the
        // source times. Valid late-day services are filtered before either cap.
        if combinations.isEmpty {
            if let via {
                let arriving = try feed.scheduledLegs(from: from, to: via, day: day)
                let departing = try feed.scheduledLegs(from: via, to: to, day: day)
                for a in arriving { for b in departing {
                    try Task.checkCancellation()
                    if let connection = feed.connection(arriving: a, departing: b) { combinations.append((connection.legs, connection.minimumSeconds, connection.assumptions)) }
                } }
            } else { combinations = try feed.scheduledLegs(from: from, to: to, day: day).map { ([$0], nil, []) } }
        }
        let startDistance = feed.stops[from]?.coordinate.map { GeoMath.distance(first.coordinate, $0) }
        let endDistance = feed.stops[to]?.coordinate.map { GeoMath.distance(last.coordinate, $0) }
        let accuracyFits = [first, last].allSatisfy { $0.accuracyMeters.map { $0.isFinite && $0 >= 0 && $0 <= maximumStopDistance } ?? true }
        let spatialFits = (startDistance.map { $0 + (first.accuracyMeters ?? 0) <= maximumStopDistance } ?? false) &&
            (endDistance.map { $0 + (last.accuracyMeters ?? 0) <= maximumStopDistance } ?? false) && accuracyFits
        let ordered = combinations.sorted { ($0.legs.first?.departure ?? .distantFuture) < ($1.legs.first?.departure ?? .distantFuture) }
        let options = ordered.prefix(30).compactMap { combination -> TransitRouteOption? in
            guard let departure = combination.legs.first?.departure, let arrival = combination.legs.last?.arrival else { return nil }
            let startError = abs(departure.timeIntervalSince(first.timestamp)), endError = abs(arrival.timeIntervalSince(last.timestamp))
            let periodFits = departure >= workspace.revision.trip.start && arrival <= workspace.revision.trip.end
            return TransitRouteOption(id: UUID(), legs: combination.legs, transferMinimumSeconds: combination.minimum, startDistanceMeters: startDistance, endDistanceMeters: endDistance,
                startTimeErrorSeconds: startError, endTimeErrorSeconds: endError, fitsEndpointConstraints: periodFits && spatialFits && startError <= timeTolerance && endError <= timeTolerance,
                assumptions: combination.notes + ["Endpoint-only hypothesis: intermediate observations are retained for review but are not matched to the timetable.",
                    "Endpoint sample accuracy is used when supplied; absent accuracy remains unknown. These bounds are not calibrated confidence.",
                    "At most 100 scheduled legs per query and 30 combined alternatives; results are not exhaustive."])
        }
        let proposal = TransitRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature, datasetID: dataset.id, datasetDigest: dataset.contentDigest,
            serviceDay: day.value, fromStopID: from, viaStopID: via, toStopID: to, maximumStopDistance: maximumStopDistance, timeTolerance: timeTolerance,
            observations: points, isPartial: points.count != eligible.count, options: options,
            unknownReason: options.isEmpty ? "No supported fixed-time service/connection for this service day and stop selection. No transit geometry is invented." : nil,
            requestSignature: signature, createdAt: Date())
        if persist { try database.insert(proposal, id: proposal.id, kind: "transitProposal") }
        return proposal
    }

    @discardableResult public func reviewTransitRoute(proposalID: UUID, optionID: UUID?, reason: String) throws -> TransitRouteReview {
        let snapshot = try transitRouteSnapshot()
        guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }) else { throw LibraryError.temporal(String(localized: "대중교통 경로 후보를 찾을 수 없습니다.")) }
        // Withdrawing a hypothesis does not endorse its geometry. Allow the user
        // to withdraw a choice even if newer evidence rules now reject it.
        if optionID != nil || proposal.photoWindowMovementID == nil { try validateTransitProposal(proposal) }
        guard !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000 else { throw LibraryError.temporal(String(localized: "이 운행편을 선택한 근거를 4,000자 이내로 적으세요.")) }
        if let optionID {
            if let movement = proposal.photoWindowMovementID,
               snapshot.proposals.contains(where: { other in other.id != proposal.id && other.tripID == proposal.tripID &&
                    other.analysisID == proposal.analysisID && other.photoWindowMovementID == movement && snapshot.review(for: other.id)?.optionID != nil }) {
                throw LibraryError.temporal(String(localized: "이 구간에 다른 운행편을 저장했습니다. 사진 사이의 열차 찾기에서 운행편을 다시 선택하세요."))
            }
            guard proposal.options.contains(where: { $0.id == optionID && $0.fitsEndpointConstraints }) else { throw LibraryError.temporal(String(localized: "이 경로는 출발·도착 지점이나 시간, 여행 기간에 맞지 않습니다. 촬영 시각과 정류장, 선택한 위치를 확인하세요.")) }
        }
        let review = TransitRouteReview(id: UUID(), proposalID: proposalID, optionID: optionID, reason: reason, createdAt: Date(), supersedesID: snapshot.review(for: proposalID)?.id)
        try database.insert(review, id: review.id, kind: "transitReview")
        return review
    }

    public func exportReviewedTransitRoute(proposalID: UUID, to folder: URL) throws -> URL {
        let snapshot = try transitRouteSnapshot()
        guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }), let review = snapshot.review(for: proposalID), let optionID = review.optionID,
              let option = proposal.options.first(where: { $0.id == optionID && $0.fitsEndpointConstraints }), let source = snapshot.datasets.first(where: { $0.id == proposal.datasetID }) else {
            throw LibraryError.temporal(String(localized: "출발·도착 지점에 맞는 대중교통 경로 후보를 검토한 뒤 내보내세요."))
        }
        try validateTransitProposal(proposal)
        let geometries = option.legs.compactMap(\.geometry)
        guard geometries.count == option.legs.count, !geometries.isEmpty, geometries.allSatisfy({ $0.count >= 2 }) else { throw LibraryError.temporal(String(localized: "자료에서 일부 구간의 운행 경로를 확인하지 못했습니다. 누락된 구간을 직선으로 연결하거나 불완전한 경로를 내보내지 않습니다.")) }
        let formatter = ISO8601DateFormatter()
        let legs: [[String: Any]] = option.legs.map { ["tripID": $0.tripID, "routeID": $0.routeID, "mode": $0.mode.rawValue,
            "fromStopID": $0.fromStopID, "toStopID": $0.toStopID, "departureUTC": formatter.string(from: $0.departure), "arrivalUTC": formatter.string(from: $0.arrival), "assumptions": $0.assumptions] }
        var properties: [String: Any] = ["evidenceState": "inferred", "proposalID": proposal.id.uuidString, "reviewID": review.id.uuidString, "reason": review.reason,
            "analysisID": proposal.analysisID.uuidString, "datasetSHA256": source.contentDigest, "attribution": source.attribution, "serviceDay": proposal.serviceDay,
            "analysisInputSHA256": proposal.analysisSignature, "maximumStopDistanceMeters": proposal.maximumStopDistance, "endpointTimeToleranceSeconds": proposal.timeTolerance,
            "startTimeErrorSeconds": option.startTimeErrorSeconds, "endTimeErrorSeconds": option.endTimeErrorSeconds,
            "partialObservationSelection": proposal.isPartial, "observationIDs": proposal.observations.map { $0.id.uuidString }, "legs": legs, "assumptions": option.assumptions]
        if let movement = proposal.photoWindowMovementID {
            properties["timingBasis"] = "scheduledServiceInsidePhotoInterval"
            if let anchors = proposal.stationAnchors {
                properties["stationDistanceBasis"] = "stationBracketingObservations"
                properties["boardingObservationID"] = anchors.boarding.uuidString
                properties["alightingObservationID"] = anchors.alighting.uuidString
            }
            properties["movementID"] = movement.uuidString
            properties["secondsBeforeDeparture"] = option.startTimeErrorSeconds
            properties["secondsAfterArrival"] = option.endTimeErrorSeconds
            for key in ["endpointTimeToleranceSeconds", "startTimeErrorSeconds", "endTimeErrorSeconds"] { properties.removeValue(forKey: key) }
        }
        if let distance = option.startDistanceMeters { properties["startStopDistanceMeters"] = distance }
        if let distance = option.endDistanceMeters { properties["endStopDistanceMeters"] = distance }
        properties["unrepresentedConnections"] = proposal.unknownConnections(for: option).map(\.rawValue)
        if let minimum = option.transferMinimumSeconds { properties["transferMinimumSeconds"] = minimum }
        if let license = source.licenseURL { properties["licenseURL"] = license }
        let provenance = try journalObservationProvenance(proposal.observations)
        properties["sourceSHA256"] = provenance.digests
        if !provenance.mapPlaces.isEmpty {
            properties["photoMapPlaces"] = try JSONSerialization.jsonObject(with:JSONEncoder().encode(provenance.mapPlaces))
        }
        properties["observationOrigins"] = proposal.observations.map { $0.origin.rawValue }
        let feature: [String: Any] = ["type": "Feature", "geometry": ["type": "MultiLineString", "coordinates": geometries.map { $0.map { [$0.longitude, $0.latitude] } }], "properties": properties]
        var features = [feature]
        for road in proposal.railAccessRoads ?? [] {
            var proof: [String: Any] = ["part": road.side.rawValue, "mode": road.path.mode.rawValue, "evidenceState": "inferred",
                "timingBasis": "recordedAccessObservations", "startUTC": formatter.string(from: road.start), "endUTC": formatter.string(from: road.end),
                "observationIDs": road.observationIDs.map(\.uuidString), "datasetSHA256": road.source.contentDigest,
                "attribution": road.source.attribution, "wayIDs": road.path.wayIDs, "reviewID": review.id.uuidString, "reason": review.reason]
            if let url = road.source.licenseURL { proof["licenseURL"] = url }
            features.append(["type": "Feature", "geometry": ["type": "LineString",
                "coordinates": road.path.geometry.map { [$0.longitude, $0.latitude] }], "properties": proof])
        }
        let data = try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.prettyPrinted, .sortedKeys])
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let output = try SafePath.resolve("Transit-\(proposal.id.uuidString)-\(review.id.uuidString).geojson", under: folder)
        try ExclusiveFileExport.write(data, to: output)
        return output
    }
    func validateTransitProposal(_ proposal: TransitRouteProposal, currentWorkspace: TripWorkspace? = nil) throws {
        let workspace = try currentWorkspace ?? tripWorkspace(tripID: proposal.tripID)
        guard !workspace.isAnalysisStale, workspace.analysis?.id == proposal.analysisID,
              workspace.analysis?.inputSignature == proposal.analysisSignature,
              try transitDatasets().contains(where: { $0.id == proposal.datasetID && $0.contentDigest == proposal.datasetDigest }) else { throw LibraryError.temporal(String(localized: "여행 자료가 변경됐습니다. 여행을 다시 분석하고 대중교통 경로 후보를 새로 계산하세요.")) }
        _ = try rawTransitFiles(datasetID: proposal.datasetID)
        try validateTransitProposalContents(proposal, workspace: workspace)
    }
}
