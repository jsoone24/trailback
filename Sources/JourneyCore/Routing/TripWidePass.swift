import Foundation

/// What a trip's last train and airport pass over the whole trip still covers: the analysis whose rides were
/// all looked for, the days whose rides are still to be looked at again (an analysis worked out from it since
/// for a change on those days, the other days' rides carried along by `carryRecallRailLines`), and whether
/// the airports collected then still hold (no photo has been put back since). A calculation of some days or
/// photos looks only at what changed when its analysis is covered; any other looks at the whole trip, so no
/// ride or airport is left missing when a whole-trip run was stopped before those steps.
public struct TripWidePass: Equatable, Sendable {
    public var analysisID: UUID
    public var days: [TripRecallDay] = []
    public var airportsHold = true

    public init(analysisID: UUID, days: [TripRecallDay] = [], airportsHold: Bool = true) {
        self.analysisID = analysisID; self.days = days; self.airportsHold = airportsHold
    }

    /// The pass for `next`, an analysis worked out from `previous` for a change on `days`; nil when this
    /// pass does not cover `previous`.
    public func following(from previous: UUID, to next: UUID, days changed: [TripRecallDay], addsPositions: Bool) -> TripWidePass? {
        guard analysisID == previous else { return nil }
        return TripWidePass(analysisID: next, days: Self.union(days, changed), airportsHold: airportsHold && !addsPositions)
    }

    public static func union(_ first: [TripRecallDay], _ second: [TripRecallDay]) -> [TripRecallDay] {
        var seen = Set<String>()
        return (first + second).filter { seen.insert($0.id).inserted }.sorted { $0.interval.start < $1.interval.start }
    }

    /// What the train and airport steps of a calculation look at. `startedOn` is the analysis it started on,
    /// `analyzed` the one it worked out itself, `ridesOn` the one its train step reads; `days` the days it
    /// changed (nil: not known). Rides of `days` and of the days still pending only, and no airports, when the
    /// pass covers the analysis it started on and the change only took photos out (`keepsAirports`, after
    /// the airports held); else the whole trip's rides and its airports.
    public static func scope(_ pass: TripWidePass?, wholeTrip: Bool, startedOn: UUID?, analyzed: UUID?, ridesOn: UUID?,
                      days: [TripRecallDay]?, keepsAirports: Bool) -> (rideDays: [TripRecallDay]?, collectsAirports: Bool) {
        guard !wholeTrip, let pass, let startedOn, let ridesOn, pass.analysisID == startedOn,
              ridesOn == startedOn || ridesOn == analyzed, let days else { return (nil, true) }
        return (union(pass.days, days), !(keepsAirports && pass.airportsHold))
    }
}

/// The one pass the open trip's queued route work runs once other work ends (`ArchiveStore.recalculateSoon`).
/// Photos alone keep the photos' own pass, which keeps every road but their moves. With days queued too, the
/// photos join as the days they are on and were on before a retime: one pass over those days matches every move
/// without a road there, and an edit's moves lost theirs when the stale analysis was worked out again.
public enum QueuedRoutePass: Equatable, Sendable {
    case photos(Set<UUID>, previousTimes: [Date])
    case days([TripRecallDay], keepsAirports: Bool)

    /// `photoTimes` holds the trip's photos and their times now; a photo no longer in the trip, or on none of
    /// `tripDays`, is on no route, so only the days of its earlier time are looked at again.
    public static func merging(days: [TripRecallDay], photos: Set<UUID>, previousTimes: [Date], addsPositions: Bool,
                        photoTimes: [UUID: Date], tripDays: [TripRecallDay]) -> QueuedRoutePass? {
        let routed = photos.filter { photoTimes[$0].map { time in tripDays.contains { $0.contains(time) } } == true }
        if days.isEmpty, !routed.isEmpty { return .photos(routed, previousTimes: previousTimes) }
        let times = routed.compactMap { photoTimes[$0] } + previousTimes
        let all = TripWidePass.union(days, tripDays.filter { day in times.contains(where: day.contains) })
        return all.isEmpty ? nil : .days(all, keepsAirports: !addsPositions)
    }
}
