import Foundation
import Testing
@testable import JourneyCore

struct AILedgerTests {
    let now = Date(timeIntervalSince1970: 1_781_395_200)
    func request(cost: Int64 = 70, context: String = String(repeating: "a", count: 64)) throws -> AIExecutionRequest {
        try AIExecutionRequest(feature: .vision, providerID: "fixture", model: "fixture-model", modelDigest: String(repeating: "b", count: 64), endpoint: URL(string: "https://example.org")!, location: .remote,
            contextSHA256: context, templateVersion: "v1", maximumOutputTokens: 128, estimatedCostMicros: 10, maximumCostMicros: cost)
    }
    func configure(_ library: LibrarySession) async throws {
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .ask, providerID: "fixture", model: "fixture-model", maximumOperationMicros: 100, reason: "Synthetic policy")
        _ = try await library.setAIMonthlyBudget(maximumCostMicros: 100, reason: "Synthetic monthly limit")
    }
    @Test func consentReservationClaimAndSettlementPersistAndCannotReplay() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI ledger")
        try await configure(library)
        let request = try request()
        let grant = try await library.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let key = UUID()
        let reservation = try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: key, now: now)
        #expect(try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: key, now: now).id == reservation.id)
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: UUID(), now: now) }
        let changed = try self.request(context: String(repeating: "c", count: 64))
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(changed, consentID: grant.id, idempotencyKey: key, now: now) }
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.aiLedgerSnapshot().usedMicros(month: "2026-06") == 70)
        _ = try await reopened.claimAIRequest(reservationID: reservation.id, request: request, now: now)
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: reservation.id, request: request, now: now) }
        await #expect(throws: (any Error).self) { try await reopened.cancelUnsentAIRequest(reservationID: reservation.id, now: now) }
        await #expect(throws: (any Error).self) { try await reopened.settleAIRequest(reservationID: reservation.id, outcome: .succeeded, actualCostMicros: 0, responseSHA256: nil, now: now) }
        await #expect(throws: (any Error).self) { try await reopened.settleAIRequest(reservationID: reservation.id, outcome: .uncertain, actualCostMicros: 0, responseSHA256: String(repeating: "d", count: 64), now: now) }
        let settled = try await reopened.settleAIRequest(reservationID: reservation.id, outcome: .succeeded, actualCostMicros: 20, responseSHA256: String(repeating: "d", count: 64), now: now)
        #expect(settled.chargedMicros == 20)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 20)
        await #expect(throws: (any Error).self) { try await library.settleAIRequest(reservationID: reservation.id, outcome: .succeeded, actualCostMicros: 0, responseSHA256: String(repeating: "e", count: 64), now: now) }
    }
    @Test func reservationRevalidatesPolicyExpiryMonthAndUncertainCharge() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI policy changes")
        try await configure(library)
        let request = try request()
        let grant = try await library.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let reservation = try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: UUID(), now: now)
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: reservation.id, request: request, now: now.addingTimeInterval(61)) }
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .off, providerID: nil, model: nil, maximumOperationMicros: 0, reason: "Disable before send")
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: reservation.id, request: request, now: now) }
        _ = try await library.cancelUnsentAIRequest(reservationID: reservation.id, now: now)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 0)
        try await configure(library)
        let nextGrant = try await library.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60 * 86400), maximumCostMicros: 70, now: now)
        let next = try await library.reserveAIRequest(request, consentID: nextGrant.id, idempotencyKey: UUID(), now: now)
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: next.id, request: request, now: now.addingTimeInterval(40 * 86400)) }
        _ = try await library.claimAIRequest(reservationID: next.id, request: request, now: now)
        let unknown = try await library.settleAIRequest(reservationID: next.id, outcome: .uncertain, actualCostMicros: nil, responseSHA256: nil, now: now)
        #expect(unknown.chargedMicros == 70)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 70)
    }
    @Test func concurrentConnectionsCannotOverspendAndFailedInsertRollsBack() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI atomicity")
        try await configure(library)
        let other = try LibrarySession.open(at: fixture.library)
        let request = try request()
        let first = try await library.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let second = try await other.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let database = try Database(url: fixture.library.appendingPathComponent("Archive.sqlite"), create: false)
        try database.execute("CREATE TRIGGER reject_ai BEFORE INSERT ON entities WHEN NEW.kind='aiReservation' BEGIN SELECT RAISE(ABORT,'fixture rollback'); END")
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(request, consentID: first.id, idempotencyKey: UUID(), now: now) }
        #expect(try await library.aiLedgerSnapshot().reservations.isEmpty)
        try database.execute("DROP TRIGGER reject_ai")
        func reserve(_ session: LibrarySession, _ id: UUID) async -> Bool {
            do { _ = try await session.reserveAIRequest(request, consentID: id, idempotencyKey: UUID(), now: now); return true } catch { return false }
        }
        async let a = reserve(library, first.id)
        async let b = reserve(other, second.id)
        let outcomes = await [a, b]
        #expect(outcomes.filter { $0 }.count == 1)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 70)
        #expect(try await other.aiLedgerSnapshot().reservations.count == 1)
    }
    @Test func reportedOverrunStaysVisibleWithoutBlockingFreeLocalWork() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI overrun")
        try await configure(library)
        let paid = try request()
        let grant = try await library.grantAIConsent(for: paid, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let held = try await library.reserveAIRequest(paid, consentID: grant.id, idempotencyKey: UUID(), now: now)
        _ = try await library.claimAIRequest(reservationID: held.id, request: paid, now: now)
        let settlement = try await library.settleAIRequest(reservationID: held.id, outcome: .succeeded, actualCostMicros: 200, responseSHA256: String(repeating: "f", count: 64), now: now)
        #expect(settlement.exceededReservedCap && settlement.chargedMicros == 200)
        await #expect(throws: (any Error).self) { try await library.grantAIConsent(for: paid, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now) }
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 200)
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .local, providerID: "fixture", model: "fixture-model", maximumOperationMicros: 0, reason: "Switch to free on-device work")
        let local = try AIExecutionRequest(feature: .vision, providerID: "fixture", model: "fixture-model", modelDigest: String(repeating: "a", count: 64), endpoint: URL(string: "http://127.0.0.1:11434")!, location: .onDevice,
            contextSHA256: String(repeating: "b", count: 64), templateVersion: "v1", maximumOutputTokens: 128, estimatedCostMicros: 0)
        let reservation = try await library.reserveAIRequest(local, consentID: nil, idempotencyKey: UUID(), now: now)
        _ = try await library.claimAIRequest(reservationID: reservation.id, request: local, now: now)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 200)
    }
    @Test func loweredBudgetAndPolicyRevisionInvalidateUnsentReservations() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "AI budget change")
        try await configure(library)
        let request = try request()
        let grant = try await library.grantAIConsent(for: request, expiresAt: now.addingTimeInterval(60), maximumCostMicros: 70, now: now)
        let held = try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: UUID(), now: now)
        _ = try await library.setAIMonthlyBudget(maximumCostMicros: 50, reason: "Reduce before send")
        await #expect(throws: (any Error).self) { try await library.claimAIRequest(reservationID: held.id, request: request, now: now) }
        _ = try await library.cancelUnsentAIRequest(reservationID: held.id, now: now)
        _ = try await library.setAIMonthlyBudget(maximumCostMicros: 100, reason: "Restore limit")
        _ = try await library.setAIFeaturePolicy(feature: .vision, policy: .ask, providerID: "fixture", model: "fixture-model", maximumOperationMicros: 100, reason: "New revision with same values")
        await #expect(throws: (any Error).self) { try await library.reserveAIRequest(request, consentID: grant.id, idempotencyKey: UUID(), now: now) }
        #expect(try await library.aiLedgerSnapshot().claims.isEmpty)
        #expect(try await library.aiLedgerSnapshot().usedMicros(month: "2026-06") == 0)
    }

}
