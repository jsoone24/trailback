import Testing
import Foundation
@testable import Journey
@testable import JourneyCore

/// Where the drawn line turns at a photo the map shows an icon, at a zoom where the photo shares its
/// grid cell with photos taken elsewhere. Synthetic coordinates only.
struct RecallMapTurnIconTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: latitude, longitude: longitude)
    }
    private static func photo(_ latitude: Double, _ longitude: Double, minutes: Double) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(minutes * 60), coordinate: point(latitude, longitude),
            locationBasis: .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }
    /// About 26 m a point on a 900 × 700 map: a grid cell is some 60 pt, about 1.7 km.
    private static func projection() throws -> RecallMapProjection {
        try #require(RecallMapProjection.make(latitude: 10.008, longitude: 20.0, latitudeSpan: 0.16, longitudeSpan: 0.2, width: 900, height: 700))
    }

    /// A spur: a photo at the junction in the morning (J), and in the afternoon a walk from A out to
    /// the tip T (two photos there in a row) and back to B. J and T share a cell; A and B share another.
    private struct Spur {
        let junction = RecallMapTurnIconTests.photo(10.001, 20.001, minutes: 9 * 60)
        let a = RecallMapTurnIconTests.photo(10.0005, 19.99, minutes: 13 * 60 + 5)
        let tip = RecallMapTurnIconTests.photo(10.0105, 20.0045, minutes: 13 * 60 + 7)
        let again = RecallMapTurnIconTests.photo(10.01052, 20.00452, minutes: 13 * 60 + 7.2)
        let b = RecallMapTurnIconTests.photo(10.0, 19.985, minutes: 13 * 60 + 13)
        var photos: [TripPhotoMoment] { [junction, a, tip, again, b] }
        var line: [GeoCoordinate] { [a, tip, again, b].compactMap(\.coordinate) }
    }

    private func groups(_ photos: [TripPhotoMoment], estimated: Set<UUID> = [], lines: [[GeoCoordinate]]) throws -> [RecallPhotoCluster] {
        try RecallMapClusterRequest(photos: photos, estimated: estimated, projection: Self.projection(), key: "day", lines: lines).groups().groups
    }
    private func everyPhotoOnce(_ groups: [RecallPhotoCluster], _ photos: [TripPhotoMoment]) -> Bool {
        let ids = groups.flatMap(\.photos).map(\.id)
        return ids.count == photos.count && Set(ids) == Set(photos.map(\.id))
    }

    @Test func theTipOfASpurGetsItsOwnIconAndTheJunctionKeepsItsOwn() throws {
        let spur = Spur()
        // Without the line the tip is hidden in the junction's group, whose icon is some 40 pt away.
        let plain = try groups(spur.photos, lines: [])
        let shared = try #require(plain.first { $0.photos.contains { $0.id == spur.tip.id } })
        #expect(shared.photos.contains { $0.id == spur.junction.id } && shared.coordinate == spur.junction.coordinate)

        let shown = try groups(spur.photos, lines: [spur.line])
        let tip = try #require(shown.first { $0.photos.contains { $0.id == spur.tip.id } })
        #expect(tip.coordinate == spur.tip.coordinate)
        #expect(Set(tip.photos.map(\.id)) == [spur.tip.id, spur.again.id])
        #expect(tip.id.contains(":turn:\(spur.tip.id.uuidString)") && !tip.id.hasPrefix(RecallMapClusterRequest.estimatedPrefix))
        let junction = try #require(shown.first { $0.photos.contains { $0.id == spur.junction.id } })
        #expect(junction.id == shared.id && junction.coordinate == spur.junction.coordinate)
        #expect(everyPhotoOnce(shown, spur.photos))
        // The same camera and lines name the same groups.
        #expect(try groups(spur.photos, lines: [spur.line]) == shown)
    }

    @Test func aStraightLineThroughThePhotoAddsNoGroup() throws {
        let spur = Spur()
        // B carries on past T the way A came: the line does not turn there.
        let beyond = Self.photo(10.0205, 20.019, minutes: 13 * 60 + 13)
        let photos = [spur.junction, spur.a, spur.tip, spur.again, beyond]
        let straight = [spur.a, spur.tip, spur.again, beyond].compactMap(\.coordinate)
        #expect(try groups(photos, lines: [straight]) == groups(photos, lines: []))
    }

    @Test func anEstimatedTipBetweenMeasuredPhotosIsStillSplit() throws {
        let spur = Spur()
        // Another estimated photo at the junction, earlier, so the estimated group stands there.
        let earlier = Self.photo(10.001, 20.001, minutes: 8 * 60)
        let photos = spur.photos + [earlier]
        let shown = try groups(photos, estimated: [spur.tip.id, spur.again.id, earlier.id], lines: [spur.line])
        let tip = try #require(shown.first { $0.photos.contains { $0.id == spur.tip.id } })
        #expect(tip.coordinate == spur.tip.coordinate && tip.id.hasPrefix(RecallMapClusterRequest.estimatedPrefix + "0") && tip.id.contains(":turn:"))
        // A dashed pin never takes a measured photo, nor the reverse.
        #expect(tip.photos.allSatisfy { [spur.tip.id, spur.again.id].contains($0.id) })
        #expect(try #require(shown.first { $0.photos.contains { $0.id == earlier.id } }).coordinate == earlier.coordinate)
        #expect(everyPhotoOnce(shown, photos))
    }

    @Test func aTurnDrawnOnlyByARecordedTrackSplitsNothing() throws {
        let spur = Spur()
        let track = RecallMapClusterRequest.turnLines([(start: Self.start, geometry: spur.line, recorded: true)])
        #expect(track.isEmpty)
        #expect(try groups(spur.photos, lines: track) == groups(spur.photos, lines: []))
        // The same line drawn as a photo link or a road does split: at the tip, and at its end B,
        // which shares A's cell some 55 pt from it.
        let drawn = RecallMapClusterRequest.turnLines([(start: Self.start, geometry: spur.line, recorded: false)])
        #expect(try groups(spur.photos, lines: drawn).count == groups(spur.photos, lines: []).count + 2)
    }

    @Test func aCornerGetsAnIconOnlyWhenNoneStandsNearIt() throws {
        let spur = Spur()
        // An L: from A east to the corner C beside the junction's cell, then north. 90° at C.
        let c = Self.photo(10.0105, 20.0045, minutes: 13 * 60 + 7)
        let north = Self.photo(10.03, 20.0045, minutes: 13 * 60 + 20)
        let line = [spur.a, c, north].compactMap(\.coordinate)
        let photos = [spur.junction, spur.a, c, north]
        let alone = try groups(photos, lines: [line])
        #expect(try #require(alone.first { $0.photos.contains { $0.id == c.id } }).coordinate == c.coordinate)
        #expect(everyPhotoOnce(alone, photos))
        // With the junction photo itself within a few points of C, its icon stands at the corner.
        let near = Self.photo(10.0103, 20.0047, minutes: 9 * 60)
        let covered = [near, spur.a, c, north]
        #expect(try groups(covered, lines: [line]) == groups(covered, lines: []))
    }

    @Test func theFarEndOfALineGetsItsOwnIcon() throws {
        let spur = Spur()
        // An L from A east to a bend that is no photo, then north to the end E, some 40 pt from the
        // junction photo taken earlier in E's cell.
        let bend = Self.point(10.0005, 20.0045)
        let line = [spur.a.coordinate!, bend, spur.tip.coordinate!]
        let photos = [spur.junction, spur.a, spur.tip]
        let plain = try groups(photos, lines: [])
        #expect(try #require(plain.first { $0.photos.contains { $0.id == spur.tip.id } }).coordinate == spur.junction.coordinate)
        let shown = try groups(photos, lines: [line])
        let end = try #require(shown.first { $0.photos.contains { $0.id == spur.tip.id } })
        #expect(end.coordinate == spur.tip.coordinate && end.photos.map(\.id) == [spur.tip.id] && end.id.contains(":turn:"))
        #expect(everyPhotoOnce(shown, photos))
    }

    @Test func aTipBesideAnotherGroupsIconJoinsIt() throws {
        let spur = Spur()
        let projection = try Self.projection()
        let point = projection.metresPerPoint / 111_320
        // The tip moved up to 3 pt below the top of the junction's cell, and a photo taken earlier
        // 3 pt above it, in the next cell: that cell's icon stands 6 pt from the tip.
        let plain = try groups(spur.photos, lines: [])
        let shared = try #require(plain.first { $0.photos.contains { $0.id == spur.tip.id } })
        let cell = try #require(Double(shared.id.split(separator: ":")[0]))
        let top = (floor((spur.tip.coordinate!.latitude + 90) / cell) + 1) * cell - 90
        let tip = Self.photo(top - 3 * point, 20.0045, minutes: 13 * 60 + 7)
        let across = Self.photo(top + 3 * point, 20.0045, minutes: 12 * 60)
        let photos = [spur.junction, spur.a, tip, spur.b, across]
        let line = [spur.a, tip, spur.b].compactMap(\.coordinate)
        let before = try groups(photos, lines: [])
        #expect(try #require(before.first { $0.photos.contains { $0.id == tip.id } }).coordinate == spur.junction.coordinate)
        #expect(try #require(before.first { $0.photos.contains { $0.id == across.id } }).coordinate == across.coordinate)
        let shown = try groups(photos, lines: [line])
        // The tip opens with the icon beside it, and no second icon stands within 12 pt.
        let opened = try #require(shown.first { $0.photos.contains { $0.id == tip.id } })
        #expect(opened.coordinate == across.coordinate && opened.photos.contains { $0.id == across.id })
        let close = shown.filter { GeoMath.distance($0.coordinate, tip.coordinate!) / projection.metresPerPoint <= RecallPhotoAnchors.reachPoints }
        #expect(close.count == 1)
        #expect(everyPhotoOnce(shown, photos))
    }
}
