import Foundation

/// A scheduled train wholly between observations. The portions before and after
/// the published leg are unknown; neither photo is treated as a boarding scan.
public struct PhotoRailWindow: Sendable {
    public struct Candidate: Identifiable, Sendable {
        public let id: String
        public let serviceDay: String
        public let leg: GTFSScheduledLeg
        public let from, to, route: String
        public internal(set) var before, after: Double
        public let startMeters, endMeters: Double
        public internal(set) var onward: GTFSScheduledLeg?
        public internal(set) var interchange: String?
        public internal(set) var minimumTransferSeconds: Int?
        public var legs: [GTFSScheduledLeg] { onward.map { [leg, $0] } ?? [leg] }
        public var lastLeg: GTFSScheduledLeg { onward ?? leg }
        public static func key(day: String, legs: [GTFSScheduledLeg]) -> String {
            let ids = legs.map { "\(day):\($0.tripID):\($0.fromSequence):\($0.toSequence)" }
            return ids.count == 1 ? ids[0] : "transfer/" + ids.map { Data($0.utf8).base64EncodedString() }.joined(separator: ".")
        }
    }
    let observations: [TrackObservation]
    public let candidates: [Candidate]
    var directSetComplete = false
    public let timeZoneID: String
    public let detail: String
    public let stationAnchors: RailWindowAnchors?
    public let sourceName: String
    public internal(set) var digest: String?
    public internal(set) var scheduleConflict: PhotoRailScheduleConflict?

    static func search(feed: GTFSFeed, points allPoints: [TrackObservation], source: String, stations prepared: PhotoRailStations? = nil,
                       intervals: [DateInterval]? = nil, matchingID: String? = nil) throws -> Self {
        var anchors: RailWindowAnchors?
        func result(_ candidates: [Candidate], _ detail: String) -> Self {
            let adjusted = candidates.map { c in
                var candidate = c
                if let first = allPoints.first, let last = allPoints.last {
                    candidate.before = c.leg.departure.timeIntervalSince(first.timestamp)
                    candidate.after = last.timestamp.timeIntervalSince(c.lastLeg.arrival)
                }
                return candidate
            }
            return Self(observations: allPoints, candidates: adjusted, timeZoneID: feed.timeZoneID, detail: detail, stationAnchors: anchors, sourceName: source)
        }
        guard (2...2000).contains(allPoints.count), let first = allPoints.first, let last = allPoints.last,
              zip(allPoints, allPoints.dropFirst()).allSatisfy({ $0.timestamp < $1.timestamp }),
              last.timestamp.timeIntervalSince(first.timestamp) <= 6 * 3600 else {
            return result([], String(localized: "순서가 분명한 6시간 이내의 위치 기록이 필요합니다."))
        }
        let stations = try prepared ?? PhotoRailStations(feed)
        if let period = try feed.outsidePublishedRailPeriod([DateInterval(start: first.timestamp, end: last.timestamp)], latestClock: stations.maxClock) {
            return result([], String(localized: "이 시간표는 촬영 날짜를 포함하지 않습니다. \(String(describing: period))"))
        }
        guard let bounds = stations.observedWindow(allPoints) else {
            return result([], String(localized: "서로 다른 역의 750m 안에 있는 승차 쪽 기록과 그보다 늦은 하차 쪽 기록이 필요합니다."))
        }
        if bounds.lowerBound != 0 || bounds.upperBound != allPoints.count - 1 {
            guard RailWindowAnchors.plausibleAccess(allPoints, bounds: bounds) else {
                return result([], String(localized: "역 앞뒤의 위치 기록에 시각·거리 충돌이 있어 열차를 제안하지 않습니다."))
            }
            anchors = RailWindowAnchors(boarding: allPoints[bounds.lowerBound].id, alighting: allPoints[bounds.upperBound].id)
        }
        let points = Array(allPoints[bounds]), a = allPoints[bounds.lowerBound], b = allPoints[bounds.upperBound]
        let starts = stations.nearby(a, boarding: true), ends = stations.nearby(b, boarding: false)
        let window = DateInterval(start: a.timestamp, end: b.timestamp)
        var cal = Calendar(identifier:.gregorian); guard let zone = TimeZone(identifier:feed.timeZoneID) else { throw LibraryError.temporal(String(localized: "시간표의 시간대를 확인하세요.")) }
        cal.timeZone = zone
        let fmt = ZoneFormatter(); fmt.locale = Locale(identifier:"en_US_POSIX"); fmt.timeZone = zone; fmt.dateFormat = "yyyyMMdd"
        let start = cal.startOfDay(for:a.timestamp), end = cal.startOfDay(for:b.timestamp)
        var day = cal.date(byAdding:.day,value: -min(7, stations.maxClock / 86400 + 1),to:start)!
        var days = [GTFSServiceDay]()
        var candidates = [Candidate](), missingShape = false, timingMismatch = false, reachedLimit = false
        while day <= end {
            let serviceDay = try GTFSServiceDay(fmt.string(from:day))
            days.append(serviceDay)
            for (from,d1) in starts { for (to,d2) in ends where from.id != to.id {
                try Task.checkCancellation()
                let found = try feed.scheduledLegs(from:from.id,to:to.id,day:serviceDay,limit:1000,departureWindow:window,arrivalWindow:window)
                reachedLimit = reachedLimit || found.count == 1000
                for leg in found where PhotoRailStations.accepts(leg.mode) {
                    let id = "\(serviceDay.value):\(leg.tripID):\(leg.fromSequence):\(leg.toSequence)"
                    if let matchingID, matchingID != id { continue }
                    if let intervals, !intervals.contains(where: { leg.departure < $0.end && leg.arrival > $0.start }) { continue }
                    guard leg.departure >= a.timestamp, leg.arrival <= b.timestamp, leg.departure < leg.arrival else { continue }
                    guard let shape = leg.geometry, shape.count >= 2 else { missingShape = true; continue }
                    // Respect every intermediate observation. Before/after the ride
                    // it must still be near the corresponding station; during it,
                    // match positions in order on the published shape.
                    guard let fc=from.coordinate, let tc=to.coordinate else { continue }
                    guard let firstVertex = shape.first, let lastVertex = shape.last,
                          GeoMath.distance(firstVertex, fc) <= 750, GeoMath.distance(lastVertex, tc) <= 750 else { continue }
                    // Exclude impossible station access on foot even under the generous walking
                    // ceiling. This is a lower bound, not an inferred access path or walking time.
                    let walking = RoadRouter.maximumWalkingMetersPerSecond
                    guard max(0,d1-(a.accuracyMeters ?? 0)) <= walking * leg.departure.timeIntervalSince(a.timestamp) + 1,
                          max(0,d2-(b.accuracyMeters ?? 0)) <= walking * b.timestamp.timeIntervalSince(leg.arrival) + 1 else { continue }
                    let outside = points.filter { $0.timestamp <= leg.departure || $0.timestamp >= leg.arrival }
                    guard outside.allSatisfy({ point in
                        let approaching = point.timestamp <= leg.departure
                        let distance = GeoMath.distance(point.coordinate, approaching ? fc : tc)
                        let time = approaching ? leg.departure.timeIntervalSince(point.timestamp) : point.timestamp.timeIntervalSince(leg.arrival)
                        let error = point.accuracyMeters ?? 0
                        // A later photograph can rule out a departure even if the first photo
                        // left plenty of time. Do not assume the person walked to the station.
                        return distance + error <= 750 &&
                            max(0, distance - error) <= RoadRouter.maximumDrivingMetersPerSecond * time + 1
                    }) else { continue }
                    let inside = points.filter { $0.timestamp >= leg.departure && $0.timestamp <= leg.arrival }
                    let option = TransitRouteOption(id:UUID(),legs:[leg],transferMinimumSeconds:nil,startDistanceMeters:d1,endDistanceMeters:d2,startTimeErrorSeconds:0,endTimeErrorSeconds:0,fitsEndpointConstraints:false,assumptions:[])
                    if !inside.isEmpty, try !TransitShapeObservationMatch.fits(points:inside,option:option,radius:750,tolerance:0) { continue }
                    guard try feed.matchesScheduledPortions(inside, leg: leg) else { timingMismatch = true; continue }
                    candidates.append(.init(id:id,serviceDay:serviceDay.value,leg:leg,from:from.name,to:to.name,route:feed.routes[leg.routeID]?.name ?? leg.routeID,before:leg.departure.timeIntervalSince(a.timestamp),after:b.timestamp.timeIntervalSince(leg.arrival),startMeters:d1,endMeters:d2))
                }
            } }
            day = cal.date(byAdding:.day,value:1,to:day)!
        }
        if candidates.isEmpty, matchingID == nil || matchingID!.hasPrefix("transfer/") {
            candidates = try transferCandidates(feed: feed, points: points, starts: starts, ends: ends, days: days, intervals: intervals, matchingID: matchingID)
            if !candidates.isEmpty {
                return result(candidates, String(localized: "같은 운행일에 다른 노선으로 한 번 갈아탈 수 있는 일정입니다. 환승역 안의 동선과 실제 탑승은 미확인입니다."))
            }
        }
        if candidates.isEmpty, matchingID == nil, !missingShape, !timingMismatch,
           intervals == nil || intervals!.contains(where: { $0.intersects(window) }),
           let conflict = try PhotoRailScheduleConflict.compare(feed: feed, starts: starts, ends: ends, days: days, window: window, source: source) {
            var rejected = result([], String(localized: "두 역의 기록 시각과 맞는 열차 후보가 없습니다."))
            rejected.scheduleConflict = conflict
            return rejected
        }
        candidates.sort { ($0.leg.departure,$0.id) < ($1.leg.departure,$1.id) }
        var output = result(Array(candidates.prefix(32)), candidates.isEmpty ? (timingMismatch ? String(localized: "운행 중 위치 기록이 중간역 시각에 해당하는 선로·정차 위치와 맞지 않거나 해당 형상을 확인할 수 없습니다.") : missingShape ? String(localized: "시간표에 맞는 편이 있지만 실제 노선 형상이 없습니다.") : String(localized: "두 기록 사이에 운행을 마치고 위치 단서에도 맞는 직통 또는 같은 역에서 한 번 환승하는 일정이 없습니다.")) : String(localized: "사진 사이에 출발하고 도착하는 직통 운행 후보입니다. 전후 이동·대기와 실제 탑승은 미확인입니다.") + (candidates.count > 32 ? String(localized: " 출발 순서로 앞의 32편을 표시합니다.") : ""))
        output.directSetComplete = !missingShape && !reachedLimit && candidates.count <= 32 && matchingID == nil
        return output
    }
}

extension LibrarySession {
    public func previewPhotoRailWindow(folder: URL, tripID: UUID, revisionID: UUID, analysisID: UUID, movementID: UUID, intervals: [DateInterval]? = nil) throws -> PhotoRailWindow {
        let points = try photoRailPoints(workspace: tripWorkspace(tripID: tripID), revisionID: revisionID, analysisID: analysisID, movementID: movementID)
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        let (files,feed) = try Self.readTransitFolder(folder)
        var result = try PhotoRailWindow.search(feed:feed,points:points,source:folder.lastPathComponent, intervals:intervals)
        result.digest = try Self.transitBundle(files).digest
        return result
    }
    public func previewPhotoRailWindow(datasetID: UUID, tripID: UUID, revisionID: UUID, analysisID: UUID, movementID: UUID, intervals: [DateInterval]? = nil) throws -> PhotoRailWindow {
        guard let source = try transitDatasets().first(where: { $0.id == datasetID }) else { throw LibraryError.temporal(String(localized: "보관 시간표를 다시 선택하세요.")) }
        let points = try photoRailPoints(workspace: tripWorkspace(tripID: tripID), revisionID: revisionID, analysisID: analysisID, movementID: movementID)
        var result = try PhotoRailWindow.search(feed: transitFeed(datasetID: datasetID), points: points, source: source.title, intervals: intervals)
        result.digest = source.contentDigest
        return result
    }

    func photoRailPoints(workspace: TripWorkspace, revisionID: UUID, analysisID: UUID, movementID: UUID) throws -> [TrackObservation] {
        guard !workspace.isAnalysisStale, workspace.revision.id == revisionID, workspace.analysis?.id == analysisID,
              let movement = workspace.analysis?.movements.first(where:{$0.id == movementID}) else { throw LibraryError.temporal(String(localized: "현재 여행에서 구간을 다시 선택하세요.")) }
        let wanted = Set(movement.pointIDs)
        let base = workspace.observations.filter { wanted.contains($0.id) }
        guard base.count == wanted.count, base.count == movement.pointIDs.count else { throw LibraryError.temporal(String(localized: "구간의 위치 기록이 변경되었습니다.")) }
        var verified = Set<UUID>()
        return try constrainedPhotoRailPoints(base, constraints: PhotoTrackRouteConstraints(observations: workspace.observations), verified: &verified)
    }

    func constrainedPhotoRailPoints(_ base: [TrackObservation], constraints: PhotoTrackRouteConstraints, verified: inout Set<UUID>) throws -> [TrackObservation] {
        guard !base.contains(where: { $0.origin == .timelineDerived }) else { throw LibraryError.temporal(String(localized: "추정된 위치만으로 열차를 대조할 수 없습니다.")) }
        let wanted = Set(base.map(\.id))
        let selected = try constraints.select(photoPoints: base)
        if let issue = selected.unknownReason { throw LibraryError.temporal(issue) }
        guard wanted.isSubset(of:Set(selected.points.map(\.id))) else { throw LibraryError.temporal(String(localized: "동시각의 위치 기록을 먼저 검토하세요.")) }
        try verifyRoutingTrackSupport(selected.supportingTrackPoints + base.filter { $0.origin.isTrackEvidence }, verified: &verified)
        return selected.points
    }
}
