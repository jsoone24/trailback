import Testing
import Foundation
@testable import JourneyCore

struct PhotoArrivalQuietGateTests {
    let wall = Date(timeIntervalSince1970: 1_781_561_600)

    @Test func wallClockJumpCannotSkipMonotonicQuietTimeAndWorkIsBounded() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Quiet gate")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: (0..<12).map { "\($0).jpg" }, now: wall)
        var gate = PhotoArrivalQuietGate()
        let tick = ContinuousClock.now, jumped = wall.addingTimeInterval(86_400)
        #expect(gate.ready(in: queue, now: jumped, instant: tick) == nil)
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(14))) == nil)
        let selected = gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(15)))
        let work = try #require(selected)
        #expect(work.sourceID == source && work.catchUp == nil && work.paths == Array(queue.pending.prefix(8)))
        #expect(try await library.snapshot().photos.isEmpty)
    }

    @Test func retryAndNewEventEachRestartTheirMonotonicWait() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Retry clock")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        var queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: wall)
        var gate = PhotoArrivalQuietGate()
        let tick = ContinuousClock.now, jumped = wall.addingTimeInterval(86_400)
        #expect(gate.ready(in: queue, now: jumped, instant: tick) == nil)
        let selected = gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(15)))
        let first = try #require(selected)
        let pending = try #require(first.paths.first)
        _ = try await library.settlePhotoArrival(sourceID: source, relativePath: pending.relativePath, generation: pending.request.generation,
            retry: true, now: wall.addingTimeInterval(15))
        queue = try #require(try await library.photoArrivalQueue(sourceID: source))
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(15))) == nil)
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(29))) == nil)
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(30))) != nil)
        queue = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: ["a.jpg"], now: wall.addingTimeInterval(30))
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(30))) == nil)
        #expect(gate.ready(in: queue, now: jumped, instant: tick.advanced(by: .seconds(45))) != nil)
    }

    @Test func restartCatchupWaitsAgainAndRollbackOrChangedRootCannotRun() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Restart clock")
        _ = try await library.reference(folder: fixture.source, minimumAge: 0)
        let source = try #require(try await library.snapshot().sources.first?.id)
        let queue = try await library.preparePhotoArrivalRecovery(sourceID: source, now: wall)
        var gate = PhotoArrivalQuietGate()
        let tick = ContinuousClock.now
        #expect(gate.ready(in: queue, now: wall.addingTimeInterval(3600), instant: tick) == nil)
        #expect(gate.ready(in: queue, now: wall.addingTimeInterval(-3600), instant: tick.advanced(by: .seconds(15))) == nil)
        let selected = gate.ready(in: queue, now: wall.addingTimeInterval(15), instant: tick.advanced(by: .seconds(15)))
        let work = try #require(selected)
        #expect(work.catchUp == queue.catchUp && work.paths.isEmpty)
        let changed = try await library.enqueuePhotoArrivals(sourceID: source, relativePaths: [], rootChanged: true, now: wall)
        #expect(gate.ready(in: changed, now: wall.addingTimeInterval(3600), instant: tick.advanced(by: .seconds(3600))) == nil)
        var freshGate = PhotoArrivalQuietGate()
        #expect(freshGate.ready(in: queue, now: wall.addingTimeInterval(3600), instant: tick.advanced(by: .seconds(3600))) == nil)
    }
}
