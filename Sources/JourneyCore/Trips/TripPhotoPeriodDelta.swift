import Foundation

/// What a trip's dates decide about its photos: which photos the period holds, which join and which leave.
/// The rest of the trip's photos stay as they are.
public struct TripPhotoPeriodDelta: Equatable, Sendable {
    /// Every photo whose own known time falls in the period, in a trip or not.
    public let inPeriodIDs: Set<UUID>
    /// In-period photos no trip holds and the owner never took out of this one.
    public let joining: Set<UUID>
    /// Photos of the trip whose own known time the new dates leave out.
    public let leaving: Set<UUID>

    public init(inPeriodIDs: Set<UUID>, joining: Set<UUID>, leaving: Set<UUID>) {
        self.inPeriodIDs = inPeriodIDs; self.joining = joining; self.leaving = leaving
    }

    /// The trip's photos once the dates are applied.
    public func applied(to members: Set<UUID>) -> Set<UUID> { members.subtracting(leaving).union(joining) }
}
