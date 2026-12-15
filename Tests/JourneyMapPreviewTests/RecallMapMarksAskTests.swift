import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

/// The day map's photo dots and arrows are laid out for the camera the map opens on, even when
/// SwiftUI drops a second change of the request within one frame.
@MainActor
struct RecallMapMarksAskTests {
    private func request(latitudeSpan: Double = 0.1) throws -> RecallMapMarksRequest {
        let projection = try #require(RecallMapProjection.make(latitude: 10.05, longitude: 20.05,
            latitudeSpan: latitudeSpan, longitudeSpan: latitudeSpan, width: 900, height: 600))
        let photo = TripPhotoMoment(photoID: UUID(), time: Date(timeIntervalSince1970: 1_530_000_000),
            coordinate: try GeoCoordinate(latitude: 10.05, longitude: 20.05), locationBasis: .embedded,
            clockRevisionID: nil, locationRevisionID: nil)
        let line = try (0..<40).map { try GeoCoordinate(latitude: 10.03 + Double($0) * 0.001, longitude: 20.03 + Double($0) * 0.001) }
        return RecallMapMarksRequest(projection: projection,
            cluster: RecallMapClusterRequest(photos: [photo], projection: projection, key: "day"),
            direction: RecallMapDirectionRequest(paths: [.init(id: "walk", dayKey: "day", geometry: line)],
                projection: projection, enabled: true, selectedDay: "day"))
    }

    /// Waits until no layout is left to run, including one a layout started for a newer ask.
    private func settle(_ ask: RecallMapMarksAsk) async {
        while let running = ask.running {
            await running.value
            if ask.running == running { return }
        }
    }

    @Test func theOpeningCameraLaysOutPhotosAndArrows() throws {
        let marks = try request().layOut(after: RecallMapMarksRequest(), cells: .init())
        guard case .laidOut(let photos) = marks.photos else { Issue.record("photos not laid out"); return }
        guard case .laidOut(let arrows) = marks.arrows else { Issue.record("arrows not laid out"); return }
        #expect(!photos.groups.isEmpty)
        #expect(!arrows.isEmpty)
    }

    @Test func aRequestChangedDuringItsLayoutIsLaidOutToo() async throws {
        let first = try request(), second = try request(latitudeSpan: 0.4)
        #expect(first != second)
        let ask = RecallMapMarksAsk()
        var laidOut: [RecallMapMarksRequest] = []
        var asked = false
        // The second request arrives while the first is laid out; the first's layout is cancelled
        // and the second is laid out once.
        ask.ask(first) { next in
            laidOut.append(next)
            if next == first, !asked {
                asked = true
                ask.ask(second) { laidOut.append($0) }
            }
        }
        await settle(ask)
        #expect(laidOut == [first, second])
    }

    @Test func aRequestAskedAfterTheLayoutFinishedIsLaidOut() async throws {
        let first = try request(), second = try request(latitudeSpan: 0.4)
        let ask = RecallMapMarksAsk()
        var laidOut: [RecallMapMarksRequest] = []
        ask.ask(first) { laidOut.append($0) }
        await settle(ask)
        #expect(laidOut == [first])
        // The drawing that asks for the next camera comes only after the first layout finished, the
        // case a dropped `task(id:)` change left with no layout at all.
        ask.ask(second) { laidOut.append($0) }
        await settle(ask)
        #expect(laidOut == [first, second])
    }

    @Test func goingBackToAFinishedRequestDuringAnotherLayoutLaysItOutAgain() async throws {
        let first = try request(), second = try request(latitudeSpan: 0.4)
        let ask = RecallMapMarksAsk()
        var laidOut: [RecallMapMarksRequest] = []
        ask.ask(first) { laidOut.append($0) }
        await settle(ask)
        // Day 1, day 2, day 1 again before day 2's layout finished: the map cleared day 1's marks
        // when it left, so day 1 is laid out again rather than counted as done.
        var wentBack = false
        ask.ask(second) { next in
            laidOut.append(next)
            if !wentBack {
                wentBack = true
                ask.ask(first) { laidOut.append($0) }
            }
        }
        await settle(ask)
        #expect(laidOut == [first, second, first])
    }

    @Test func aFinishedRequestAskedAgainAfterStoppingIsLaidOutAgain() async throws {
        let first = try request()
        let ask = RecallMapMarksAsk()
        var count = 0
        ask.ask(first) { _ in count += 1 }
        await settle(ask)
        ask.stop()
        ask.ask(first) { _ in count += 1 }
        await settle(ask)
        #expect(count == 2)
    }

    @Test func redrawingWithTheSameRequestStartsNoSecondLayout() async throws {
        let first = try request()
        let ask = RecallMapMarksAsk()
        var started = 0, running = 0, mostRunning = 0
        let layOut: @MainActor (RecallMapMarksRequest) async -> Void = { _ in
            started += 1; running += 1; mostRunning = max(mostRunning, running)
            await Task.yield()
            running -= 1
        }
        for _ in 0..<5 { ask.ask(first, layOut: layOut) }
        await settle(ask)
        ask.ask(first, layOut: layOut)
        await settle(ask)
        #expect(started == 1)
        #expect(mostRunning == 1)
    }

    @Test func stoppingCancelsTheLayoutAndTheNextAskStartsAgain() async throws {
        let first = try request()
        let ask = RecallMapMarksAsk()
        var cancelled = false, finished = 0
        ask.ask(first) { _ in
            ask.stop()
            cancelled = Task.isCancelled
        }
        await settle(ask)
        #expect(ask.running == nil)
        #expect(cancelled)
        // Back on screen with the same request: it is laid out, since the stopped layout never finished.
        ask.ask(first) { _ in finished += 1 }
        await settle(ask)
        #expect(finished == 1)
    }

    @Test func pausingCancelsAndAnUnchangedRequestIsLaidOutOnce() async throws {
        let first = try request()
        let ask = RecallMapMarksAsk()
        var count = 0
        ask.ask(first) { _ in count += 1 }
        await settle(ask)
        ask.ask(nil) { _ in count += 1 }
        #expect(ask.running == nil)
        #expect(count == 1)
    }
}
