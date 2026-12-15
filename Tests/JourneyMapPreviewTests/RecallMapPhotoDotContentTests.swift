import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The day map's photo dots are circles sized in metres: they keep one radius across two of the map's
/// zoom steps, so MapKit remakes them at every other step, and still look about 5 points wide.
@MainActor
struct RecallMapPhotoDotContentTests {
    private func photo(_ latitude: Double, _ longitude: Double, minute: Double = 0) throws -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: Date(timeIntervalSince1970: 1_530_000_000 + minute * 60),
            coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), locationBasis: .embedded,
            clockRevisionID: nil, locationRevisionID: nil)
    }

    /// A zoom sweep through the projection's own steps, out and back in.
    private func sweep(height: Double) -> [RecallMapProjection] {
        var shown: [RecallMapProjection] = [], previous: RecallMapProjection?
        let spans = stride(from: 0.0, through: 4.0, by: 0.01).map { 0.005 * pow(2, $0) }
        for span in spans + spans.reversed() {
            guard let next = RecallMapProjection.make(latitude: 10, longitude: 20, latitudeSpan: span, longitudeSpan: span * 1.5,
                width: height * 1.5, height: height, previous: previous) else { continue }
            shown.append(next); previous = next
        }
        return shown
    }

    @Test(arguments: [600.0, 713.0, 1080.0])
    func dotsAreRemadeAtEveryOtherZoomStepAndKeepTheirSize(height: Double) throws {
        let projections = sweep(height: height)
        var steps = 0, remade = 0
        for (before, after) in zip(projections, projections.dropFirst()) {
            if before.metresPerPoint != after.metresPerPoint { steps += 1 }
            let a = try #require(RecallMapPhotoDotContent.dotScale(metresPerPoint: before.metresPerPoint))
            let b = try #require(RecallMapPhotoDotContent.dotScale(metresPerPoint: after.metresPerPoint))
            if a != b { remade += 1 }
        }
        for projection in projections {
            let scale = try #require(RecallMapPhotoDotContent.dotScale(metresPerPoint: projection.metresPerPoint))
            // On screen at the zoom step shown: 2.5 points, within a fifth.
            let points = RecallMapPhotoDotContent.radiusPoints * scale / projection.metresPerPoint
            #expect(points > 2.05 && points < 3.0, "radius \(points) pt")
        }
        // Before: a new radius, so every dot made anew, at each of the steps.
        #expect(steps >= 30)
        #expect(remade * 2 <= steps + 2, "remade \(remade) of \(steps) steps")
    }

    @Test func aZoomStepWithinThePairKeepsEveryDot() throws {
        let photos = try (0..<50).map { try photo(10 + Double($0) * 0.0004, 20 + Double($0 % 7) * 0.0004) }
        let group = RecallPhotoCluster(id: "g", coordinate: photos[0].coordinate!, photos: photos)
        let window = RecallMapWindow(latitude: 10, longitude: 20, latitudeSpan: 1, longitudeSpan: 1)
        let base = try #require(RecallMapPhotoDotContent.dotScale(metresPerPoint: 3))
        // The two quarter steps that share the scale `base`.
        let pair = [base * pow(2, -0.125), base * pow(2, 0.125)]
        let made = pair.map { RecallMapPhotoDotContent([group], skipping: [], window: window, metresPerPoint: $0, satellite: false) { _ in 1 } }
        #expect(!made[0].dots.isEmpty)
        #expect(made[0] == made[1])
        // The next step out makes them anew.
        let next = RecallMapPhotoDotContent([group], skipping: [], window: window, metresPerPoint: base * pow(2, 0.375), satellite: false) { _ in 1 }
        #expect(next != made[0])
    }

    @Test func theSamePhotosGroupedAnotherWayGiveTheSameDots() throws {
        // Several photos to a screen point, the groups split another way at the next zoom step.
        let photos = try (0..<60).map { try photo(10 + Double($0 / 3) * 0.0004, 20, minute: Double(($0 * 37) % 60)) }
        let window = RecallMapWindow(latitude: 10, longitude: 20, latitudeSpan: 1, longitudeSpan: 1)
        let one = [RecallPhotoCluster(id: "all", coordinate: photos[0].coordinate!, photos: photos)]
        let split = [RecallPhotoCluster(id: "b", coordinate: photos[30].coordinate!, photos: Array(photos[30...]).reversed()),
                     RecallPhotoCluster(id: "a", coordinate: photos[0].coordinate!, photos: Array(photos[..<30]).reversed())]
        let a = RecallMapPhotoDotContent(one, skipping: [], window: window, metresPerPoint: 3, satellite: false) { _ in 1 }
        let b = RecallMapPhotoDotContent(split, skipping: [], window: window, metresPerPoint: 3, satellite: false) { _ in 1 }
        #expect(a.dots.count == 20)
        #expect(a == b)
    }

    @Test func dotsSkipOpenedPhotosShareAPointAndStopAtTheLimit() throws {
        let window = RecallMapWindow(latitude: 10, longitude: 20, latitudeSpan: 1, longitudeSpan: 1)
        let near = try [photo(10, 20, minute: 1), photo(10, 20, minute: 2)]
        let far = try photo(10.01, 20.01, minute: 3)
        let outside = try photo(11.5, 20)
        let estimated = RecallPhotoCluster(id: RecallMapClusterRequest.estimatedPrefix + "e", coordinate: far.coordinate!, photos: [far])
        let content = RecallMapPhotoDotContent([RecallPhotoCluster(id: "g", coordinate: near[0].coordinate!, photos: near + [outside]), estimated],
            skipping: [], window: window, metresPerPoint: 2, satellite: false) { _ in 3 }
        #expect(content.dots.map(\.id) == [near[0].id, far.id])
        #expect(content.dots.map(\.estimated) == [false, true])
        #expect(content.dots.allSatisfy { $0.dayNumber == 3 })
        let skipped = RecallMapPhotoDotContent([RecallPhotoCluster(id: "g", coordinate: near[0].coordinate!, photos: near)],
            skipping: [near[0].id], window: window, metresPerPoint: 2, satellite: false) { _ in 3 }
        #expect(skipped.dots.map(\.id) == [near[1].id])

        let many = try (0..<800).map { try photo(9.8 + Double($0) * 0.0005, 20) }
        let capped = RecallMapPhotoDotContent([RecallPhotoCluster(id: "m", coordinate: many[0].coordinate!, photos: many)],
            skipping: [], window: window, metresPerPoint: 2, satellite: false) { _ in 1 }
        #expect(capped.dots.count == RecallMapPhotoDotContent.limit)
    }
}
