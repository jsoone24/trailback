import Foundation

/// How a journey is travelled, each with its own speed envelope. Rail and ferry are searched over the
/// rail or ferry ways only (`TransportNetworkRouter.topology`), never over roads.
public enum RouteFirstMode: String, Codable, CaseIterable, Sendable {
    case walking, cycling, driving, rail, ferry

    /// The fastest the mode is taken to travel, in metres a second: a bound for the time check.
    public var ceilingMetersPerSecond: Double {
        switch self {
        case .walking: RoadRouter.maximumWalkingMetersPerSecond
        case .cycling: RoadRouter.maximumCyclingMetersPerSecond
        case .driving: RoadRouter.maximumDrivingMetersPerSecond
        case .rail: TransportNetworkRouter.maximumMetersPerSecond(.rail)
        case .ferry: TransportNetworkRouter.maximumMetersPerSecond(.ferry)
        }
    }
    /// The access profile the graph is searched with. Rail and ferry use the adapter's edges.
    var roadMode: RoadMode {
        switch self {
        case .walking: .walking
        case .cycling: .cycling
        case .driving, .rail, .ferry: .driving
        }
    }
    /// Rail and ferry ways carry no road class: every edge is timed at the mode's ceiling.
    var speedOverride: Double? { self == .rail || self == .ferry ? ceilingMetersPerSecond : nil }
    var transportMode: TravelMode? { self == .rail ? .rail : (self == .ferry ? .ferry : nil) }
}

/// Every threshold of the route-first matcher. The defaults were chosen by replaying recorded
/// trips (`LibrarySession.replayRouteFirst`); each is one rule of the method,
/// and none is specific to a region.
public struct RouteFirstParameters: Codable, Equatable, Sendable {
    public init() {}

    // MARK: Weak positions

    /// A position repeated within `repeatMeters` of the one before, at most `repeatSeconds` later,
    /// while the steps before and after are at vehicle speed.
    public var flagsStaleRepeats = true
    /// A position behind the previous one along the direction of travel, at vehicle speed.
    public var flagsBackwardSteps = true
    /// A step slower than `dipFraction` of both neighbouring steps, which are at vehicle speed.
    public var flagsCrawlDips = false
    /// Positions held within `heldMeters` for `heldSeconds`, ended by a jump no vehicle makes.
    public var flagsHeldRuns = true
    /// Of a held run, flag only the positions stamped after the traveller must have left; off, every
    /// position after the run's first is flagged.
    public var heldRunsKeepTheStop = true
    /// A position left and returned to faster than anything can turn round.
    public var flagsPingPong = true
    /// A step counts as vehicle travel from this speed (30 km/h).
    public var movingMetersPerSecond = 30.0 / 3.6
    public var repeatMeters = 1.0
    public var repeatSeconds = 10.0
    public var backwardMeters = 30.0
    public var dipFraction = 0.4
    public var heldMeters = 25.0
    public var heldSeconds = 60.0
    /// The jump that ends a held run is at least this long, so a small snap at a real stop is not one.
    public var heldExitMeters = 300.0
    /// Faster than anything on the ground (the bound `RecallConnectorBuilder` keeps).
    public var impossibleMetersPerSecond = 70.0
    public var pingPongOutMeters = 50.0
    public var pingPongReturnMeters = 15.0
    /// Each way within this time: long enough for two position sources to alternate, too short for
    /// anything on the ground to go out, turn round and come back.
    public var pingPongSeconds = 15.0
    /// Out and back at this speed with no time to turn round is two position sources, not travel.
    public var pingPongMetersPerSecond = 10.0
    /// Steps farther apart in time than this say nothing about the speed around a position.
    public var contextSeconds = 600.0
    /// A recorded accuracy wider than this cannot steer a route (the analyzer's own bound).
    public var maximumAccuracyMeters = 200.0

    // MARK: Anchors and journeys

    /// What a stay must still show once weak positions are left out: this much time between its
    /// first and last firm position.
    public var minimumStaySeconds = 300.0
    /// Reject a stay whose exit would need an impossible speed over at least `heldExitMeters`.
    public var rejectsImpossibleExit = true
    /// Reject a stay whose last position is left faster than the traveller was going on the way in and
    /// straight after: the position was kept while the travel went on.
    public var rejectsCruiseThrough = true
    /// The step out of a rejected stay exceeds this multiple of the faster of the step into the stay
    /// and the step after the one out of it, both of them at vehicle speed.
    public var cruiseFraction = 1.5
    /// With every photo of the stay taken inside a conveyance, this lower multiple is enough.
    public var cruiseFractionInConveyance = 1.2
    /// Use the photos' scenes as the local model read them for the cruise-through test above. Off by
    /// default: on recorded trips it rejected no stay the speeds alone kept.
    public var usesConveyanceScenes = false
    /// Use the photos' scenes to hold or reorder the two modes of a stretch whose speeds allow both
    /// (`RouteFirstJourneys.sceneVote`). Off by default: it can turn slow drives into walks, and the
    /// map loses road slices with them (drawn as unconfirmed links instead).
    public var ordersModesByScenes = false
    /// Open-air scenes one inside-a-vehicle scene still outweighs in a stretch (a ride is photographed
    /// out of its window as well).
    public var sceneOutdoorsPerVehicle = 4
    /// Open-air scenes, with none inside a vehicle, that say a stretch was walked.
    public var sceneOutdoorsMinimum = 2
    /// A seen mode is held against the other only over at least this many firm positions: two photos
    /// alone too far apart for it are the speeds speaking, whatever the scenes show.
    public var seenModeMinimumFirmPositions = 3
    /// A gap this long between firm positions is bridged inside one journey without question.
    public var bridgeSeconds = 600.0
    /// A longer gap is still bridged when the traveller kept moving across it at vehicle speed.
    public var bridgesMovingGaps = true
    /// A gap longer than this ends the journey before it and is not navigated at all.
    public var maximumGapSeconds = 6.0 * 3600
    /// Cut a journey where a sustained walk meets vehicle travel, so each part is navigated in its mode.
    public var splitsAtModeChange = true
    public var modeChangeSeconds = 180.0
    public var modeChangeMeters = 150.0
    /// Consecutive fast steps shorter than this are noise in a walk, not a ride.
    public var modeChangeRideMeters = 500.0
    /// Nor are fast steps over in less than this, unless they outrun a walk of the same time by
    /// `modeChangeRideMeters`: coarse fixes jump a few hundred metres inside a walk within a minute,
    /// while a ride of two minutes or more covers that much on its own.
    public var modeChangeRideSeconds = 120.0
    /// A journey planned as a walk from its own speeds keeps a walking match that finds no joined
    /// footpaths: the stretch falls back on the photo order instead of a confident drive. The other mode
    /// still wins when the walking route is confident and the photos compare the two, or when it stops
    /// short of an anchor (`RouteFirstMatcher.preferred`).
    public var keepsFailedWalks = true
    /// Positions all within this distance are one place: nothing to navigate.
    public var nearbyMeters = 100.0
    /// A step at or under this speed is on foot; one over 1.6 times it is a vehicle's.
    public var walkingMetersPerSecond = 2.5
    /// A whole stretch covered faster than this, start to end in a straight line, was not walked.
    public var walkingNetMetersPerSecond = 2.0
    /// Where a slow stretch meets a ride the speeds do not say whether it was walked: both modes are
    /// navigated, and the other one wins only when its route lies this much nearer the photos on average.
    public var modeMarginMeters = 5.0

    // MARK: Navigation

    /// Candidate routes asked of the network for one journey (fastest, shortest, then alternatives
    /// that avoid the roads already offered).
    public var candidateCount = 3
    public var alternativePenalty = 1.6
    /// Snap radii tried in turn for an anchor or a position the owner set. The last is as far as a
    /// route may begin or end from where its anchor was recorded; the result reports the gap.
    public var anchorSnapRadii: [Double] = [100, 250]
    /// An anchor may be put on a connected road this much farther away than the nearest road of any kind.
    public var anchorExcessMeters = 150.0
    /// A photo can become a via point on a road this close to it.
    public var viaSnapMeters = 80.0
    /// Photos are looked up on the network this far out. One farther than `viaSnapMeters` from any road
    /// is off the network: that distance is not held against a route, and it becomes a via point only
    /// when the route misses it by ten times as much.
    public var offNetworkMeters = 250.0
    /// Metres of road a metre of snap distance is worth: how hard a route is held to the nearest road
    /// of each anchor and via point rather than a farther one that makes it shorter.
    public var snapWeight = 4.0
    /// Charged for turning straight back on the road just driven.
    public var reversalMeters = 300.0
    public var maximumVisitedStates = 400_000
    /// In-between photos given road choices of their own (evenly thinned beyond this).
    public var maximumAttachedPhotos = 160

    // MARK: Vote

    public var residualWeight = 1.0
    public var monotoneWeight = 2.0
    public var lateWeight = 2.0
    /// Weight of the route's shortest travel time against the recorded time.
    public var lengthWeight = 0.5
    /// Weight of the route's length against the line through the photos in order.
    public var distanceWeight = 0.5
    /// Side-of-road scale: a residual of this size counts one.
    public var residualScaleMeters = 30.0
    public var residualCapMeters = 300.0
    /// A photo may sit this far back along the route from the one before it and still be in order.
    public var monotoneToleranceMeters = 30.0
    /// A photo position may be this much older than its timestamp.
    public var lagSeconds = 10.0
    /// Driving may be this much faster than the road's profile speed before a leg counts as late. The
    /// profile already allows `DrivingTimingProfile.marginOverPostedSpeed` over the limit, so in all a
    /// leg may run at 1.5 times the posted or road-class speed. The other modes are timed at their ceiling as it is.
    public var speedTolerance = 1.5 / DrivingTimingProfile.marginOverPostedSpeed

    // MARK: Via points

    /// One firm photo farther than this from the best route is beyond side-of-road error.
    public var viaStrongMeters = 100.0
    /// Two or more firm photos farther than this agree that the route is elsewhere.
    public var viaAgreeMeters = 60.0
    public var maximumViaPoints = 8
    /// A via point may lengthen the route by this many times the distance it was missed by, plus
    /// `viaDetourSlackMeters`: out and back to a viewpoint, not round the next junction.
    public var viaDetourFactor = 8.0
    public var viaDetourSlackMeters = 300.0
    /// With another firm photo within `viaAgreeMeters` of the via point also off the route, the two
    /// agree on a place the traveller went: the detour may be this many times longer still.
    public var viaAgreeingDetourMultiple = 3.0
    /// A firm photo beside a road of its own, farther than `viaStrongMeters` from the route and not
    /// reached by a via point, says the traveller went where the route does not: no confident route.
    /// So does any firm photo farther than `maximumMissMeters` from it, with a road beside it or not.
    public var rejectsUnreachedPhotos = true
    public var maximumMissMeters = 1_000.0
    /// A ride's journey that has no confident route only because one device's lone position (or burst,
    /// `RouteFirstJourney.lonePositions`) cannot be reached: every road through it misses the recorded
    /// time while the road past it fits. That position is set aside (`RouteFirstWeakPosition.Rule.unreachable`),
    /// placed where its time falls, and the journey matched once more; the second route is kept only when
    /// it is confident. A walk is never matched this way: there a missing path, not the reading, is the likely fault.
    public var setsAsideUnreachableFixes = true
    /// Another device's photo or a recorded track this near in place and time confirms a position.
    public var witnessMeters = 60.0
    public var witnessSeconds = 120.0

    // MARK: Confidence and placement

    /// Firm photos farther than this from the chosen route are outliers.
    public var outlierMeters = 100.0
    public var maximumOutlierFraction = 0.25
    /// At least this share of the firm photos between the anchors must be placed on the route.
    public var minimumSupportFraction = 0.5
    /// A route no photo between its anchors lies on is taken on trust up to this length: as far as areas
    /// are fetched for a ground hop. A road trip's day can run several hundred kilometres between two
    /// photos; such a route is held to the time it took and to `unsupportedWrinkleRatio`, and is drawn as
    /// inferred. A train ride the photos show is drawn on its railway instead, over the road guess.
    public var maximumUnsupportedMeters = OpenStreetMapAreas.longestGroundHopMeters
    /// Such a route is refused at this multiple of the line between its ends (and `wrinkleExcessMeters`
    /// more): with no photo on it, nothing says the longer way round was taken.
    public var unsupportedWrinkleRatio = 1.5
    /// No stretch between two placed photos may be longer than the mode's ceiling covers in the time
    /// between them, with this much slack for a late timestamp and an early snap.
    public var rejectsImpossibleLegs = true
    public var legSlackSeconds = 20.0
    public var legSlackMeters = 0.0
    /// The wrinkle test of the whole route, applied to each stretch between two placed photos as well
    /// (not to one that begins or ends at a via point, which the detour bound has already limited).
    public var rejectsWrinkledLegs = true
    /// Never draw a wrinkle: a route this many times longer than the photo-order line, and at least
    /// `wrinkleExcessMeters` longer, is not confident.
    public var wrinkleRatio = RouteFirstParameters.confidentWrinkleRatio
    public var wrinkleExcessMeters = RouteFirstParameters.wrinkleExcess
    /// The one wrinkle test of a confident route: the matcher's default, and the bound the map holds a
    /// journey's slice to (with the whole `wrinkleExcess`, as for a stretch between two placed photos),
    /// so a road the matcher accepted is not withheld again by a stricter rule.
    public static let confidentWrinkleRatio = 2.0
    public static let wrinkleExcess = 300.0
    /// On a hop shorter than `wrinkleExcessMeters` the excess a wrinkle needs is the hop's own length,
    /// but never less than this: a 150 m road over a 25 m hop is a spike to a dead end and back, and a
    /// 380 m loop over a 150 m hop is a way round that nothing asked for. It holds for the whole route,
    /// for one only its ends stand behind and for a road matched for a movement alone, not for a stretch
    /// between two placed photos (`RouteFirstMatcher` `wrinkledLegs`) nor for a journey's slice the map
    /// draws, which is one such stretch. Tuned with `replay-route-first --compute`
    /// together with the pivot test below.
    public var wrinkleExcessFloorMeters = RouteFirstParameters.wrinkleExcessFloor
    public static let wrinkleExcessFloor = 50.0
    /// How much longer than `line` a road must be to be a wrinkle at its ratio.
    public static func wrinkleExcess(over line: Double, excess: Double = wrinkleExcess, floor: Double = wrinkleExcessFloor) -> Double {
        min(excess, max(floor, line))
    }
    func isWrinkle(_ road: Double, over line: Double, ratio: Double) -> Bool {
        road > ratio * line && road - line > Self.wrinkleExcess(over: line, excess: wrinkleExcessMeters, floor: wrinkleExcessFloorMeters)
    }
    /// A road that only its two ends stand behind (no placed photo between them farther than
    /// `pivotClearMeters` from both ends) is refused when it pivots: it turns by `pivotTurnDegrees` or
    /// more, measured between the points `pivotArmMeters` back and ahead along it, at a vertex farther
    /// than `pivotClearMeters` from every photo it joins. Such a
    /// corner is where the network's shortest way bends round a fork or a dead end, and no photo says
    /// it was walked or driven; the stretch falls back on its photo order. Only roads up to
    /// `pivotLongestRouteMeters` are held to it: on a long ride a sharp corner is a ramp or a junction
    /// the road really takes. The clearance is about one arc-second, the step of the coarsest positions.
    public var refusesUnconfirmedPivots = true
    public var pivotTurnDegrees = 100.0
    public var pivotArmMeters = 25.0
    public var pivotClearMeters = 30.0
    public var pivotLongestRouteMeters = 1_000.0
    /// A ride whose photo stands off the roads it may use, beside a way open on foot, ends (or begins) with
    /// a walk to that road (`AccessLegs`): for the owner's vehicle, and the ride of a walk too fast to be one.
    public var walksToRides = true
    /// A walk too fast to have been walked all the way becomes a walk, a ride and a walk
    /// (`AccessLegs.splitsFastWalks`, which the validation of real trips decides).
    public var splitsFastWalks = AccessLegs.splitsFastWalks

    /// These parameters for a ride judged by its time (the owner chose the vehicle, or it walks to its road):
    /// no straight-line wrinkle test of the route, of its stretches or of a route only its ends stand
    /// behind. The time check, the photos' votes and the pivot test stay.
    func judgingByTime() -> RouteFirstParameters {
        var judged = self
        judged.rejectsWrinkledLegs = false
        judged.wrinkleRatio = .infinity
        judged.unsupportedWrinkleRatio = .infinity
        return judged
    }

    /// A firm photo is placed on the route only within this distance of where it was recorded.
    public var maximumPlacementMeters = 100.0
    /// A weak photo is placed by its time between its firm neighbours, at most this far away.
    public var maximumWeakPlacementMeters = 50_000.0
}
