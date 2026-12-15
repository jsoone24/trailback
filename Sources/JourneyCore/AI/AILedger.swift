import Foundation

public enum AILedgerError: Error, Equatable, Sendable {
    case unconfigured, invalidSettings, consentUnavailable, requestMismatch, alreadyDispatched, staleReservation, alreadySettled, invalidSettlement, invalidLedger
}
public struct AIFeaturePolicyRevision: Identifiable, Codable, Sendable {
    public let id: UUID
    public let feature: AIFeature
    public let policy: AIPrivacyPolicy
    public let providerID: String?
    public let model: String?
    public let maximumOperationMicros: Int64
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct AIBudgetRevision: Identifiable, Codable, Sendable {
    public let id: UUID
    public let maximumCostMicros: Int64
    public let reason: String
    public let createdAt: Date
    public let supersedesID: UUID?
}
public struct AIConsentRecord: Identifiable, Codable, Sendable {
    public var id: UUID { consent.id }
    public let consent: AIRequestConsent
    public let feature: AIFeature
    public let policyRevisionID: UUID
    public let createdAt: Date
}
public struct AIExecutionReservation: Identifiable, Codable, Sendable {
    public let id: UUID
    public let requestFingerprint: String
    public let feature: AIFeature
    public let providerID: String
    public let model: String
    public let contextSHA256: String
    public let policyRevisionID: UUID
    public let budgetRevisionID: UUID?
    public let consentID: UUID?
    public let monthUTC: String
    public let reservedMicros: Int64
    public let createdAt: Date
}
public struct AIDispatchClaim: Identifiable, Codable, Sendable {
    public let id: UUID
    public let reservationID: UUID
    public let createdAt: Date
}
public struct AIRequestSettlement: Identifiable, Codable, Sendable {
    public enum Outcome: String, Codable, Sendable { case succeeded, failed, cancelled, uncertain }
    public let id: UUID
    public let reservationID: UUID
    public let outcome: Outcome
    public let chargedMicros: Int64
    public let exceededReservedCap: Bool
    public let responseSHA256: String?
    public let createdAt: Date
}
public struct AILedgerSnapshot: Sendable {
    public let policies: [AIFeaturePolicyRevision]
    public let budgets: [AIBudgetRevision]
    public let consents: [AIConsentRecord]
    public let reservations: [AIExecutionReservation]
    public let claims: [AIDispatchClaim]
    public let settlements: [AIRequestSettlement]
    public func policy(for feature: AIFeature) -> AIFeaturePolicyRevision? { policies.last { $0.feature == feature } }
    /// Admission month in UTC; not a claim about a provider's invoice/calendar accounting.
    public func usedMicros(month: String) throws -> Int64 {
        guard Set(settlements.map(\.reservationID)).count == settlements.count else { throw AILedgerError.invalidLedger }
        let settled = Dictionary(uniqueKeysWithValues: settlements.map { ($0.reservationID, $0.chargedMicros) })
        var total: Int64 = 0
        for reservation in reservations where reservation.monthUTC == month {
            let amount = settled[reservation.id] ?? reservation.reservedMicros
            guard amount >= 0 else { throw AILedgerError.invalidLedger }
            let (next, overflow) = total.addingReportingOverflow(amount)
            guard !overflow else { throw AIPrivacyError.budgetExceeded }
            total = next
        }
        return total
    }
}
