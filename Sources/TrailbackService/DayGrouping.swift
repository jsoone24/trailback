import Foundation
import JourneyCore

/// A line of a day's itinerary that stands for several moves: flights the owner chose that meet, a ride, or a run
/// the owner joined (the Mac app's `RecallMoveRun`).
struct MoveRun: Equatable {
    enum Kind: String { case flights, ride, owner }
    var span: DateInterval
    var kind: Kind
    /// The request of the first flight, for flights.
    var firstRequestID: String? = nil
    var widensStart = false
    var widensEnd = false
}

/// How a day's rows and moves group into blocks, as the Mac app's itinerary lays them out
/// (`RecallDayTimelineView.itineraryGroups`, `RecallItineraryGroups`, `RecallItineraryBlocks`).
struct DayGrouping {
    var layout: RecallItineraryGroups.Layout
    var table: RecallItineraryBlocks.Table
    /// The run each hop (by `rowKey`) is a leg of.
    var runs: [String: MoveRun]
    /// The hops that are a stay between two places, not a move.
    var stays: Set<String>
    /// The hops of each run (by its span's start), in time order.
    var legs: [String: [String]]
}

/// What `dayGrouping` reads of one day.
struct GroupingInput {
    let rows: [RecallReadingRow]
    let placed: RecallHopPlacement.Result<RecallHop>
    let day: TripRecallDay
    /// The owner's 위치 by name, at the gap before each row index (`RecallPlaceItem.slots`).
    let stops: [Int: [TripPlaceStop]]
    let joins: [RecallMoveJoin.Active]
}

extension OpenTrip {
    /// The flights the owner chose that meet, each run of two or more as one (`AppleRecallDirections.joinedFlightSpans`).
    private var joinedFlights: [(start: Date, end: Date, first: String)] {
        RecallLocalLines.flightRuns(localLines, chosen: chosenFlight).compactMap { run in
            guard run.count > 1, let last = run.max(by: { $0.end < $1.end }) else { return nil }
            return (run[0].start, last.end, run[0].requestID)
        }
    }

    private func joinedFlight(over start: Date, _ end: Date) -> (start: Date, end: Date, first: String)? {
        joinedFlights.first { $0.start <= start.addingTimeInterval(1) && end <= $0.end.addingTimeInterval(1) }
    }

    /// The times of the routes the owner drew in one mode: each counts as a join of the moves it covers
    /// (`ArchiveStore.ownerRouteJoinSpans`).
    private var ownerRouteJoinSpans: [DateInterval] {
        var spans: [UUID: DateInterval] = [:], modes: [UUID: Set<TravelMode>] = [:]
        for layer in presentation.map.map.layers {
            guard let id = layer.ownerRouteID else { continue }
            spans[id] = DateInterval(start: layer.start, end: max(layer.start, layer.end))
            modes[id, default: []].formUnion(layer.manualMode.map { [$0] } ?? [])
        }
        return spans.filter { (modes[$0.key]?.count ?? 0) <= 1 }.values.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// The owner's mode for a hop, as `ArchiveStore.ownerHopMode` reads it (nothing is being tried or saved here).
    func ownerHopMode(_ hop: RecallHop) -> TravelMode? {
        if let request = hop.request { return request.humanSelectedMode ? request.mode : nil }
        guard let movementID = hop.movementID, let analysis = workspace.analysis else { return nil }
        return HopModeHistory(reviews: reviewsByMove[movementID] ?? [], candidateID: movementID, analysisID: analysis.id).current
    }

    private func ownerChoice(_ hop: RecallHop) -> String? {
        guard let mode = ownerHopMode(hop) else { return nil }
        guard mode == .unknown else { return mode.rawValue }
        let name = hop.movementID.flatMap { id in
            workspace.analysis.flatMap { HopModeHistory(reviews: reviewsByMove[id] ?? [], candidateID: id, analysisID: $0.id).currentName }
        }
        return mode.rawValue + ":" + (name ?? "")
    }

    /// Whether a hop is a flight: planned or drawn as one, or one the map draws as a flight.
    func flies(_ hop: RecallHop) -> Bool {
        if case .planned(let request) = hop, request.mode == .flight { return true }
        if let route = hop.drawnRoute { return route.mode == .flight }
        guard let movementID = hop.movementID else { return false }
        return localLines.contains { $0.movementID == movementID && $0.mode == .flight }
    }

    /// Whether a hop the app joined is a stay between two places, not a move (`RecallDayTimelineView.stays`).
    func stays(_ hop: RecallHop) -> Bool {
        let seconds = hop.end.timeIntervalSince(hop.start)
        guard hop.drawnRoute == nil, seconds > RecallItineraryGroups.stayLeastSeconds else { return false }
        let meters: Double, owner: Bool, between: Int, mode: TravelMode?
        switch hop {
        case .planned(let request):
            meters = request.points.first.flatMap { first in request.points.last.map { GeoMath.distance(first.coordinate, $0.coordinate) } } ?? 0
            owner = request.humanSelectedMode || request.stageID != nil
            let positions = workspace.analysis?.movements.first { $0.id == request.movementID }?.pointIDs.count ?? request.points.count
            between = max(0, positions - 2)
            mode = request.mode
        case .open(let movement, let distance, _, _):
            meters = distance
            owner = ownerHopMode(hop) != nil
            between = max(0, movement.pointIDs.count - 2)
            mode = nil
        case .drawn: return false
        }
        guard !owner, between == 0 else { return false }
        return !flies(hop) && !RecallOwnerRouteCoverage.covers(start: hop.start, end: hop.end, spans: ownerRouteSpans)
            && RecallItineraryGroups.stays(meters: meters, seconds: seconds, owner: false, flight: false, between: between, mode: mode)
    }

    /// The day's grouping: its rides, the runs the owner joined, and the blocks the rows and moves make
    /// (`RecallDayTimelineView.itineraryGroups` and `blockTable`).
    func dayGrouping(_ input: GroupingInput) -> DayGrouping {
        let day = input.day
        let reading = input.rows.enumerated().map { index, row -> RecallItineraryGroups.Row in
            let context: RecallPhotoEpisodeContext? = if case .photos(_, let episode)? = row.events.first?.content { episode?.context } else { nil }
            let sits = RecallItineraryGroups.sits(hasPhotos: row.firstPhotoID != nil, inDay: day.contains(row.start), context: context)
            let stops = input.stops[index] ?? []
            let landmark = context.map { $0.basis == .landmarkVisit && landmarks?.visit($0.id) != nil } ?? false
            return RecallItineraryGroups.Row(start: row.start, end: row.end, isPhotos: sits,
                isZoneChange: row.events.first?.isTimeZoneTransition == true, isOwnerBlock: row.events.first?.owner != nil,
                place: row.placeID, heading: row.placeHeading != nil, title: row.airport?.displayName ?? row.placeHeading,
                stops: stops.map(\.name), isArea: row.placeID?.hasPrefix("area:") == true,
                isAirport: row.placeID?.hasPrefix(RecallAirportChapter.placePrefix) == true,
                namedAtStart: stops.contains { RecallItineraryBlocks.namesBlock(stopAt: $0.time, blockStart: row.start) },
                isLandmark: landmark)
        }
        let placed = (input.placed.before.sorted { $0.key < $1.key }.flatMap { index, run in
                run.placed.map { (hop: $0.hop, before: Optional(index), from: $0.from) } }
            + (input.placed.after?.placed ?? []).map { (hop: $0.hop, before: nil as Int?, from: $0.from) })
            .map { hop, before, from in
                (hop: hop, before: before, from: from, stays: stays(hop), flies: flies(hop), flight: joinedFlight(over: hop.start, hop.end))
            }
        // A route the owner drew where the app found no move is never a leg of a ride or of a run the owner joined.
        let legs = placed.filter { $0.hop.drawnRoute == nil }.map { leg in
            RecallItineraryGroups.Leg(start: leg.hop.start, end: leg.hop.end, before: leg.before, from: leg.from, moves: !leg.stays,
                                      flies: leg.flies || leg.flight != nil, owner: ownerChoice(leg.hop),
                                      departs: leg.hop.ends?.departs, arrives: leg.hop.ends?.arrives)
        }
        // The owner's joins and cuts, newest last, over a route drawn in one mode across several moves.
        let routes = ownerRouteJoinSpans.enumerated().map { RecallItineraryGroups.Say(span: $1, joins: true, order: Int.min + $0, least: 2) }
        let says = routes + input.joins.enumerated().map {
            RecallItineraryGroups.Say(span: $1.span, joins: $1.join.kind == .join, order: $0, widens: $1.join.takesPhotos == true)
        }
        let owned = RecallItineraryGroups.ownerRuns(legs: legs, says: says)
        let ownerRuns = owned.runs.map { MoveRun(span: $0.span, kind: .owner, widensStart: $0.widensStart, widensEnd: $0.widensEnd) }
        let visits = (workspace.analysis?.visits ?? []).compactMap { visit in
            visit.start < day.interval.end && visit.end > day.interval.start ? DateInterval(start: visit.start, end: max(visit.start, visit.end)) : nil
        }
        let joinSpans = owned.runs.map(\.span) + placed.compactMap { leg -> DateInterval? in
            // A stage the owner saved is the owner's own cut of a move: the app never joins it.
            guard let request = leg.hop.request, request.stageID != nil else { return nil }
            return DateInterval(start: request.start, end: max(request.start, request.end))
        }
        let rides = ownerRuns + RecallItineraryGroups.rides(legs: legs, rows: reading, joins: joinSpans, apart: owned.apart, stops: visits)
            .map { MoveRun(span: $0, kind: .ride) }
        func run(of hop: RecallHop) -> MoveRun? {
            guard hop.drawnRoute == nil else { return nil }
            if let ride = rides.first(where: { RecallItineraryGroups.run(over: hop.start, hop.end, in: [$0.span]) != nil }) { return ride }
            return joinedFlight(over: hop.start, hop.end).map {
                MoveRun(span: DateInterval(start: $0.start, end: max($0.start, $0.end)), kind: .flights, firstRequestID: $0.first)
            }
        }
        var runs: [String: MoveRun] = [:], members: [String: [String]] = [:]
        let layout = RecallItineraryGroups.layout(rows: reading, hops: placed.map { leg in
            let hop = leg.hop
            let found = run(of: hop)
            if let found { runs[hop.rowKey] = found; members[Self.runKey(found), default: []].append(hop.rowKey) }
            // A run of flights is led by its first flight: its line stands for the run. A ride's earliest leg leads it.
            let leads: Bool = if case .planned(let request) = hop, let first = found?.firstRequestID { request.id == first } else { false }
            return RecallItineraryGroups.Hop(key: hop.rowKey, start: hop.start, end: hop.end, before: leg.before, from: leg.from,
                reach: found?.span, leads: leads, holds: found != nil || !leg.stays,
                flies: found?.kind == .flights || leg.flies, rides: found?.kind == .ride || (found?.kind == .owner && found?.widensStart == false),
                takesAfter: found?.kind == .owner && found?.widensEnd == true)
        })
        let table = RecallItineraryBlocks.table(groups: layout, rows: input.rows.map {
            RecallItineraryBlocks.Row(start: $0.start, end: $0.end, photos: $0.photoCount)
        })
        return DayGrouping(layout: layout, table: table, runs: runs, stays: Set(placed.filter(\.stays).map(\.hop.rowKey)), legs: members)
    }

    static func runKey(_ run: MoveRun) -> String { "\(run.kind.rawValue)@\(Int(run.span.start.timeIntervalSince1970))" }
}
