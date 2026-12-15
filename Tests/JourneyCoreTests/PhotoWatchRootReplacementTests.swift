#if os(macOS)
import Testing
import Foundation
@testable import JourneyCore

struct PhotoWatchRootReplacementTests {
    enum Moment: Sendable, CaseIterable { case before, observation, boundary }
    actor Once {
        private var used = false
        func take() -> Bool { if used { return false }; used = true; return true }
    }
    @Test(arguments: Moment.allCases)
    func replacedRootCannotAdoptUnapprovedFilesOrAcknowledgeWork(_ moment: Moment) async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Root replacement")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source, root: fixture.source)
        let access = try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source)
        for index in 0..<9 { _ = try fixture.photo("\(index).jpg") }
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: [], catchUp: queue.catchUp)
        let replace: @Sendable () throws -> Void = {
            let moved = fixture.root.appendingPathComponent("Original-identity")
            try FileManager.default.moveItem(at: fixture.source, to: moved)
            // A replacement with matching file sizes/mtimes must still require new approval.
            try FileManager.default.copyItem(at: moved, to: fixture.source)
        }
        if moment == .before { try replace() }
        let once = Once()
        await #expect(throws: (any Error).self) {
            try await library.processPhotoArrivalWork(work, approvedRoot: access.url, accessValidation: access.validation) { progress in
                guard case .reading(let completed, let total) = progress,
                      moment == .observation && completed == 0 || moment == .boundary && completed == 8 && completed < total,
                      await once.take() else { return }
                do { try replace() } catch { Issue.record("Generated root replacement failed.") }
            }
        }
        #expect(try await library.photoArrivalQueue(sourceID: source) == queue)
        let photos = try await library.snapshot().photos
        #expect(photos.count == (moment == .boundary ? 8 : 0))
        withExtendedLifetime(access) {}
    }
    @Test func originalApprovedIdentityCanImportNormally() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Approved control")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let approval = try PhotoSourceWatchApproval.approve(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source, root: fixture.source)
        let access = try approval.access(libraryID: library.manifest.id, libraryURL: fixture.library, sourceID: source)
        let file = try fixture.photo("complete.jpg")
        let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["complete.jpg"], now: Date(timeIntervalSinceNow: -60))
        let work = PhotoArrivalWork(sourceID: source, paths: queue.pending, catchUp: nil)
        let report = try await library.processPhotoArrivalWork(work, approvedRoot: access.url, accessValidation: access.validation)
        #expect(report?.imported == 1)
        #expect(try await library.photoArrivalQueue(sourceID: source)?.pending.isEmpty == true)
        #expect(try await library.snapshot().photos.first?.contentDigest == FileDigest.sha256(of: file))
        withExtendedLifetime(access) {}
    }

}
#endif
