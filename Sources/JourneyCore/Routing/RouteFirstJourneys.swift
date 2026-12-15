import Foundation

/// One stretch of travel from a start to a destination, navigated as a whole whatever fragments
/// today's analysis cut it into.
public struct RouteFirstJourney: Identifiable, Equatable, Sendable {
    public enum AnchorKind: String, Codable, Sendable {
        /// Leaving or reaching a verified stay.
        case stay
        /// The first or last position of the trip.
        case tripEdge
        /// The last position before, or the first after, a gap or a jump that is not bridged.
        case gapEdge
        /// Where a sustained walk meets vehicle travel.
        case modeChange
    }
    public struct Anchor: Equatable, Sendable {
        public let observation: TrackObservation
        public let kind: AnchorKind
    }
    public let id: Int
    public let start: Anchor
    public let end: Anchor
    /// Every position from start to end in time order, weak ones included; the first and last are the anchors.
    public let points: [TrackObservation]
    public internal(set) var weak: [UUID: RouteFirstWeakPosition.Rule]
    /// Positions the owner set or trusts: the route passes through them.
    public let hardViaIDs: Set<UUID>
    public let mode: RouteFirstMode
    /// The owner chose the mode for this stretch; otherwise it follows from the speeds.
    public let modeIsOwners: Bool
    /// The other mode the speeds allow, tried when the first finds no way at all (a slow drive where
    /// nobody may walk, a brisk walk where nobody may drive). Never set against the owner's mode.
    public var alternateMode: RouteFirstMode? = nil
    /// The speeds do not settle the mode (a slow stretch beside a ride is a queue or a walk): both are
    /// navigated and `RouteFirstMatcher.preferred` lets the photos choose between the ways it finds.
    public var comparesModes = false
    /// Positions of the journey that one device alone recorded there and then, on a planned ride (never a
    /// walk or a stretch that compares modes, `isPlannedRide`): no other
    /// device's photo and no recorded track within `RouteFirstParameters.witnessMeters` and
    /// `witnessSeconds`, and the travel either side of it, outside its burst, at vehicle speed
    /// (`RouteFirstJourneys.lonePositions`). Only such a position may be found to be a wrong reading by
    /// the matcher (`RouteFirstWeakPosition.Rule.unreachable`).
    public var lonePositions: Set<UUID> = []
    /// The photos' scenes show the first mode (inside a vehicle, or out in the open): when both modes
    /// are navigated, the other wins only by more than side-of-road error, and one hurried step does
    /// not hand the stretch to it (`RouteFirstMatcher.preferred`).
    public var modeIsSeen = false
    /// The scenes of the photos taken from start to end, kept where the parameters order the modes by
    /// them and the speeds chose the mode: a part cut from this journey votes its own (`seen(parameters:)`).
    public var scenes: [RouteFirstScene] = []
    /// A walk too fast to have been walked all the way, navigated as a ride with walks at its ends
    /// (`AccessLegs.isTooFastForAWalk`). Like the owner's mode, its ride is judged by its time.
    public var walksToRoad = false
    /// The ride is judged by the time it takes, not by the straight line (`RouteFirstParameters.judgingByTime`):
    /// the owner chose the vehicle, or it is the ride of a walk too fast to be one.
    var judgesRideByTime: Bool { mode.transportMode == nil && mode != .walking && (modeIsOwners || walksToRoad) }

    public func travelled(by mode: RouteFirstMode) -> RouteFirstJourney {
        var journey = RouteFirstJourney(id: id, start: start, end: end, points: points, weak: weak, hardViaIDs: hardViaIDs, mode: mode,
            modeIsOwners: modeIsOwners, alternateMode: nil)
        // A journey planned as a walk, or one whose speeds leave the mode open, is not a ride in any of
        // its modes: none of its readings is set aside for want of a road (`lonePositions`).
        journey.lonePositions = isPlannedRide ? lonePositions : []
        return journey
    }

    /// Planned as a ride: not a walk, and not a stretch whose photos choose between walking and riding.
    var isPlannedRide: Bool { self.mode != .walking && !comparesModes }
    /// Planned as a walk from its own speeds (the owner chose no mode for it), at one end of a ride
    /// (`comparesModes`) or not: a drive is tried only where the walking route is confident and the
    /// photos compare the two, or stops short of an anchor. A stretch between two rides is planned as a
    /// drive and is not one.
    var isPlannedWalk: Bool { self.mode == .walking && !modeIsOwners }

    /// The journey with these positions set aside as well, for one more matching.
    func settingAside(_ ids: Set<UUID>, as rule: RouteFirstWeakPosition.Rule) -> RouteFirstJourney {
        var journey = self
        for id in ids { journey.weak[id] = rule }
        return journey
    }

    public var firmPoints: [TrackObservation] { points.filter { weak[$0.id] == nil } }

    /// The journey with `modeIsSeen` voted again from its own scenes. The order of the modes stays as
    /// planned for the whole journey: both are navigated where it compares them, and the positions choose.
    public func seen(parameters: RouteFirstParameters) -> RouteFirstJourney {
        var journey = self
        journey.modeIsSeen = RouteFirstJourneys.sceneVote(scenes, from: start.observation.timestamp, to: end.observation.timestamp,
            parameters: parameters).map { $0.mode == mode } ?? false
        return journey
    }

    /// The part of the journey from one of its firm positions to a later one, as a journey of its own.
    /// Its scenes are its own; it is not seen until they are voted (`seen(parameters:)`).
    public func between(_ first: UUID, _ last: UUID, id: Int) -> RouteFirstJourney? {
        guard let from = points.firstIndex(where: { $0.id == first }), let to = points.firstIndex(where: { $0.id == last }), from < to,
              weak[first] == nil, weak[last] == nil else { return nil }
        let inside = Array(points[from...to])
        var part = RouteFirstJourney(id: id, start: .init(observation: points[from], kind: from == 0 ? start.kind : .gapEdge),
            end: .init(observation: points[to], kind: to == points.count - 1 ? end.kind : .gapEdge), points: inside,
            weak: weak.filter { rule in inside.contains { $0.id == rule.key } },
            hardViaIDs: hardViaIDs.intersection(inside.dropFirst().dropLast().map(\.id)), mode: mode, modeIsOwners: modeIsOwners,
            alternateMode: alternateMode, comparesModes: comparesModes,
            scenes: Array(RouteFirstJourneys.scenes(scenes, from: points[from].timestamp, to: points[to].timestamp)))
        part.lonePositions = lonePositions.intersection(inside.map(\.id))
        return part
    }

    /// The journey cut at its longest gap between firm positions, when that gap is longer than
    /// `seconds`: the stretch before, the gap alone, and the stretch after, numbered from `firstID`.
    /// For a journey no route was found for: a smaller stretch may still have one, and the rest
    /// falls back on its own. Nil when there is no such gap or nothing would be left either side.
    public func splitAtLongestGap(longerThan seconds: TimeInterval, nearbyMeters: Double, firstID: Int) -> [RouteFirstJourney]? {
        let firm = firmPoints
        guard firm.count >= 3 else { return nil }
        var longest = (index: 0, seconds: 0.0)
        for index in 0..<(firm.count - 1) {
            let gap = firm[index + 1].timestamp.timeIntervalSince(firm[index].timestamp)
            if gap > longest.seconds { longest = (index, gap) }
        }
        guard longest.seconds > seconds else { return nil }
        return split(firm: firm, from: longest.index, to: longest.index + 1, nearbyMeters: nearbyMeters, firstID: firstID)
    }

    /// The journey cut around one stretch between two of its firm positions: the part before, that
    /// stretch alone, and the part after. For a journey whose route fails on that stretch only.
    /// Like `between`, each part keeps its own scenes and is not seen until they are voted.
    public func split(around first: UUID, _ last: UUID, nearbyMeters: Double, firstID: Int) -> [RouteFirstJourney]? {
        let firm = firmPoints
        guard let from = firm.firstIndex(where: { $0.id == first }), let to = firm.firstIndex(where: { $0.id == last }), from < to else { return nil }
        return split(firm: firm, from: from, to: to, nearbyMeters: nearbyMeters, firstID: firstID)
    }

    private func split(firm: [TrackObservation], from: Int, to: Int, nearbyMeters: Double, firstID: Int) -> [RouteFirstJourney]? {
        var parts: [RouteFirstJourney] = []
        for range in [0...from, from...to, to...(firm.count - 1)] where range.count >= 2 {
            let first = firm[range.lowerBound], last = firm[range.upperBound]
            guard firm[range].contains(where: { GeoMath.distance(first.coordinate, $0.coordinate) > nearbyMeters }) else { continue }
            let inside = points.filter { $0.timestamp >= first.timestamp && $0.timestamp <= last.timestamp
                && (weak[$0.id] == nil ? firm[range].contains($0) : $0.timestamp > first.timestamp && $0.timestamp < last.timestamp) }
            var part = RouteFirstJourney(id: firstID + parts.count,
                start: .init(observation: first, kind: range.lowerBound == 0 ? start.kind : .gapEdge),
                end: .init(observation: last, kind: range.upperBound == firm.count - 1 ? end.kind : .gapEdge), points: inside,
                weak: weak.filter { rule in inside.contains { $0.id == rule.key } }, hardViaIDs: hardViaIDs.intersection(inside.dropFirst().dropLast().map(\.id)),
                mode: mode, modeIsOwners: modeIsOwners, alternateMode: alternateMode, comparesModes: comparesModes,
                scenes: Array(RouteFirstJourneys.scenes(scenes, from: first.timestamp, to: last.timestamp)))
            part.lonePositions = lonePositions.intersection(inside.map(\.id))
            parts.append(part)
        }
        return parts.count >= 2 || (parts.count == 1 && parts[0].points.count < points.count) ? parts : nil
    }
    public var elapsedSeconds: TimeInterval { end.observation.timestamp.timeIntervalSince(start.observation.timestamp) }
}

/// One photo's scene as the local model read it (`PhotoScene`), kept only where it bears on the mode:
/// the inside of a car, bus or taxi, or the open air. Evidence that orders the two modes the speeds
/// leave open, never a mode on its own: the stored readings, compared against GPS speed, show that
/// only these two settings tell a ride from a walk (a train or cabin seat is read as
/// often on a platform or at a gate as on the move).
public struct RouteFirstScene: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case insideVehicle, outdoors
        /// The mode the scene shows.
        var mode: RouteFirstMode { self == .insideVehicle ? .driving : .walking }
    }
    public let time: Date
    public let kind: Kind
    public init(time: Date, kind: Kind) { self.time = time; self.kind = kind }
    public init?(time: Date, setting: String) {
        switch setting {
        case "vehicle": self.init(time: time, kind: .insideVehicle)
        case "street", "nature", "water": self.init(time: time, kind: .outdoors)
        default: return nil
        }
    }
}

/// The owner's mode for a span of time (from an accepted hop review).
public struct RouteFirstModeHint: Equatable, Sendable {
    public let interval: DateInterval
    public let mode: TravelMode
    public init(interval: DateInterval, mode: TravelMode) { self.interval = interval; self.mode = mode }
}

public struct RouteFirstPlan: Equatable, Sendable {
    public enum StayRejection: String, Codable, Sendable {
        /// Too little time passes between its firm positions once weak ones are left out.
        case noFirmSpan
        /// Leaving it would need an impossible speed.
        case impossibleExit
        /// It is left faster than the traveller was going either side: the fix was kept on the move.
        case cruiseThrough
    }
    public struct Stay: Equatable, Sendable {
        public let visitIDs: [UUID]
        public let arrival: TrackObservation
        public let departure: TrackObservation
    }
    public let journeys: [RouteFirstJourney]
    public let weak: [RouteFirstWeakPosition]
    public let stays: [Stay]
    public let rejectedStays: [UUID: StayRejection]
    /// Stretches with nothing to navigate: every position within `nearbyMeters`.
    public let stationaryStretches: Int
    /// Steps faster than anything on the ground, or gaps too long to bridge: no journey crosses them.
    public let uncrossedSteps: Int
}

/// Pure: takes today's analysis as input and leaves it unchanged.
public enum RouteFirstJourneys {
    static func ordered(_ observations: [TrackObservation]) -> [TrackObservation] {
        observations.filter { $0.origin != .timelineDerived }.sorted(by: TripAnalyzer.inChainOrder)
    }
    /// Fewer journeys than this are worked out on the calling thread alone.
    static let minimumParallelPieces = 8

    /// - Parameters:
    ///   - visits: today's stays; each is verified here before it may anchor a journey.
    ///   - ownerPositions: positions the owner set or trusts (never weak; hard via points).
    ///   - conveyance: positions whose photo was read as taken inside a car, bus or taxi
    ///     (`RouteFirstScene.Kind.insideVehicle`). Supporting evidence for rejecting a stay, never a reason alone.
    ///   - scenes: the photos' scenes in time order, with or without a position of their own. They
    ///     order the two modes of a stretch whose speeds allow both, never against the owner's mode.
    ///   - devices: the device that recorded each photo position, by position (its camera model). A
    ///     position without one is never taken for a lone one (`lonePositions`).
    public static func plan(observations: [TrackObservation], visits: [VisitCandidate], ownerPositions: Set<UUID> = [],
                            conveyance: Set<UUID> = [], scenes: [RouteFirstScene] = [], modeHints: [RouteFirstModeHint] = [], devices: [UUID: String] = [:],
                            parameters: RouteFirstParameters = .init(), workers: Int = RoutingTuning.workers) -> RouteFirstPlan {
        let all = ordered(observations)
        let weak = RouteFirstWeakPositions.flags(all, exempt: ownerPositions, parameters: parameters)
        let rules = Dictionary(weak.map { ($0.observationID, $0.rule) }, uniquingKeysWith: { first, _ in first })
        let firm = all.filter { rules[$0.id] == nil }
        let lone = parameters.setsAsideUnreachableFixes
            ? lonePositions(all, firm: firm, devices: devices, exempt: ownerPositions, parameters: parameters) : []
        let position = Dictionary(firm.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        func meters(_ a: TrackObservation, _ b: TrackObservation) -> Double { GeoMath.distance(a.coordinate, b.coordinate) }
        func seconds(_ a: TrackObservation, _ b: TrackObservation) -> Double { b.timestamp.timeIntervalSince(a.timestamp) }
        func speed(_ a: TrackObservation, _ b: TrackObservation) -> Double? {
            let time = seconds(a, b)
            guard time > 0, time <= parameters.contextSeconds else { return nil }
            return meters(a, b) / time
        }

        // 1. Verify stays.
        var rejected: [UUID: RouteFirstPlan.StayRejection] = [:]
        var kept: [(first: Int, last: Int, visit: UUID)] = []
        for visit in visits.sorted(by: { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }) {
            let members = visit.pointIDs.compactMap { position[$0] }.sorted()
            guard let first = members.first, let last = members.last, last > first,
                  seconds(firm[first], firm[last]) >= parameters.minimumStaySeconds else { rejected[visit.id] = .noFirmSpan; continue }
            let next = last + 1 < firm.count ? firm[last + 1] : nil
            let previous = first > 0 ? firm[first - 1] : nil
            if parameters.rejectsImpossibleExit, let next {
                let exit = meters(firm[last], next), time = seconds(firm[last], next)
                if time <= parameters.contextSeconds, exit >= parameters.heldExitMeters,
                   exit > parameters.impossibleMetersPerSecond * max(time, 1) { rejected[visit.id] = .impossibleExit; continue }
            }
            if parameters.rejectsCruiseThrough, let next, seconds(firm[last], next) <= parameters.contextSeconds {
                // The step out, against the travel on the same road: the step into the stay and the step
                // after the one out. At cruise speed on both sides and left much faster than either, the
                // fix was kept on the move. One side alone says nothing: a car does pull away from a stop.
                let exit = meters(firm[last], next), leaving = exit / max(seconds(firm[last], next), 1)
                let approach = previous.flatMap { speed($0, firm[first]) } ?? 0
                let after = (last + 2 < firm.count ? speed(next, firm[last + 2]) : nil) ?? 0
                let cruising = min(approach, after) >= parameters.movingMetersPerSecond
                let inside = parameters.usesConveyanceScenes && members.allSatisfy { conveyance.contains(firm[$0].id) }
                let fraction = inside ? parameters.cruiseFractionInConveyance : parameters.cruiseFraction
                if exit >= parameters.heldExitMeters, leaving > RouteFirstMode.driving.ceilingMetersPerSecond
                    || (cruising && leaving > fraction * max(approach, after)) {
                    rejected[visit.id] = .cruiseThrough; continue
                }
            }
            kept.append((first, last, visit.id))
        }
        // Stays of different cameras at one time are one stop.
        var stays: [(first: Int, last: Int, visits: [UUID])] = []
        for stay in kept.sorted(by: { ($0.first, $0.last) < ($1.first, $1.last) }) {
            if let current = stays.last, stay.first <= current.last {
                stays[stays.count - 1] = (current.first, max(current.last, stay.last), current.visits + [stay.visit])
            } else { stays.append((stay.first, stay.last, [stay.visit])) }
        }

        // 2. Stretches between consecutive stays, by index into `firm`.
        var stretches: [(range: ClosedRange<Int>, startKind: RouteFirstJourney.AnchorKind, endKind: RouteFirstJourney.AnchorKind)] = []
        if !firm.isEmpty {
            var cursor = 0
            var startKind = RouteFirstJourney.AnchorKind.tripEdge
            for stay in stays {
                if stay.first > cursor { stretches.append((cursor...stay.first, startKind, .stay)) }
                cursor = stay.last; startKind = .stay
            }
            if firm.count - 1 > cursor { stretches.append((cursor...(firm.count - 1), startKind, .tripEdge)) }
        }

        // 3. Cut each stretch at jumps and gaps no journey crosses, then where the mode changes.
        typealias Piece = (range: ClosedRange<Int>, startKind: RouteFirstJourney.AnchorKind, endKind: RouteFirstJourney.AnchorKind)
        var pieces: [Piece] = []
        var uncrossed = 0
        for stretch in stretches {
            var from = stretch.range.lowerBound, kind = stretch.startKind
            for index in stretch.range.lowerBound..<stretch.range.upperBound {
                let a = firm[index], b = firm[index + 1]
                let time = seconds(a, b), distance = meters(a, b)
                let jump = distance >= RecallConnectorBuilder.jumpMeters && distance > parameters.impossibleMetersPerSecond * max(time, 0)
                let tooLong = time > parameters.maximumGapSeconds
                let bridged = time <= parameters.bridgeSeconds
                    || (parameters.bridgesMovingGaps && distance >= parameters.movingMetersPerSecond * time)
                guard jump || tooLong || !bridged else { continue }
                if index > from { pieces.append((from...index, kind, .gapEdge)) }
                if jump || tooLong { uncrossed += 1 } else { pieces.append((index...(index + 1), .gapEdge, .gapEdge)) }
                from = index + 1; kind = .gapEdge
            }
            if stretch.range.upperBound > from { pieces.append((from...stretch.range.upperBound, kind, stretch.endKind)) }
        }
        if parameters.splitsAtModeChange {
            pieces = pieces.flatMap { piece -> [Piece] in
                let cuts = modeChanges(Array(firm[piece.range]), parameters: parameters).map { $0 + piece.range.lowerBound }
                var result: [Piece] = [], from = piece.range.lowerBound, kind = piece.startKind
                for cut in cuts where cut > from && cut < piece.range.upperBound {
                    result.append((from...cut, kind, .modeChange)); from = cut; kind = .modeChange
                }
                result.append((from...piece.range.upperBound, kind, piece.endKind))
                return result
            }
        }

        // 4. Journeys. The pieces that hold a journey, with the weak positions inside each, are found here
        // in order; each one's mode and points are then worked out side by side (they read nothing of one
        // another), and the journeys are numbered and counted here in the pieces' order.
        var stationary = 0
        var weakCursor = 0
        let weakPoints = all.filter { rules[$0.id] != nil }
        var candidates: [(piece: Piece, members: [TrackObservation], inside: [TrackObservation])] = []
        for piece in pieces {
            let members = Array(firm[piece.range])
            guard let first = members.first, let last = members.last, members.count >= 2 else { continue }
            guard members.contains(where: { meters(first, $0) > parameters.nearbyMeters }) else { stationary += 1; continue }
            while weakCursor < weakPoints.count, weakPoints[weakCursor].timestamp < first.timestamp { weakCursor += 1 }
            var inside: [TrackObservation] = [], scan = weakCursor
            while scan < weakPoints.count, weakPoints[scan].timestamp <= last.timestamp { inside.append(weakPoints[scan]); scan += 1 }
            candidates.append((piece, members, inside))
        }
        /// A piece's journey but for its number, or nil for a flight (no network is navigated).
        typealias Drafted = (piece: Piece, members: [TrackObservation], points: [TrackObservation], mode: RouteFirstMode, modeIsOwners: Bool,
                             alternate: RouteFirstMode?, compares: Bool, seenFirst: Bool, seenScenes: [RouteFirstScene])
        let drafts = ParallelWork.mapInOrder(candidates, width: candidates.count < Self.minimumParallelPieces ? 1 : workers) { candidate -> Drafted? in
            let piece = candidate.piece, members = candidate.members
            let first = members[0], last = members[members.count - 1]
            let points = ordered(members + candidate.inside.filter { $0.timestamp > first.timestamp && $0.timestamp < last.timestamp })
            let span = DateInterval(start: first.timestamp, end: last.timestamp)
            let owners = Set(modeHints.filter { hint in
                (hint.interval.intersection(with: span)?.duration ?? -1) >= 0.5 * span.duration && hint.mode != .unknown
            }.map(\.mode))
            var mode: RouteFirstMode?
            var modeIsOwners = false
            if owners.count == 1, let chosen = owners.first {
                modeIsOwners = true
                mode = switch chosen {
                case .walking: .walking
                case .cycling: .cycling
                case .road: .driving
                case .rail: .rail
                case .ferry: .ferry
                case .flight, .unknown: nil
                }
                // A flight is not navigated over any network.
                if mode == nil { return nil }
            }
            var alternate: RouteFirstMode?
            var compares = false, seenFirst = false, seenScenes: [RouteFirstScene] = []
            if mode == nil {
                let net = meters(first, last) / max(seconds(first, last), 1)
                let driven = net > parameters.walkingNetMetersPerSecond || vehicleTravel(members, parameters: parameters).isVehicle
                mode = driven ? .driving : .walking
                // On foot is possible only when the whole stretch fits the walking envelope.
                alternate = driven ? (net <= parameters.walkingNetMetersPerSecond ? .walking : nil) : .driving
                // A slow stretch cut from a ride is a queue as easily as a walk. Between two rides the
                // vehicle went on with the traveller unless the photos say otherwise; at one end of a
                // ride a walk is as likely, and the photos choose when both ways are found. A walk there
                // whose footpaths do not join is not driven for that alone: it falls back on its photo
                // order (`isPlannedWalk`, `RouteFirstParameters.keepsFailedWalks`).
                if !driven, piece.startKind == .modeChange || piece.endKind == .modeChange {
                    compares = true
                    if piece.startKind == .modeChange, piece.endKind == .modeChange { mode = .driving; alternate = .walking }
                }
                // Where the speeds allow both: a first mode the photos' scenes agree with is held (`modeIsSeen`:
                // the other wins only beyond side-of-road error, and one hurried step does not hand the
                // stretch to it). A walk the speeds put second but the photos show in the open air goes
                // first, both are navigated and the positions choose as they do without scenes. A vehicle
                // seen from inside never turns a slow stretch into a drive: it adds short drives where
                // nothing says one was made (a car seat at the end of a ride).
                if parameters.ordersModesByScenes, let planned = mode {
                    seenScenes = Array(Self.scenes(scenes, from: span.start, to: span.end))
                    if let seen = sceneVote(seenScenes, from: span.start, to: span.end, parameters: parameters) {
                        if planned == seen.mode { seenFirst = true }
                        else if seen == .outdoors, alternate == .walking { alternate = planned; mode = .walking; compares = true }
                    }
                }
            }
            guard let mode else { return nil }
            return (piece, members, points, mode, modeIsOwners, alternate, compares, seenFirst, seenScenes)
        }
        var journeys: [RouteFirstJourney] = []
        for draft in drafts {
            guard let draft else { uncrossed += 1; continue }
            let members = draft.members, points = draft.points
            var journey = RouteFirstJourney(id: journeys.count, start: .init(observation: members[0], kind: draft.piece.startKind),
                end: .init(observation: members[members.count - 1], kind: draft.piece.endKind), points: points,
                weak: Dictionary(uniqueKeysWithValues: points.compactMap { point in rules[point.id].map { (point.id, $0) } }),
                hardViaIDs: Set(members.dropFirst().dropLast().filter {
                    ownerPositions.contains($0.id) || $0.origin == .humanPhotoPlace
                }.map(\.id)), mode: draft.mode, modeIsOwners: draft.modeIsOwners, alternateMode: draft.alternate, comparesModes: draft.compares,
                modeIsSeen: draft.seenFirst, scenes: draft.seenScenes)
            if journey.isPlannedRide { journey.lonePositions = lone.intersection(members.dropFirst().dropLast().map(\.id)) }
            journeys.append(journey)
        }
        return RouteFirstPlan(journeys: journeys, weak: weak, stays: stays.map {
            .init(visitIDs: $0.visits, arrival: firm[$0.first], departure: firm[$0.last])
        }, rejectedStays: rejected, stationaryStretches: stationary, uncrossedSteps: uncrossed)
    }

    /// Firm photo positions one device alone recorded there and then, in the middle of a ride:
    /// - its device is known, and every other position within `witnessMeters` and `witnessSeconds` of it
    ///   (its burst) is that device's photo: no second camera and no recorded track says the traveller was
    ///   there;
    /// - outside the burst, the firm positions either side of it were reached and left at vehicle speed
    ///   (`movingMetersPerSecond`): the step into the one before it and the step out of the one after it.
    /// Two people's phones that agree, a walk, and a stop all keep their positions. Owners' positions never count.
    static func lonePositions(_ all: [TrackObservation], firm: [TrackObservation], devices: [UUID: String], exempt: Set<UUID>,
                              parameters: RouteFirstParameters) -> Set<UUID> {
        guard !devices.isEmpty, firm.count >= 4 else { return [] }
        func near(_ a: TrackObservation, _ b: TrackObservation) -> Bool {
            abs(a.timestamp.timeIntervalSince(b.timestamp)) <= parameters.witnessSeconds
                && GeoMath.distance(a.coordinate, b.coordinate) <= parameters.witnessMeters
        }
        func moving(_ a: TrackObservation, _ b: TrackObservation) -> Bool {
            let time = b.timestamp.timeIntervalSince(a.timestamp)
            return time > 0 && time <= parameters.contextSeconds && GeoMath.distance(a.coordinate, b.coordinate) >= parameters.movingMetersPerSecond * time
        }
        var lone = Set<UUID>(), low = 0
        for (index, point) in firm.enumerated() {
            guard point.origin == .photoGPS, !exempt.contains(point.id), let device = devices[point.id], !device.isEmpty else { continue }
            while low < all.count, all[low].timestamp < point.timestamp.addingTimeInterval(-parameters.witnessSeconds) { low += 1 }
            var burst = Set<UUID>(), witnessed = false, scan = low
            while scan < all.count, all[scan].timestamp <= point.timestamp.addingTimeInterval(parameters.witnessSeconds) {
                let other = all[scan]; scan += 1
                guard other.id != point.id, near(point, other) else { continue }
                if other.origin == .photoGPS, devices[other.id] == device { burst.insert(other.id) } else { witnessed = true; break }
            }
            guard !witnessed else { continue }
            var before = index - 1, after = index + 1
            while before >= 0, burst.contains(firm[before].id) { before -= 1 }
            while after < firm.count, burst.contains(firm[after].id) { after += 1 }
            guard before >= 1, after + 1 < firm.count, moving(firm[before - 1], firm[before]), moving(firm[after], firm[after + 1]) else { continue }
            lone.insert(point.id)
        }
        return lone
    }

    /// The scenes (in time order) of the photos taken from `start` to `end`.
    static func scenes(_ scenes: [RouteFirstScene], from start: Date, to end: Date) -> ArraySlice<RouteFirstScene> {
        var low = 0, high = scenes.count
        while low < high { let middle = (low + high) / 2; if scenes[middle].time < start { low = middle + 1 } else { high = middle } }
        var upper = low
        while upper < scenes.count, scenes[upper].time <= end { upper += 1 }
        return scenes[low..<upper]
    }

    /// What the scenes of the photos taken from `start` to `end` say: inside a vehicle, outdoors
    /// (`sceneOutdoorsPerVehicle`, `sceneOutdoorsMinimum`), or nil when they say neither.
    static func sceneVote(_ scenes: [RouteFirstScene], from start: Date, to end: Date,
                          parameters: RouteFirstParameters = .init()) -> RouteFirstScene.Kind? {
        var vehicle = 0, outdoors = 0
        for scene in Self.scenes(scenes, from: start, to: end) {
            if scene.kind == .insideVehicle { vehicle += 1 } else { outdoors += 1 }
        }
        if vehicle > 0 { return outdoors <= parameters.sceneOutdoorsPerVehicle * vehicle ? .insideVehicle : nil }
        return outdoors >= parameters.sceneOutdoorsMinimum ? .outdoors : nil
    }

    /// Indexes (into `points`) where a sustained walk meets vehicle travel. A short slow stretch inside
    /// vehicle travel (a junction, a queue) is not a walk, and one fast step in a walk is not a ride.
    static func modeChanges(_ points: [TrackObservation], parameters: RouteFirstParameters) -> [Int] {
        vehicleTravel(points, parameters: parameters).cuts
    }

    /// The walk each firm position lies in, by a number shared by the positions of one walk. Each
    /// source's firm positions in time order, cut where two are more than `contextSeconds` apart, are
    /// read as `vehicleTravel` reads a journey's: a fast run too short or too brief to be a ride is part
    /// of the walk around it. A slow run is a walk when it was also covered at a walk's net pace
    /// (`walkingNetMetersPerSecond`). Positions of a ride and weak positions are not in any, nor are
    /// those of a slow run between two rides that holds no stay: `plan` drives such a stretch as a
    /// queue (a `modeChange` at both ends), and only a stay inside it cuts it into walks. A hop all of
    /// whose positions share one walk was walked, however fast one step between two coarse fixes looks.
    /// - Parameters:
    ///   - stays: positions of the trip's stays.
    ///   - exempt: positions the owner set or trusts, never weak (as `plan`'s `ownerPositions`).
    public static func walkedSteps(_ observations: [TrackObservation], stays: Set<UUID> = [], exempt: Set<UUID> = [],
                                   parameters: RouteFirstParameters = .init()) -> [UUID: Int] {
        let all = ordered(observations)
        let weak = Set(RouteFirstWeakPositions.flags(all, exempt: exempt, parameters: parameters).map(\.observationID))
        var walks: [UUID: Int] = [:], next = 0
        for (_, points) in Dictionary(grouping: all.filter { !weak.contains($0.id) }, by: \.sourceID).sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            var segments: [[TrackObservation]] = [[]]
            for point in points {
                if let last = segments[segments.count - 1].last, point.timestamp.timeIntervalSince(last.timestamp) > parameters.contextSeconds {
                    segments.append([])
                }
                segments[segments.count - 1].append(point)
            }
            for segment in segments where segment.count >= 2 {
                let runs = travelRuns(segment, parameters: parameters).runs
                for (index, run) in runs.enumerated() where !run.fast {
                    let betweenRides = index > 0 && runs[index - 1].fast && index + 1 < runs.count && runs[index + 1].fast
                    let inside = segment[run.steps.lowerBound...run.steps.upperBound]
                    if betweenRides, !inside.contains(where: { stays.contains($0.id) }) { continue }
                    let first = segment[run.steps.lowerBound], last = segment[run.steps.upperBound]
                    let time = last.timestamp.timeIntervalSince(first.timestamp)
                    guard GeoMath.distance(first.coordinate, last.coordinate) <= parameters.walkingNetMetersPerSecond * max(time, 1) else { continue }
                    for point in inside { walks[point.id] = next }
                    next += 1
                }
            }
        }
        return walks
    }

    /// Whether the positions hold sustained vehicle travel, and where it meets a sustained walk.
    static func vehicleTravel(_ points: [TrackObservation], parameters: RouteFirstParameters) -> (isVehicle: Bool, cuts: [Int]) {
        let travel = travelRuns(points, parameters: parameters)
        return (travel.isVehicle, zip(travel.runs, travel.runs.dropFirst()).map { $1.steps.lowerBound })
    }

    /// The steps between the positions (step `i` from position `i` to `i + 1`) in runs of vehicle travel
    /// (`fast`) and of walking, once a fast run too short to be a ride is taken into the walk around it
    /// and a slow run too short to be a walk into the ride around it. Without sustained vehicle travel
    /// every step is one walking run.
    static func travelRuns(_ points: [TrackObservation], parameters: RouteFirstParameters) -> (isVehicle: Bool, runs: [(fast: Bool, steps: Range<Int>)]) {
        guard points.count >= 2 else { return (false, []) }
        let walking = [(fast: false, steps: 0..<(points.count - 1))]
        enum Regime { case slow, fast, neutral }
        var regimes: [Regime] = [], lengths: [Double] = [], times: [Double] = []
        for (a, b) in zip(points, points.dropFirst()) {
            let time = b.timestamp.timeIntervalSince(a.timestamp), distance = GeoMath.distance(a.coordinate, b.coordinate)
            lengths.append(distance); times.append(time)
            let speed = time > 0 ? distance / time : 0
            regimes.append(speed > parameters.walkingMetersPerSecond * 1.6 ? .fast : (speed <= parameters.walkingMetersPerSecond ? .slow : .neutral))
        }
        guard regimes.contains(.fast) else { return (false, walking) }
        // Neutral steps take the regime before them (or the first decided one after).
        var carried = regimes.first { $0 != .neutral } ?? .slow
        for index in regimes.indices {
            if regimes[index] == .neutral { regimes[index] = carried } else { carried = regimes[index] }
        }
        func runs() -> [(regime: Regime, steps: Range<Int>)] {
            var result: [(regime: Regime, steps: Range<Int>)] = []
            for index in regimes.indices {
                if let last = result.last, last.regime == regimes[index] { result[result.count - 1].steps = last.steps.lowerBound..<(index + 1) }
                else { result.append((regimes[index], index..<(index + 1))) }
            }
            return result
        }
        // A fast run too short to be a ride is part of the walk around it: too short in length, or over
        // too soon for its length to say more than the fixes' jitter does.
        for run in runs() where run.regime == .fast {
            let length = lengths[run.steps].reduce(0, +), time = times[run.steps].reduce(0, +)
            let ride = length >= parameters.modeChangeRideMeters && (time >= parameters.modeChangeRideSeconds
                || length - parameters.walkingMetersPerSecond * time >= parameters.modeChangeRideMeters)
            if !ride { for step in run.steps { regimes[step] = .slow } }
        }
        guard regimes.contains(.fast) else { return (false, walking) }
        // A slow run too short to be a walk is part of the ride around it.
        for run in runs() where run.regime == .slow {
            let walked = lengths[run.steps].reduce(0, +), time = times[run.steps].reduce(0, +)
            if walked < parameters.modeChangeMeters || time < parameters.modeChangeSeconds { for step in run.steps { regimes[step] = .fast } }
        }
        return (true, runs().map { (fast: $0.regime == .fast, steps: $0.steps) })
    }
}
