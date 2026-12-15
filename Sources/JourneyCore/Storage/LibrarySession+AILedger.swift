import Foundation

extension LibrarySession {
    public func aiLedgerSnapshot() throws -> AILedgerSnapshot {
        try database.execute("BEGIN DEFERRED")
        do {
            let snapshot = try readAILedgerSnapshot()
            try database.execute("COMMIT"); return snapshot
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAILedgerSnapshot() throws -> AILedgerSnapshot {
        try AILedgerSnapshot(policies: database.entities("aiPolicy", as: AIFeaturePolicyRevision.self), budgets: database.entities("aiBudget", as: AIBudgetRevision.self),
            consents: database.entities("aiConsent", as: AIConsentRecord.self), reservations: database.entities("aiReservation", as: AIExecutionReservation.self),
            claims: database.entities("aiClaim", as: AIDispatchClaim.self), settlements: database.entities("aiSettlement", as: AIRequestSettlement.self))
    }
    @discardableResult public func setAIFeaturePolicy(feature: AIFeature, policy: AIPrivacyPolicy, providerID: String?, model: String?, maximumOperationMicros: Int64, reason: String) throws -> AIFeaturePolicyRevision {
        guard maximumOperationMicros >= 0, validAIReason(reason), policy == .off || [providerID, model].allSatisfy({ value in value.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 300 } == true }) else { throw AILedgerError.invalidSettings }
        return try aiTransaction {
            let revision = AIFeaturePolicyRevision(id: UUID(), feature: feature, policy: policy, providerID: providerID, model: model, maximumOperationMicros: maximumOperationMicros,
                reason: reason, createdAt: Date(), supersedesID: try readAILedgerSnapshot().policy(for: feature)?.id)
            try database.insert(revision, id: revision.id, kind: "aiPolicy"); return revision
        }
    }
    @discardableResult public func setAIMonthlyBudget(maximumCostMicros: Int64, reason: String) throws -> AIBudgetRevision {
        guard maximumCostMicros >= 0, validAIReason(reason) else { throw AILedgerError.invalidSettings }
        return try aiTransaction {
            let revision = AIBudgetRevision(id: UUID(), maximumCostMicros: maximumCostMicros, reason: reason, createdAt: Date(), supersedesID: try readAILedgerSnapshot().budgets.last?.id)
            try database.insert(revision, id: revision.id, kind: "aiBudget"); return revision
        }
    }
    /// Call only after explicit human confirmation. This stores scope approval, never sends a request.
    @discardableResult public func grantAIConsent(for request: AIExecutionRequest, expiresAt: Date, maximumCostMicros: Int64, now: Date = Date()) throws -> AIConsentRecord {
        try aiTransaction {
            let snapshot = try readAILedgerSnapshot(), policy = try checkedAIPolicy(request, snapshot: snapshot)
            guard policy.policy == .ask || policy.policy == .cloud else { throw AILedgerError.consentUnavailable }
            guard maximumCostMicros <= policy.maximumOperationMicros else { throw AIPrivacyError.budgetExceeded }
            let consent = AIRequestConsent(requestFingerprint: request.fingerprint, expiresAt: expiresAt, maximumCostMicros: maximumCostMicros)
            let remaining = try aiRemaining(snapshot, month: aiMonth(now))
            _ = try AIPrivacyGate.authorize(policy: policy.policy, request: request, consent: consent, now: now, remainingMonthlyMicros: remaining)
            let record = AIConsentRecord(consent: consent, feature: request.feature, policyRevisionID: policy.id, createdAt: now)
            try database.insert(record, id: record.id, kind: "aiConsent"); return record
        }
    }
    /// Idempotent reservation only. Returning an existing record never permits another send; claimAIRequest is mandatory.
    @discardableResult public func reserveAIRequest(_ request: AIExecutionRequest, consentID: UUID?, idempotencyKey: UUID, now: Date = Date()) throws -> AIExecutionReservation {
        try aiTransaction { try reserveAIRequestRecord(request, consentID: consentID, idempotencyKey: idempotencyKey, now: now) }
    }
    func reserveAIRequestRecord(_ request: AIExecutionRequest, consentID: UUID?, idempotencyKey: UUID, now: Date) throws -> AIExecutionReservation {
        let snapshot = try readAILedgerSnapshot()
        if let prior = snapshot.reservations.first(where: { $0.id == idempotencyKey }) {
            guard prior.requestFingerprint == request.fingerprint else { throw AILedgerError.requestMismatch }
            return prior
        }
        let policy = try checkedAIPolicy(request, snapshot: snapshot)
        let grant = try checkedAIConsent(consentID, policy: policy, snapshot: snapshot)
        if let consentID, snapshot.reservations.contains(where: { $0.consentID == consentID }) { throw AILedgerError.consentUnavailable }
        let month = try aiMonth(now), remaining = try aiRemaining(snapshot, month: month)
        let permit = try AIPrivacyGate.authorize(policy: policy.policy, request: request, consent: grant?.consent, now: now, remainingMonthlyMicros: remaining)
        let record = AIExecutionReservation(id: idempotencyKey, requestFingerprint: request.fingerprint, feature: request.feature, providerID: request.providerID, model: request.model,
            contextSHA256: request.contextSHA256, policyRevisionID: policy.id, budgetRevisionID: snapshot.budgets.last?.id, consentID: permit.consentID,
            monthUTC: month, reservedMicros: request.maximumCostMicros, createdAt: now)
        try database.insert(record, id: record.id, kind: "aiReservation"); return record
    }
    /// Persist before actual transmission. A claimed-but-unsettled request is uncertain after a crash and must not be replayed.
    @discardableResult public func claimAIRequest(reservationID: UUID, request: AIExecutionRequest, now: Date = Date()) throws -> AIDispatchClaim {
        try aiTransaction { try claimAIRequestRecord(reservationID: reservationID, request: request, now: now) }
    }
    func claimAIRequestRecord(reservationID: UUID, request: AIExecutionRequest, now: Date) throws -> AIDispatchClaim {
        let snapshot = try readAILedgerSnapshot()
        guard let reservation = snapshot.reservations.first(where: { $0.id == reservationID }), reservation.requestFingerprint == request.fingerprint else { throw AILedgerError.requestMismatch }
        guard !snapshot.claims.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.alreadyDispatched }
        guard !snapshot.settlements.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.alreadySettled }
        let policy = try checkedAIPolicy(request, snapshot: snapshot)
        guard policy.id == reservation.policyRevisionID, try aiMonth(now) == reservation.monthUTC else { throw AILedgerError.staleReservation }
        let grant = try checkedAIConsent(reservation.consentID, policy: policy, snapshot: snapshot)
        let used = try snapshot.usedMicros(month: reservation.monthUTC), cap = snapshot.budgets.last?.maximumCostMicros ?? 0
        guard used >= reservation.reservedMicros, reservation.reservedMicros == request.maximumCostMicros else { throw AIPrivacyError.budgetExceeded }
        let allowance: Int64
        if reservation.reservedMicros == 0 { allowance = 0 }
        else {
            guard used <= cap else { throw AIPrivacyError.budgetExceeded }
            allowance = cap - (used - reservation.reservedMicros)
        }
        _ = try AIPrivacyGate.authorize(policy: policy.policy, request: request, consent: grant?.consent, now: now, remainingMonthlyMicros: allowance)
        let claim = AIDispatchClaim(id: UUID(), reservationID: reservationID, createdAt: now)
        try database.insert(claim, id: claim.id, kind: "aiClaim"); return claim
    }
    /// Release only when this library has never recorded a send claim. Approval remains one-use even after cancellation.
    @discardableResult public func cancelUnsentAIRequest(reservationID: UUID, now: Date = Date()) throws -> AIRequestSettlement {
        try aiTransaction {
            let snapshot = try readAILedgerSnapshot()
            guard snapshot.reservations.contains(where: { $0.id == reservationID }) else { throw AILedgerError.requestMismatch }
            guard !snapshot.claims.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.alreadyDispatched }
            guard !snapshot.settlements.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.alreadySettled }
            _ = try aiMonth(now)
            let record = AIRequestSettlement(id: UUID(), reservationID: reservationID, outcome: .cancelled, chargedMicros: 0, exceededReservedCap: false, responseSHA256: nil, createdAt: now)
            try database.insert(record, id: record.id, kind: "aiSettlement"); return record
        }
    }
    /// actualCost is adapter-calculated usage with a retained response digest. Missing/uncertain usage conservatively retains the full reservation.
    /// An unexpected overrun is recorded as debt rather than hidden/refunded; runtime must surface exceededReservedCap.
    @discardableResult public func settleAIRequest(reservationID: UUID, outcome: AIRequestSettlement.Outcome, actualCostMicros: Int64?, responseSHA256: String?, now: Date = Date()) throws -> AIRequestSettlement {
        try aiTransaction { try settleAIRequestRecord(reservationID: reservationID, outcome: outcome, actualCostMicros: actualCostMicros, responseSHA256: responseSHA256, now: now) }
    }
    func settleAIRequestRecord(reservationID: UUID, outcome: AIRequestSettlement.Outcome, actualCostMicros: Int64?, responseSHA256: String?, now: Date) throws -> AIRequestSettlement {
        let snapshot = try readAILedgerSnapshot()
        guard let reservation = snapshot.reservations.first(where: { $0.id == reservationID }), snapshot.claims.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.invalidSettlement }
        guard !snapshot.settlements.contains(where: { $0.reservationID == reservationID }) else { throw AILedgerError.alreadySettled }
        _ = try aiMonth(now)
        if outcome == .succeeded, responseSHA256 == nil { throw AILedgerError.invalidSettlement }
        let charged: Int64
        if let actualCostMicros {
            guard outcome != .uncertain, actualCostMicros >= 0, let digest = responseSHA256, validAIDigest(digest) else { throw AILedgerError.invalidSettlement }
            charged = actualCostMicros
        } else { charged = reservation.reservedMicros }
        if let digest = responseSHA256, !validAIDigest(digest) { throw AILedgerError.invalidSettlement }
        let record = AIRequestSettlement(id: UUID(), reservationID: reservationID, outcome: outcome, chargedMicros: charged, exceededReservedCap: charged > reservation.reservedMicros, responseSHA256: responseSHA256, createdAt: now)
        try database.insert(record, id: record.id, kind: "aiSettlement"); return record
    }
    private func checkedAIPolicy(_ request: AIExecutionRequest, snapshot: AILedgerSnapshot) throws -> AIFeaturePolicyRevision {
        guard let policy = snapshot.policy(for: request.feature) else { throw AILedgerError.unconfigured }
        guard policy.policy != .off else { throw AIPrivacyError.disabled }
        guard policy.providerID == request.providerID, policy.model == request.model else { throw AILedgerError.requestMismatch }
        guard request.maximumCostMicros <= policy.maximumOperationMicros else { throw AIPrivacyError.budgetExceeded }
        return policy
    }
    private func checkedAIConsent(_ id: UUID?, policy: AIFeaturePolicyRevision, snapshot: AILedgerSnapshot) throws -> AIConsentRecord? {
        if policy.policy == .local {
            guard id == nil else { throw AILedgerError.consentUnavailable }; return nil
        }
        guard let id, let record = snapshot.consents.first(where: { $0.id == id }), record.policyRevisionID == policy.id, record.feature == policy.feature else { throw AILedgerError.consentUnavailable }
        return record
    }
    private func aiRemaining(_ snapshot: AILedgerSnapshot, month: String) throws -> Int64 {
        let cap = snapshot.budgets.last?.maximumCostMicros ?? 0, used = try snapshot.usedMicros(month: month)
        return used > cap ? 0 : cap - used
    }
    func aiMonth(_ date: Date) throws -> String {
        guard date.timeIntervalSince1970.isFinite else { throw AILedgerError.invalidSettings }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month, (1...9999).contains(year), (1...12).contains(month) else { throw AILedgerError.invalidSettings }
        return String(format: "%04d-%02d", year, month)
    }
    private func validAIReason(_ value: String) -> Bool { !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.count <= 4000 }
    private func validAIDigest(_ value: String) -> Bool { value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) } }
    func aiTransaction<T>(_ action: () throws -> T) throws -> T {
        try database.execute("BEGIN IMMEDIATE")
        do { let result = try action(); try database.execute("COMMIT"); return result }
        catch { try? database.execute("ROLLBACK"); throw error }
    }
}
