import Foundation
import JourneyCore

/// Several of the day's hops shown as one line: flights the owner chose that meet, which the map draws as
/// one flight, a ride the app joined (`RecallItineraryGroups.rides`) or a run the owner joined
/// (`RecallItineraryGroups.ownerRuns`). Its time is the whole run's, and each of its legs takes this same
/// span as its `reach`.
struct RecallMoveRun: Equatable {
    enum Kind: Equatable { case flights, ride, owner }
    let span: DateInterval
    let kind: Kind
    /// The joined flight, for a run of flights: its ends on the ground and its first flight.
    let flight: AppleRecallDirections.JoinedFlight?
    /// A run the owner joined takes in photos before its first leg leaves, or after its last one arrives
    /// (`RecallItineraryGroups.OwnerRun`).
    var widensStart = false
    var widensEnd = false
    var start: Date { span.start }
    var end: Date { span.end }
    init(flight: AppleRecallDirections.JoinedFlight) {
        span = DateInterval(start: flight.start, end: max(flight.start, flight.end))
        kind = .flights
        self.flight = flight
    }
    init(ride: DateInterval, kind: Kind = .ride) {
        span = ride
        self.kind = kind
        flight = nil
    }
    /// A ride or a run the owner joined: a line over moves on the ground, whose mode, 기타 name and drawn
    /// route are every leg's.
    var isGround: Bool { kind != .flights }
}

/// A line of a day's itinerary that stands for several moves on the ground (a ride or a run the owner
/// joined), as its day last laid it out: a mode, a 기타 name or 기타… chosen for one of its moves anywhere
/// else (a map's "?", 여행 > 선택한 이동) is the line's, as on the line itself.
struct RecallGroundLine: Equatable {
    struct Member: Equatable {
        let movementID: UUID
        /// The plan's request the itinerary shows the move by; nil for a move the plan leaves out.
        let requestID: String?
    }
    let span: DateInterval
    /// The move whose row heads the line: its 기타 field opens there.
    let head: UUID
    /// Every move the line stands for, its head's first.
    let members: [Member]

    /// The line among `lines` that stands for the move `movementID` shown by `requestID`.
    static func line(holding movementID: UUID, requestID: String?, in lines: [RecallGroundLine]) -> RecallGroundLine? {
        lines.first { $0.members.contains(.init(movementID: movementID, requestID: requestID)) }
    }
}

/// What every day's itinerary published of its lines on the ground, by day (`TripRecallDay.id`).
@MainActor @Observable final class RecallGroundLineBoard {
    private(set) var days: [String: [RecallGroundLine]] = [:]
    func publish(_ lines: [RecallGroundLine], day: String) {
        guard days[day, default: []] != lines else { return }
        days[day] = lines
    }
    /// The line on the ground that stands for a move, on any day shown.
    func line(holding movementID: UUID, requestID: String?) -> RecallGroundLine? {
        days.keys.sorted().lazy.compactMap { RecallGroundLine.line(holding: movementID, requestID: requestID, in: self.days[$0] ?? []) }.first
    }
}
