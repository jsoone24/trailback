import Foundation

extension LibrarySession {
    /// Reconstruct published legs, not just the dataset hash. A corrupted stored
    /// polyline, time, mode or endpoint cannot become a reviewed/exported route.
    func validateTransitProposalContents(_ proposal: TransitRouteProposal, workspace: TripWorkspace) throws {
        let points = proposal.observations
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        guard (2...2000).contains(points.count), Set(points.map(\.id)).count == points.count,
              points.allSatisfy({ byID[$0.id] == $0 && $0.origin != .timelineDerived }),
              zip(points, points.dropFirst()).allSatisfy({ $0.timestamp <= $1.timestamp }),
              proposal.options.count <= 30, Set(proposal.options.map(\.id)).count == proposal.options.count,
              proposal.maximumStopDistance.isFinite, (0...5000).contains(proposal.maximumStopDistance),
              proposal.timeTolerance.isFinite, (0...3600).contains(proposal.timeTolerance),
              let first = points.first, let last = points.last else { throw invalidTransitContents() }
        _ = try journalObservationProvenance(points)
        let feed = try transitFeed(datasetID: proposal.datasetID), day = try GTFSServiceDay(proposal.serviceDay)
        if let movement = proposal.photoWindowMovementID {
            let current = try photoRailPoints(workspace: workspace, revisionID: workspace.revision.id,
                analysisID: proposal.analysisID, movementID: movement)
            guard current == points, proposal.options.count == 1,
                  let option = proposal.options.first, (1...2).contains(option.legs.count), let leg = option.legs.first, let lastLeg = option.legs.last,
                  option.fitsEndpointConstraints,
                  proposal.maximumStopDistance == 750, proposal.timeTolerance == 0,
                  leg.departure >= workspace.revision.trip.start, lastLeg.arrival <= workspace.revision.trip.end else { throw invalidTransitContents() }
            let trial = try PhotoRailWindow.search(feed: feed, points: current, source: "",
                matchingID: PhotoRailWindow.Candidate.key(day: day.value, legs: option.legs))
            guard proposal.stationAnchors == trial.stationAnchors, let c = trial.candidates.first(where: { $0.serviceDay == day.value &&
                    $0.leg.fromStopID == proposal.fromStopID && $0.lastLeg.toStopID == proposal.toStopID && $0.onward?.fromStopID == proposal.viaStopID &&
                    $0.minimumTransferSeconds == option.transferMinimumSeconds && $0.legs.count == option.legs.count && zip($0.legs, option.legs).allSatisfy(equivalentLeg) }),
                  equivalentDistance(c.before, option.startTimeErrorSeconds), equivalentDistance(c.after, option.endTimeErrorSeconds),
                  equivalentDistance(c.startMeters, option.startDistanceMeters), equivalentDistance(c.endMeters, option.endDistanceMeters)
            else { throw invalidTransitContents() }
            try validateRailAccessRoads(proposal.railAccessRoads ?? [], workspace: workspace, movementID: movement, window: trial, candidateID: c.id)
            return
        }
        guard proposal.railAccessRoads == nil, proposal.stationAnchors == nil else { throw invalidTransitContents() }
        let startDistance = feed.stops[proposal.fromStopID]?.coordinate.map { GeoMath.distance(first.coordinate, $0) }
        let endDistance = feed.stops[proposal.toStopID]?.coordinate.map { GeoMath.distance(last.coordinate, $0) }
        let spatialFits = (startDistance.map { $0 + (first.accuracyMeters ?? 0) <= proposal.maximumStopDistance } ?? false) &&
            (endDistance.map { $0 + (last.accuracyMeters ?? 0) <= proposal.maximumStopDistance } ?? false) &&
            [first, last].allSatisfy { $0.accuracyMeters.map { $0.isFinite && $0 >= 0 && $0 <= proposal.maximumStopDistance } ?? true }
        for option in proposal.options {
            try Task.checkCancellation()
            guard option.legs.count == (proposal.viaStopID == nil ? 1 : 2),
                  option.legs.first?.fromStopID == proposal.fromStopID, option.legs.last?.toStopID == proposal.toStopID,
                  equivalentDistance(option.startDistanceMeters, startDistance), equivalentDistance(option.endDistanceMeters, endDistance),
                  let departure = option.legs.first?.departure, let arrival = option.legs.last?.arrival else { throw invalidTransitContents() }
            for leg in option.legs {
                // A historical timetable-only leg remains valid without a shape. Any
                // saved geometry still has to match a fresh reconstruction exactly.
                let published = try feed.scheduledLegs(from: leg.fromStopID, to: leg.toStopID, day: day, limit: 1000,
                    departureWindow: .init(start: leg.departure, duration: 0), arrivalWindow: .init(start: leg.arrival, duration: 0),
                    includeOrderedGeometry: leg.geometry != nil)
                guard published.contains(where: { equivalentLeg($0, leg) }) else { throw invalidTransitContents() }
            }
            if let via = proposal.viaStopID {
                guard option.legs[0].toStopID == via, option.legs[1].fromStopID == via,
                      let connection = feed.connection(arriving: option.legs[0], departing: option.legs[1]),
                      option.transferMinimumSeconds == connection.minimumSeconds else { throw invalidTransitContents() }
            } else if option.transferMinimumSeconds != nil { throw invalidTransitContents() }
            let startError = abs(departure.timeIntervalSince(first.timestamp)), endError = abs(arrival.timeIntervalSince(last.timestamp))
            let fits = departure >= workspace.revision.trip.start && arrival <= workspace.revision.trip.end && spatialFits &&
                startError <= proposal.timeTolerance && endError <= proposal.timeTolerance
            guard equivalentDistance(option.startTimeErrorSeconds, startError), equivalentDistance(option.endTimeErrorSeconds, endError),
                  option.fitsEndpointConstraints == fits else { throw invalidTransitContents() }
        }
    }
    private func invalidTransitContents() -> LibraryError {
        .temporal(String(localized: "저장한 시간표 후보와 원래 위치·공개 운행 형상이 일치하지 않습니다. 원본과 이력은 보존하며 다시 계산해야 합니다."))
    }
    private func equivalentDistance(_ a: Double?, _ b: Double?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): a.isFinite && b.isFinite && abs(a - b) <= 0.001
        default: false
        }
    }
    private func equivalentLeg(_ a: GTFSScheduledLeg, _ b: GTFSScheduledLeg) -> Bool {
        guard a.tripID == b.tripID, a.routeID == b.routeID, a.fromStopID == b.fromStopID, a.toStopID == b.toStopID,
              a.fromSequence == b.fromSequence, a.toSequence == b.toSequence, a.mode == b.mode,
              a.departure == b.departure, a.arrival == b.arrival, a.approximateTimes == b.approximateTimes,
              a.evidenceState == b.evidenceState, a.assumptions == b.assumptions else { return false }
        switch (a.geometry, b.geometry) {
        case (nil, nil): return true
        case let (lhs?, rhs?):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { GeoMath.distance($0, $1) <= 0.001 }
        default: return false
        }
    }
}
