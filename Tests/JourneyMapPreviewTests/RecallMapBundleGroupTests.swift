import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

/// The day map groups its photos as the itinerary's bundles: a place is one icon, a walk spreads, every
/// bend keeps an icon, and a pan keeps every group. Synthetic positions only.
struct RecallMapBundleGroupTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    /// A point `north` and `east` metres from a fixed synthetic origin.
    private static func at(_ north: Double, _ east: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: 10 + north / 111_320, longitude: 20 + east / (111_320 * cos(10 * .pi / 180)))
    }
    private static func photo(_ minute: Double, _ north: Double, _ east: Double) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(minute * 60), coordinate: at(north, east),
            locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    /// Three zooms over the same place, about 25, 3 and 0.8 m a point on a 900 × 700 map.
    private static let spans = [0.16, 0.02, 0.005]
    private static func projection(_ span: Double, north: Double = 300, east: Double = 300) throws -> RecallMapProjection {
        let centre = at(north, east)
        return try #require(RecallMapProjection.make(latitude: centre.latitude, longitude: centre.longitude, latitudeSpan: span,
            longitudeSpan: span * 900 / 700, width: 900, height: 700))
    }
    private func groups(_ photos: [TripPhotoMoment], bundles: [RecallPhotoClustering.Bundle], projection: RecallMapProjection,
                        accuracy: [UUID: Double] = [:], lines: [[GeoCoordinate]] = []) throws -> [RecallPhotoCluster] {
        try RecallMapClusterRequest(photos: photos, projection: projection, key: "day", lines: lines,
            bundles: .init(bundles: bundles, recorded: [:], accuracy: accuracy)).groups().groups
    }
    private func everyPhotoOnce(_ groups: [RecallPhotoCluster], _ photos: [TripPhotoMoment]) -> Bool {
        let ids = groups.flatMap(\.photos).map(\.id)
        return ids.count == photos.count && Set(ids) == Set(photos.map(\.id))
    }

    @Test func aBundleAtOnePlaceIsOneIconAtEveryZoom() throws {
        // An observation deck: fixes jump up to 200 m off and straight back.
        let photos: [TripPhotoMoment] = (0..<12).map { (index: Int) -> TripPhotoMoment in
            let away = index % 3 == 1
            let north: Double = away ? 200 : Double(index % 2) * 8
            return Self.photo(Double(index) * 3, north, away ? -150 : 0)
        }
        var accuracy: [UUID: Double] = [:]
        for photo in photos { accuracy[photo.id] = 40 }
        let bundle = RecallPhotoClustering.Bundle(id: "app:deck", photoIDs: photos.map(\.id))
        // A drawn line that goes out to each stray fix: no turn takes a photo out of the place.
        let line = photos.compactMap(\.coordinate)
        for span in Self.spans {
            let shown = try groups(photos, bundles: [bundle], projection: Self.projection(span, north: 0, east: 0), accuracy: accuracy, lines: [line])
            #expect(shown.count == 1)
            #expect(shown.first?.id == "app:deck")
            #expect(photos.contains { $0.coordinate == shown.first?.coordinate })
            #expect(everyPhotoOnce(shown, photos))
        }
    }

    /// A walk round a 400 m square plaza, a photo every 25 m, with a sharp fix.
    private static func plaza() -> [TripPhotoMoment] {
        (0..<64).map { step in
            let along = Double(step) * 25, side = Int(along / 400) % 4, rest = along.truncatingRemainder(dividingBy: 400)
            let (north, east): (Double, Double) = switch side {
            case 0: (0, rest)
            case 1: (rest, 400)
            case 2: (400, 400 - rest)
            default: (400 - rest, 0)
            }
            return photo(Double(step), north + 100, east + 100)
        }
    }

    @Test func anOpenPlazaSpreadsUpCloseAndIsOneIconFarOut() throws {
        let photos = Self.plaza()
        let bundle = RecallPhotoClustering.Bundle(id: "owner:plaza", photoIDs: photos.map(\.id))
        let far = try groups(photos, bundles: [bundle], projection: Self.projection(0.16))
        // 400 m is some 16 points at this zoom: one place.
        #expect(far.count == 1 && everyPhotoOnce(far, photos))
        let close = try groups(photos, bundles: [bundle], projection: Self.projection(0.005))
        #expect(close.count >= 8 && everyPhotoOnce(close, photos))
        // The groups are the bundle's parts, each standing at one of its own photos.
        #expect(close.allSatisfy { group in group.id.hasPrefix("owner:plaza") || group.id.hasPrefix(RecallMapClusterRequest.bundlePrefix) })
        #expect(close.allSatisfy { group in group.photos.contains { $0.coordinate == group.coordinate } || group.id.contains(":turn:") })
        // The owner's 한 곳으로 모으기 makes it one icon up close too.
        let gathered = RecallPhotoClustering.Bundle(id: "owner:plaza", photoIDs: photos.map(\.id), shape: .collapsed)
        #expect(try groups(photos, bundles: [gathered], projection: Self.projection(0.005)).count == 1)
    }

    @Test func aPanKeepsEveryGroupAndItsName() throws {
        let photos = Self.plaza()
        let bundle = RecallPhotoClustering.Bundle(id: "owner:plaza", photoIDs: photos.map(\.id))
        for span in Self.spans {
            let here = try groups(photos, bundles: [bundle], projection: Self.projection(span))
            let panned = try groups(photos, bundles: [bundle], projection: Self.projection(span, north: 330, east: 260))
            let keep = Set(here.map(\.id)).intersection(panned.map(\.id))
            // Bundle groups do not follow the camera: the same ids at the same places.
            #expect(here.filter { !$0.id.contains(":turn:") }.map(\.id).allSatisfy(keep.contains))
            for group in here where keep.contains(group.id) {
                #expect(panned.first { $0.id == group.id }?.coordinate == group.coordinate)
            }
        }
    }

    /// Asserts that a group's icon stands within the reach of each bend, at each zoom.
    private func everyBendHasAnIcon(_ photos: [TripPhotoMoment], bends: [GeoCoordinate]) throws {
        let bundle = RecallPhotoClustering.Bundle(id: "app:walk", photoIDs: photos.map(\.id))
        let line = photos.compactMap(\.coordinate)
        for span in Self.spans {
            let projection = try Self.projection(span)
            let shown = try groups(photos, bundles: [bundle], projection: projection, lines: [line])
            #expect(everyPhotoOnce(shown, photos))
            for bend in bends {
                let nearest = shown.map { GeoMath.distance($0.coordinate, bend) / projection.metresPerPoint }.min() ?? .infinity
                // An icon at the bend, or the icon the whole walk merged into at a zoom that shows it as a dot.
                #expect(nearest <= RecallPhotoAnchors.reachPoints || shown.count == 1, "span \(span): \(nearest) pt")
            }
        }
    }

    @Test func anLShapedWalkKeepsAnIconAtItsCorner() throws {
        // 800 m east, then 800 m north, a photo every 40 m.
        let east = (0...20).map { Self.photo(Double($0), 0, Double($0) * 40) }
        let north = (1...20).map { Self.photo(21 + Double($0), Double($0) * 40, 800) }
        try everyBendHasAnIcon(east + north, bends: [Self.at(0, 800)])
    }

    @Test func aZigZagKeepsAnIconAtEveryBend() throws {
        // Four legs of about 1 km, north-east and south-east by turns, a photo every 50 m.
        var photos: [TripPhotoMoment] = [], bends: [GeoCoordinate] = []
        var north = 0.0, east = 0.0, minute = 0.0
        for leg in 0..<4 {
            for _ in 0..<20 {
                photos.append(Self.photo(minute, north, east))
                minute += 1; east += 35; north += leg % 2 == 0 ? 35 : -35
            }
            if leg < 3 { bends.append(Self.at(north, east)) }
        }
        photos.append(Self.photo(minute, north, east))
        try everyBendHasAnIcon(photos, bends: bends)
    }

    @Test func photosOutsideEveryBundleAreStillGrouped() throws {
        let photos = Self.plaza()
        let stray = [Self.photo(200, 2_000, 2_000), Self.photo(201, 2_001, 2_002)]
        let bundle = RecallPhotoClustering.Bundle(id: "owner:plaza", photoIDs: photos.map(\.id))
        let shown = try groups(photos + stray, bundles: [bundle], projection: Self.projection(0.02, north: 1_000, east: 1_000))
        #expect(everyPhotoOnce(shown, photos + stray))
    }

    @Test func anOpenedGroupFansOutPhotosThatShareAPlace() {
        let place = Self.at(0, 0)
        var photos: [(id: UUID, coordinate: GeoCoordinate)] = []
        for _ in 0..<6 { photos.append((id: UUID(), coordinate: place)) }
        photos.append((id: UUID(), coordinate: Self.at(0, 500)))
        let clusters = RecallMapSpider.layout(photos, metresPerPoint: 1).clusters
        #expect(clusters.count == 2)
        let fan = clusters.first { $0.items.count == 6 }
        #expect(fan?.centre == place)
        // No two icons of the fan cover each other; each line runs from the photo's own place.
        let icons: [CGPoint] = fan?.items.map { $0.icon } ?? []
        var closest = Double.infinity
        for first in icons.indices {
            for second in icons.indices where second > first {
                closest = min(closest, Double(hypot(icons[first].x - icons[second].x, icons[first].y - icons[second].y)))
            }
        }
        #expect(closest >= 32)
        #expect(fan?.items.allSatisfy { $0.own == .zero } == true)
        #expect(clusters.first { $0.items.count == 1 }?.items.first?.icon == .zero)
    }

    @Test func anOpenedWalkStandsEachPhotoAtItsOwnPlaceWithinTheIconBudget() {
        // 200 photos 3 m apart along a 600 m walk, opened at 1 m a point: a few points apart on screen.
        let walk = (0..<200).map { (id: UUID(), coordinate: Self.at(0, Double($0) * 3)) }
        let layout = RecallMapSpider.layout(walk, metresPerPoint: 1)
        let icons = layout.clusters.flatMap(\.items)
        #expect(icons.count <= RecallMapSpider.iconLimit && layout.iconIDs.count == icons.count)
        // The first and the last photo always have an icon.
        #expect(layout.iconIDs.contains(walk[0].id) && layout.iconIDs.contains(walk[199].id))
        // No photo is moved off its own place: nothing shares a spot, so no ring is made.
        #expect(layout.clusters.allSatisfy { $0.items.count == 1 && $0.items[0].icon == .zero })
        // A summit of 150 photos at one spot: one ring of at most `ringLimit` icons, never wider than the map.
        let summit = (0..<150).map { _ in (id: UUID(), coordinate: Self.at(100, 100)) }
        let rings = RecallMapSpider.layout(summit, metresPerPoint: 1).clusters
        #expect(rings.count == 1 && rings[0].items.count == RecallMapSpider.ringLimit && rings[0].reach < 120)
    }

    @Test func theWholeTripMapOffersNoPhotoDots() {
        #expect(!RecallMapPhotoDisplay.offered(overview: true).contains(.groupsAndDots))
        #expect(RecallMapPhotoDisplay.offered(overview: false) == RecallMapPhotoDisplay.allCases)
        #expect(RecallMapPhotoDisplay.groupsAndDots.shown(overview: true) == .groups)
        #expect(RecallMapPhotoDisplay.groupsAndDots.shown(overview: false) == .groupsAndDots)
    }

    @Test func theStoredDisplayChoiceReadsEarlierValues() {
        #expect(RecallMapPhotoDisplay(stored: "dots") == .groupsAndDots)
        #expect(RecallMapPhotoDisplay(stored: nil) == .groupsAndDots)
        #expect(RecallMapPhotoDisplay(stored: "thumbnails") == .thumbnails)
        #expect(RecallMapPhotoDisplay(stored: "hidden") == .hidden)
        #expect(RecallMapPhotoDisplay(stored: "groups") == .groups)
        #expect(RecallMapPhotoDisplay.groupsAndDots.showsDots && !RecallMapPhotoDisplay.groups.showsDots)
    }
}
