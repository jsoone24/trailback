import Foundation

public struct RecallMapLayer: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case sampleTrace, reviewedHypothesis, unreviewedHypothesis }
    public let id: String
    public let dayKey: String?
    public let start: Date
    public let end: Date
    public let geometry: [GeoCoordinate]
    public let observationIDs: [UUID]
    public let kind: Kind
    public let title: String
    public let attribution: String
    public let licenseURL: String?
    public var roadProposalID: UUID? = nil
    public var roadMode: RoadMode? = nil
    public var manualMode: TravelMode? = nil
    public var transportMode: String? = nil
    public var movementID: UUID? = nil
    public var ferryPhotoWindow: FerryPhotoWindow? = nil
    public var excursionRouteID: UUID? = nil
    public var ferryAnchorReviewID: UUID? = nil
    public var photoRailMovementID: UUID? = nil
    /// The chain of the owner-drawn route this line is a leg of (`RecallOwnerRoute.routeID`).
    public var ownerRouteID: UUID? = nil
    /// A leg of an owner-drawn route that no road joined: drawn as an unconfirmed connection, never as travelled.
    public var isUnconfirmedLink = false
    public struct RoadTiming: Equatable, Sendable {
        public let distanceMeters: Double
        public let minimumSeconds: TimeInterval
        public let repeatedDirectedEdges: Int
        public var pace: RoadPaceEvidence? = nil
        public var pedestrianMatch: PedestrianRoadMatch?
        public var needsWalkwayCheck = false
        /// nil: draw the original line; []: no drawable edges. Full geometry stays available for review.
        public var walkingMapParts: [[GeoCoordinate]]?
        public var snapDistances: [Double] = []
        public var walkwayComparison: WalkwayComparison?
        public var walkwayAnchorConflict: WalkwayAnchorConflict?
        /// The walks drawn at the start and end of a vehicle's line (`NetworkPath.accessWalk`).
        public var accessWalk: NetworkPath.AccessWalk? = nil
    }
    public var roadTiming: RoadTiming? = nil
    public var roadSourceTitle: String? = nil
    /// A road guess of the walk, drive or ride the owner chose for its move. It is drawn even where the
    /// photo times make it look like a flight (`isUnreviewedFlightHop`): the owner's choice is never hidden.
    public var ownerChoseMode = false
    /// The recorded time of each geometry point, for a recorded track only.
    public var pointTimes: [Date]? = nil
    public var mapLineParts: [[GeoCoordinate]] {
        if kind == .unreviewedHypothesis, roadMode == .walking, let parts = roadTiming?.walkingMapParts { return parts }
        return [geometry]
    }
    public func displaying(dayKey: String?) -> Self {
        var copy = Self(id: id, dayKey: dayKey, start: start, end: end, geometry: geometry, observationIDs: observationIDs,
            kind: kind, title: title, attribution: attribution, licenseURL: licenseURL, roadProposalID: roadProposalID, roadMode: roadMode,
            manualMode: manualMode, transportMode: transportMode, movementID: movementID, ferryPhotoWindow: ferryPhotoWindow, excursionRouteID: excursionRouteID, ferryAnchorReviewID: ferryAnchorReviewID, photoRailMovementID: photoRailMovementID, roadTiming: roadTiming, roadSourceTitle: roadSourceTitle, ownerChoseMode: ownerChoseMode, pointTimes: pointTimes)
        copy.ownerRouteID = ownerRouteID; copy.isUnconfirmedLink = isUnconfirmedLink
        return copy
    }

    /// A recorded track drawn day by day. The recording stays unbroken: each day's records are that
    /// day's line, and the recorded step from the last record before midnight to the first after
    /// joins them as a short line of no single day. No position is made up at midnight. A layer
    /// without per-point times, or within one day, is returned whole.
    public func dayParts(_ days: [TripRecallDay]) -> [RecallMapLayer] {
        guard kind == .sampleTrace, let times = pointTimes, times.count == geometry.count, times.count == observationIDs.count,
              times.count >= 2 else { return [self] }
        var cursor = 0
        let dayIndex = times.map { time -> Int? in
            while cursor < days.count, days[cursor].interval.end <= time { cursor += 1 }
            return cursor < days.count && days[cursor].contains(time) ? cursor : nil
        }
        func part(_ range: Range<Int>, day: Int?) -> RecallMapLayer {
            RecallMapLayer(id: "trace:\(observationIDs[range.lowerBound]):\(observationIDs[range.upperBound - 1])", dayKey: day.map { days[$0].id },
                start: times[range.lowerBound], end: times[range.upperBound - 1], geometry: Array(geometry[range]),
                observationIDs: Array(observationIDs[range]), kind: kind, title: title, attribution: attribution, licenseURL: licenseURL,
                pointTimes: Array(times[range]))
        }
        guard dayIndex.contains(where: { $0 != dayIndex[0] }) else { return [part(0..<times.count, day: dayIndex[0])] }
        var parts: [RecallMapLayer] = [], first = 0
        for index in 1...times.count where index == times.count || dayIndex[index] != dayIndex[first] {
            if index - first >= 2 { parts.append(part(first..<index, day: dayIndex[first])) }
            if index < times.count { parts.append(part((index - 1)..<(index + 1), day: nil)) }
            first = index
        }
        return parts
    }
}

extension Array where Element == RecallMapLayer {
    /// The line points that frame one day's map. A recorded track counts only by that day's own
    /// records, never by the step into the next day or the rest of a night-long recording.
    public func framing(dayKey: String) -> [GeoCoordinate] {
        filter { $0.kind != .sampleTrace || $0.dayKey == dayKey }.flatMap(\.geometry)
    }
}

public struct RecallMapSnapshot: Equatable, Sendable {
    public struct UnknownSpan: Equatable, Sendable {
        public let start: Date
        public let end: Date
        public let count: Int
        public var photoRailMovementID: UUID? = nil
    }
    public let layers: [RecallMapLayer]
    public let gapCount: Int
    public let unknownPartCount: Int
    public let multiDayRouteCount: Int
    public let warnings: [String]
    public var unknownSpans: [UnknownSpan] = []

    /// Report only transport lines that can actually be drawn. These do not
    /// imply that an overlapping movement or its connections are resolved.
    public func reviewedTransportLayers(in scope: RecallMapDayScope) -> [RecallMapLayer] {
        layers.filter {
            $0.kind == .reviewedHypothesis &&
                ($0.transportMode != nil || $0.manualMode.map { [.flight, .ferry, .rail].contains($0) } == true) &&
                $0.geometry.count >= 2 && scope.overlaps(start: $0.start, end: $0.end)
        }
    }

    /// A span crossing several selected days is counted only once.
    public func unknownCount(in scope: RecallMapDayScope) -> Int {
        unknownSpans.reduce(0) { total, span in
            total + (scope.overlaps(start: span.start, end: span.end) ? span.count : 0)
        }
    }
}

/// Equal when every line, span and adjustment is the same, so an unchanged map is not drawn again.
public struct RecallMapWorkspace: Equatable, Sendable {
    public let tripRevisionID: UUID
    public let analysisID: UUID?
    public let map: RecallMapSnapshot
    public var reviewedRoadModes: [UUID: Set<RoadMode>] = [:]
    public var flightPhotoForecasts: [FlightPhotoForecastRevision] = []
    /// Photos the drawn roads stand on the way travelled instead of where they were recorded, by photo
    /// (`RecallPhotoDisplayPosition`). Read once with the map; an inference, never a stored position.
    public var photoPositionAdjustments: [UUID: RoadPositionAdjustment] = [:]
}
