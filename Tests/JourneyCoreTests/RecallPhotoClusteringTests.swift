import Foundation
import Testing
@testable import JourneyCore

struct RecallPhotoClusteringTests {
    func moment(_ latitude: Double, _ longitude: Double, day: Int = 0) throws -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(Double(day) * 86400),
            coordinate: try GeoCoordinate(latitude: latitude, longitude: longitude), locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    /// More bundles than are shaped on the calling thread: places and walks, some sharing a photo with
    /// the bundle before them.
    @Test func bundlesShapedSideBySideGroupAsInTurn() throws {
        var photos: [TripPhotoMoment] = [], bundles: [RecallPhotoClustering.Bundle] = []
        for place in 0..<150 {
            let walks = place % 3 == 0
            let members = try (0..<6).map { step -> TripPhotoMoment in
                let north = walks ? Double(step) * 0.004 : Double(step % 2) * 0.00005
                let east = walks && step >= 3 ? Double(step - 2) * 0.004 : 0
                return TripPhotoMoment(photoID: UUID(), time: TripTests.start.addingTimeInterval(Double(place * 6 + step) * 300),
                    coordinate: try GeoCoordinate(latitude: 10 + Double(place) * 0.02 + north, longitude: 20 + east),
                    locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
            }
            photos += members
            let shared = place % 5 == 4 ? [photos[photos.count - 7].id] : []
            bundles.append(.init(id: "b\(place)", photoIDs: shared + members.map(\.id)))
        }
        let inTurn = try RecallPhotoClustering.bundleGroups(bundles, photos: photos, metresPerPoint: 3, width: 1)
        let sideBySide = try RecallPhotoClustering.bundleGroups(bundles, photos: photos, metresPerPoint: 3, width: 4)
        #expect(inTurn.groups == sideBySide.groups && inTurn.collapsed == sideBySide.collapsed && inTurn.placed == sideBySide.placed)
        #expect(inTurn.groups.count > 150 && !inTurn.collapsed.isEmpty)
    }
    @Test func zoomSplitsRepresentativeGroupsAndCapsWithoutDroppingVisiblePhotos() throws {
        let photos = try (0..<300).map { try moment(10 + Double($0 % 20) * 0.001, 20 + Double($0 / 20) * 0.001) }
        let center = try GeoCoordinate(latitude: 10.01, longitude: 20.01)
        let wide = try RecallPhotoClustering.groups(photos, center: center, latitudeSpan: 20, longitudeSpan: 20, width: 800, height: 400)
        let close = try RecallPhotoClustering.groups(photos, center: center, latitudeSpan: 0.1, longitudeSpan: 0.1, width: 800, height: 400)
        #expect(close.count > wide.count)
        #expect(Set(close.flatMap(\.photos).map(\.id)) == Set(photos.map(\.id)))
        let capped = try RecallPhotoClustering.groups(photos, center: center, latitudeSpan: 0.1, longitudeSpan: 0.1, width: 800, height: 400, maximumClusters: 3)
        #expect(capped.count <= 3 && capped.flatMap(\.photos).count == photos.count)
    }
    @Test func cellsCountedSideBySideChooseTheSameGroupsAsOneAtATime() throws {
        // More photos than are counted on one thread, spread so the cell must grow several times.
        let photos = try (0..<10_000).map { try moment(10 + Double($0 % 100) * 0.0013, 20 + Double($0 / 100) * 0.0011) }
        let center = try GeoCoordinate(latitude: 10.06, longitude: 20.05)
        for maximum in [3, 40, 120] {
            let one = try RecallPhotoClustering.grid(photos, center: center, latitudeSpan: 0.2, longitudeSpan: 0.2, width: 800, height: 600,
                maximumClusters: maximum, workers: 1)
            let four = try RecallPhotoClustering.grid(photos, center: center, latitudeSpan: 0.2, longitudeSpan: 0.2, width: 800, height: 600,
                maximumClusters: maximum, workers: 4)
            #expect(one.cell == four.cell && one.groups == four.groups)
            #expect(one.groups.count <= maximum)
        }
    }
    @Test func wholeTripGroupsRetainDifferentDaysAtSamePlaceAndViewportWrapsDateline() throws {
        let a = try moment(0, 179.99), b = try moment(0, -179.99, day: 1), far = try moment(0, 0)
        let groups = try RecallPhotoClustering.groups([a,b,far], center: GeoCoordinate(latitude: 0, longitude: 180), latitudeSpan: 1, longitudeSpan: 1, width: 800, height: 400)
        #expect(Set(groups.flatMap(\.photos).map(\.id)) == Set([a.id,b.id]))
        let same = try moment(0, 179.99, day: 2)
        let combined = try RecallPhotoClustering.groups([a,same], center: GeoCoordinate(latitude: 0, longitude: 180), latitudeSpan: 1, longitudeSpan: 1, width: 800, height: 400)
        #expect(combined.count == 1 && combined[0].photos.count == 2)
    }
    @Test func groupsBesideTheScreenAreTheSameBeforeAndAfterAPan() throws {
        // A row of places a hundredth of a degree apart, grouped over a region four times the screen.
        let photos = try (0..<200).map { try moment(10, 20 + Double($0) * 0.01) }
        let center = try GeoCoordinate(latitude: 10, longitude: 21)
        func grid(screenAt longitude: Double) throws -> (cell: Double, groups: [RecallPhotoCluster]) {
            try RecallPhotoClustering.grid(photos, center: center, latitudeSpan: 2, longitudeSpan: 2, width: 12_800, height: 12_800,
                counting: RecallMapWindow(latitude: 10, longitude: longitude, latitudeSpan: 0.5, longitudeSpan: 0.5))
        }
        let before = try grid(screenAt: 20.8), after = try grid(screenAt: 21.1)
        #expect(before.cell == after.cell)
        #expect(before.groups == after.groups)
        // Every photo of the wider region is grouped, not only those on screen.
        #expect(before.groups.flatMap(\.photos).count == photos.count)
        #expect(before.groups.count > 100)
    }
    @Test func theCellInUseStaysWhileTheScreenHoldsAFewGroupsMoreThanTheLimit() throws {
        // A dense block and a sparse row beside it: the screen moves from the row onto the block.
        let dense = try (0..<400).map { try moment(10 + Double($0 % 20) * 0.002, 20 + Double($0 / 20) * 0.002) }
        let sparse = try (0..<20).map { try moment(10.02, 20.1 + Double($0) * 0.002) }
        let center = try GeoCoordinate(latitude: 10.02, longitude: 20.06)
        func grid(screenAt longitude: Double, span: Double, limit: Int, previous: Double?) throws -> (cell: Double, groups: [RecallPhotoCluster]) {
            try RecallPhotoClustering.grid(dense + sparse, center: center, latitudeSpan: 0.4, longitudeSpan: 0.4, width: 25_600, height: 25_600,
                maximumClusters: limit, counting: RecallMapWindow(latitude: 10.02, longitude: longitude, latitudeSpan: span, longitudeSpan: span),
                previousCell: previous)
        }
        let onRow = try grid(screenAt: 20.12, span: 0.04, limit: 100, previous: nil)
        // Over the block the fresh choice is a coarser cell, which renames every group.
        let fresh = try grid(screenAt: 20.02, span: 0.022, limit: 100, previous: nil)
        #expect(fresh.cell > onRow.cell)
        // With a few more groups than the limit on screen the cell in use holds, and so do the names.
        let counted = try grid(screenAt: 20.02, span: 0.022, limit: 500, previous: nil).groups.filter {
            RecallMapWindow(latitude: 10.02, longitude: 20.02, latitudeSpan: 0.022, longitudeSpan: 0.022).contains($0.coordinate)
        }.count
        #expect(counted > 100 && counted <= 150)
        let kept = try grid(screenAt: 20.02, span: 0.022, limit: 100, previous: onRow.cell)
        #expect(kept.cell == onRow.cell)
        #expect(Set(kept.groups.map(\.id)) == Set(onRow.groups.map(\.id)))
        // Far more than the limit, and it gives way.
        let crowded = try grid(screenAt: 20.02, span: 0.08, limit: 100, previous: onRow.cell)
        #expect(crowded.cell > onRow.cell)
        // A coarse cell is given up once the finer one fits the screen again.
        let back = try grid(screenAt: 20.12, span: 0.04, limit: 100, previous: fresh.cell)
        #expect(back.cell == onRow.cell)
        // A cell finer than the zoom allows is never kept.
        #expect(try grid(screenAt: 20.12, span: 0.04, limit: 100, previous: onRow.cell / 4).cell == onRow.cell)
    }
    @Test func aGroupFromSeveralDaysNamesThemOnThePin() throws {
        let trip = TravelTrip(id: UUID(), title: "열흘", start: TripTests.start, end: TripTests.start.addingTimeInterval(10 * 86400 - 1),
            timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let days = try TripRecallDay.days(for: trip)
        func label(_ offsets: [Int]) throws -> String? {
            try RecallPhotoClustering.dayLabel(offsets.map { try moment(10, 20, day: $0) }, days: days)
        }
        #expect(try label([2, 2]) == "3일차")
        #expect(try label([2, 3, 4]) == "3-5일차")
        #expect(try label([0, 3, 4]) == "1·4-5일차")
        #expect(try label([0, 2, 4, 6, 8]) == "1-9일차 중 5일")
        // Out of time order still finds every day.
        #expect(try label([4, 2, 3]) == "3-5일차")
        #expect(try RecallPhotoClustering.dayLabel([moment(10, 20, day: 20)], days: days) == nil)
    }
}
