import Foundation

public struct GTFSTransfer: Codable, Sendable {
    public let fromStop: String?
    public let toStop: String?
    public let fromRoute: String?
    public let toRoute: String?
    public let fromTrip: String?
    public let toTrip: String?
    public let type: Int
    public let minimumSeconds: Int?
    var specificity: Int {
        if fromTrip != nil && toTrip != nil { return 6 }
        if fromTrip != nil && toRoute != nil || fromRoute != nil && toTrip != nil { return 5 }
        if fromTrip != nil || toTrip != nil { return 4 }
        if fromRoute != nil && toRoute != nil { return 3 }
        if fromRoute != nil || toRoute != nil { return 2 }
        return 1
    }
}
public struct GTFSConnection: Codable, Sendable {
    public let legs: [GTFSScheduledLeg]
    public let minimumSeconds: Int
    public let assumptions: [String]
    public let evidenceState: TravelEvidenceState
}
extension GTFSFeed {
    /// Explicit two-leg connection, not a claim of boarding or an exhaustive journey planner.
    public func connection(arriving first: GTFSScheduledLeg, departing second: GTFSScheduledLeg, defaultMinimum: Int = 120) -> GTFSConnection? {
        guard first.tripID != second.tripID, trips[first.tripID]?.routeID == first.routeID, trips[second.tripID]?.routeID == second.routeID,
              (0...86_400).contains(defaultMinimum) else { return nil }
        func matchesStop(_ rule: String?, actual: String) -> Bool {
            guard let rule else { return true }
            return rule == actual || (stops[rule]?.locationType == 1 && stops[actual]?.parentStation == rule)
        }
        let applicable = transfers.filter { rule in
            matchesStop(rule.fromStop, actual: first.toStopID) && matchesStop(rule.toStop, actual: second.fromStopID) &&
            (rule.fromTrip.map { $0 == first.tripID } ?? true) && (rule.toTrip.map { $0 == second.tripID } ?? true) &&
            (rule.fromRoute.map { $0 == first.routeID } ?? true) && (rule.toRoute.map { $0 == second.routeID } ?? true)
        }
        let highest = applicable.map(\.specificity).max()
        let winners = applicable.filter { $0.specificity == highest }
        let minimum: Int
        let basis: String
        if let rule = winners.first {
            // Equal maxima violate the feed contract. Linked/in-seat trips need separate vehicle semantics.
            guard winners.count == 1, (0...2).contains(rule.type) else { return nil }
            minimum = rule.minimumSeconds ?? (rule.type == 1 ? 0 : defaultMinimum)
            basis = "Feed transfer rule type \(rule.type), specificity \(rule.specificity), minimum \(minimum) s."
        } else {
            guard first.toStopID == second.fromStopID else { return nil }
            minimum = defaultMinimum
            basis = "Same stop only, with a declared \(minimum) s transfer assumption; platform access is not verified."
        }
        guard second.departure.timeIntervalSince(first.arrival) >= Double(minimum) else { return nil }
        return GTFSConnection(legs: [first, second], minimumSeconds: minimum,
            assumptions: [basis, "Published service connection, not proof of an actual transfer. Delays and physical accessibility are unknown.", "Each leg retains its own shape; no connecting walking geometry is invented."], evidenceState: .inferred)
    }
}
