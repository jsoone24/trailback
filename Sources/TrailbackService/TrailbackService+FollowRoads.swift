import Foundation
import JourneyCore

struct FollowRoadsStarted: Encodable, Sendable {
    /// The search for the roads that were left behind; nil when there is nothing to look for (or it was looked for already).
    var jobID: UUID? = nil
}

extension TrailbackService {
    /// On opening a trip (`ArchiveStore.followMissingOwnerRoads`): a move whose walk, drive or ride the owner saved but whose road
    /// was never looked for gets its road found now, and so does an automatic long drive whose road the kept areas cannot join,
    /// once per map. The UI calls this after `trip.open`; a move looked for once without a road is not tried again this run.
    func followMissingRoads(_ tripID: UUID) async throws -> FollowRoadsStarted {
        let session = try openSession()
        guard !hasJob else { return FollowRoadsStarted() }
        let store = await OpenStreetMapAreaSource.currentWithin().withoutPublicServer().store
        var missing = try await session.movesMissingOwnerRoad(tripID: tripID)
        if let store { missing += try await session.movesWantingWiderGround(tripID: tripID, build: LibrarySession.widenedGroundBuild(store)) }
        guard !missing.isEmpty, !Set(missing).isSubset(of: followedRoads[tripID] ?? []) else { return FollowRoadsStarted() }
        // The search saves what it finds: begun during the check behind opening, its first write would keep every trip waiting.
        await libraryChecked()
        guard !hasJob, shownTripID == nil || shownTripID == tripID, try openSession() === session else { return FollowRoadsStarted() }
        let moves = Set(missing)
        let started = try startWork(activity: String(localized: "저장한 이동 수단의 길 찾는 중…"), failureTitle: String(localized: "경로를 다 찾지 못했습니다")) { session, show, _ in
            _ = try await session.proposeMissingOwnerRoads(tripID: tripID, pullingFrom: store) { done, total in
                show(String(localized: "저장한 이동 수단의 길 찾는 중…"), total > 0 ? Double(done) / Double(total) : nil)
            }
            await self.noteFollowed(tripID, moves)
        }
        return FollowRoadsStarted(jobID: started.jobID)
    }

    func noteFollowed(_ tripID: UUID, _ moves: Set<UUID>) { followedRoads[tripID, default: []].formUnion(moves) }
}
