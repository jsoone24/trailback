import Foundation
import JourneyCore

/// The modes the owner just saved on hops of the open trip, from their save until it is written, and
/// the follow-ups (the hop's road, then its train lines) waiting to run for them. Both report to the
/// owner-work signal, so background work stays behind a save and its follow-up.
@MainActor @Observable final class HopModeSaves {
    /// The mode a hop was just given (nil: 자동 선택); the token names the save, so an earlier save of
    /// the same hop ending does not let it go.
    /// `name`: the owner's name of a 기타 choice (mode `.unknown`); nil for every other.
    struct Saving: Equatable { let mode: TravelMode?; let token: UUID; var name: String? = nil }

    /// The hops of one trip whose saved mode waits for its follow-up: the walks, drives and rides whose
    /// road is looked for, in the order saved, and the moves whose train line is looked at again. A
    /// saved stage or pinned route names no move, and its follow-up looks at the whole trip's trains.
    struct Follow {
        let tripID: UUID
        private(set) var roads: [(UUID, TravelMode)] = []
        private(set) var moves = Set<UUID>()
        private(set) var wholeTrip = false
        /// The analysis each move was saved on, so a follow-up stopped by newer route work finds the same
        /// move in the analysis worked out since (`LibrarySession.carryTripMoveReview`).
        private(set) var analyses: [UUID: UUID] = [:]
        init(tripID: UUID) { self.tripID = tripID }
        mutating func add(_ movementID: UUID?, road: TravelMode?, analysisID: UUID? = nil) {
            guard let movementID else { wholeTrip = true; return }
            moves.insert(movementID)
            if let analysisID { analyses[movementID] = analysisID }
            roads.removeAll { $0.0 == movementID }
            if let road { roads.append((movementID, road)) }
        }
        /// The first `count` roads were found and saved: a follow-up stopped after them does not look for them again.
        mutating func roadsFound(_ count: Int) { roads.removeFirst(min(count, roads.count)) }
    }

    /// The itinerary shows a saving hop's mode at once, so these are observed.
    private(set) var saving: [UUID: Saving] = [:] {
        didSet { ownerWork?.set(.hopModeSave, active: !saving.isEmpty) }
    }
    /// One follow-up waits per trip; hops saved while it waits are taken along by it.
    @ObservationIgnored private var follows: [UUID: Follow] = [:] {
        didSet { ownerWork?.set(.hopFollow, active: !follows.isEmpty) }
    }
    /// The signal the saves and follow-ups report to; set by the store.
    @ObservationIgnored var ownerWork: OwnerWork?

    /// The save of this hop being written now, if any.
    func saving(_ movementID: UUID) -> Saving? { saving[movementID] }

    /// The hop's mode is being saved: it shows from now until `end` with the returned token.
    func begin(movementID: UUID, mode: TravelMode?, name: String? = nil) -> UUID {
        let token = UUID()
        saving[movementID] = Saving(mode: mode, token: token, name: name)
        return token
    }
    /// The save named by `token` is over; a later save of the same hop keeps showing.
    func end(movementID: UUID, token: UUID) {
        if saving[movementID]?.token == token { saving.removeValue(forKey: movementID) }
    }

    /// Takes the hop into the follow-up waiting for its trip: true when none waited, so the caller
    /// starts one; false when the waiting one takes it along.
    func queueFollow(tripID: UUID, movementID: UUID?, road: TravelMode?, analysisID: UUID? = nil) -> Bool {
        let isNew = follows[tripID] == nil
        var follow = follows[tripID] ?? Follow(tripID: tripID)
        follow.add(movementID, road: road, analysisID: analysisID)
        follows[tripID] = follow
        return isNew
    }
    /// The follow-up starts: the hops saved until now. One saved from here on waits for the next.
    func takeFollow(tripID: UUID) -> Follow? { follows.removeValue(forKey: tripID) }
    /// The trip or library changed before the follow-up could start.
    func dropFollow(tripID: UUID) { follows.removeValue(forKey: tripID) }

    /// Another trip or library opened: nothing of the previous one carries over.
    func clear() {
        if !saving.isEmpty { saving = [:] }
        if !follows.isEmpty { follows = [:] }
    }
}
