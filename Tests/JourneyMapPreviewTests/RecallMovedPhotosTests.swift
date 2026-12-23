import Testing
import Foundation
import Observation
#if canImport(MapKit)
import MapKit
#endif
@testable import Journey
@testable import JourneyCore

/// A photo recorded on the wrong side of the way travelled is stood on the drawn road, and the map
/// shows where it was recorded while it is looked at. Synthetic coordinates only.
@MainActor
struct RecallMovedPhotosTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate {
        try! GeoCoordinate(latitude: latitude, longitude: longitude)
    }
    private static func photo(_ coordinate: GeoCoordinate?, minutes: Double = 0, basis: TripPhotoMoment.LocationBasis = .embedded, id: UUID = UUID()) -> TripPhotoMoment {
        TripPhotoMoment(photoID: id, time: start.addingTimeInterval(minutes * 60), coordinate: coordinate, locationBasis: basis,
            clockRevisionID: nil, locationRevisionID: nil)
    }
    private static func move(_ recorded: GeoCoordinate, _ placed: GeoCoordinate) -> RoadPositionAdjustment {
        RoadPositionAdjustment(observationID: UUID(), recorded: recorded, placed: placed)
    }
    private static func observation(_ photo: UUID, _ coordinate: GeoCoordinate, origin: TrackObservation.Origin = .photoGPS) -> TrackObservation {
        let kind = origin == .photoGPS ? "embeddedGPS" : "humanPlace"
        return TrackObservation(sourceID: UUID(), segmentID: "photos", timestamp: start, coordinate: coordinate, accuracyMeters: 10,
            origin: origin, sourcePath: "photos/\(photo.uuidString)/\(kind)")
    }
    /// About 31 m north of the record, as across a divided road.
    private static let recorded = point(10.0, 20.0), placed = point(10.00028, 20.0)

    @Test func theDisplayedPositionIsTheMoveWhenItHoldsAndTheRecordOtherwise() {
        let photo = Self.photo(Self.recorded), move = Self.move(Self.recorded, Self.placed)
        #expect(RecallPhotoDisplayPosition.coordinate(of: photo, adjustment: move) == Self.placed)
        // No move: where the photo records.
        #expect(RecallPhotoDisplayPosition.coordinate(of: photo, adjustment: nil) == Self.recorded)
        // The owner chose to keep the record.
        #expect(RecallPhotoDisplayPosition.coordinate(of: photo, adjustment: move, trusted: true) == Self.recorded)
        // The photo's position changed since the road was matched: the move belongs to another record.
        let elsewhere = Self.photo(Self.point(10.001, 20.001))
        #expect(RecallPhotoDisplayPosition.coordinate(of: elsewhere, adjustment: move) == elsewhere.coordinate)
        // The owner placed the photo, even at the very same spot.
        let byHand = Self.photo(Self.recorded, basis: .humanAnchor)
        #expect(RecallPhotoDisplayPosition.coordinate(of: byHand, adjustment: move) == Self.recorded)
        #expect(RecallPhotoDisplayPosition.current(move, for: Self.photo(nil)) == nil)
        // A move that goes nowhere is no move.
        #expect(RecallPhotoDisplayPosition.current(Self.move(Self.recorded, Self.recorded), for: photo) == nil)
    }

    @Test func onlyARoadThatIsDrawnMovesAPhotoAndOnlyItsOwnRecord() {
        let hop = UUID(), other = UUID(), a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let observations = [Self.observation(a, Self.recorded), Self.observation(b, Self.recorded), Self.observation(c, Self.recorded, origin: .humanPhotoPlace),
            Self.observation(d, Self.recorded)]
        let byID = Dictionary(uniqueKeysWithValues: observations.map { ($0.id, $0) })
        let track = TrackObservation(sourceID: UUID(), segmentID: "s", timestamp: Self.start, coordinate: Self.recorded, accuracyMeters: 5,
            origin: .recordedTrack, sourcePath: "track.gpx")
        let walked = Self.point(10.0001, 20.0)
        let moves: [UUID: [RoadMode: [UUID: GeoCoordinate]]] = [
            hop: [.driving: [observations[0].id: Self.placed, observations[2].id: Self.placed, track.id: Self.placed],
                  .walking: [observations[0].id: walked, observations[1].id: walked]],
            other: [.driving: [observations[3].id: Self.placed]],
        ]
        let all = byID.merging([track.id: track]) { first, _ in first }
        let found = RecallPhotoDisplayPosition.adjustments(drawn: [.init(movementID: hop, mode: .driving)], moves: moves, observations: all)
        // The driven road is the line drawn: its move of the photo's own record counts. The walked
        // match of the same hop, the hop with no drawn road, the place set by hand and the track do not.
        #expect(Array(found.keys) == [a])
        #expect(found[a]?.recorded == Self.recorded && found[a]?.placed == Self.placed && found[a]?.observationID == observations[0].id)
        // A record the owner trusts is not moved; nothing drawn moves nothing.
        #expect(RecallPhotoDisplayPosition.adjustments(drawn: [.init(movementID: hop, mode: .driving)], moves: moves, observations: all, trusted: [a]).isEmpty)
        #expect(RecallPhotoDisplayPosition.adjustments(drawn: [], moves: moves, observations: all).isEmpty)
        // Of two drawn roads that moved one photo, the first.
        let both = RecallPhotoDisplayPosition.adjustments(drawn: [.init(movementID: hop, mode: .walking), .init(movementID: hop, mode: .driving)],
            moves: moves, observations: all)
        #expect(both[a]?.placed == walked && both[b]?.placed == walked && both.count == 2)
    }

    @Test func theMapKeepsOnlyMovesThatHoldAndLeavesOtherPhotosAsTheyAre() {
        let moved = Self.photo(Self.recorded), plain = Self.photo(Self.point(10.01, 20.01), minutes: 5)
        let trusted = Self.photo(Self.recorded, minutes: 6), estimated = Self.photo(Self.recorded, minutes: 7)
        let stale = Self.photo(Self.point(10.02, 20.02), minutes: 8)
        let read = Dictionary(uniqueKeysWithValues: [moved, trusted, estimated, stale].map { ($0.id, Self.move(Self.recorded, Self.placed)) })
        let photos = [moved, plain, trusted, estimated, stale]
        let moves = RecallMovedPhotos(read, photos: photos, trusted: [trusted.id], estimated: [estimated.id])
        #expect(Set(moves.byPhoto.keys) == [moved.id])
        #expect(moves.coordinate(of: moved) == Self.placed)
        #expect(moves.displayed(moved).coordinate == Self.placed && moves.displayed(moved).id == moved.id && moves.displayed(moved).time == moved.time)
        // Every other photo is handed back untouched.
        for photo in [plain, trusted, estimated, stale] {
            #expect(moves.displayed(photo) == photo && moves.coordinate(of: photo) == photo.coordinate)
        }
        // The signature follows the moves: none, these, and others are three different keys.
        let none = RecallMovedPhotos([:], photos: photos)
        #expect(none == .none && none.signature == 0 && moves.signature != 0)
        #expect(RecallMovedPhotos(read, photos: photos, trusted: [trusted.id, moved.id], estimated: [estimated.id]).signature == 0)
        let further = RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.point(10.0004, 20.0))], photos: photos)
        #expect(further.signature != moves.signature)
        #expect(RecallMovedPhotos(read, photos: photos, trusted: [trusted.id], estimated: [estimated.id]) == moves)
    }

    @Test func groupingAndTheJumpUseTheDisplayedPosition() throws {
        let moved = Self.photo(Self.recorded), plain = Self.photo(Self.point(10.01, 20.01), minutes: 5)
        let moves = RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.placed)], photos: [moved, plain])
        // A close view: 31 m is far more than a grid cell, so the group stands where the photo is shown.
        let projection = try #require(RecallMapProjection.make(latitude: 10.0, longitude: 20.0, latitudeSpan: 0.004, longitudeSpan: 0.004, width: 900, height: 600))
        func groups(_ moves: RecallMovedPhotos) throws -> [RecallPhotoCluster] {
            try RecallMapClusterRequest(photos: [moved, plain].map(moves.displayed), projection: projection, key: "day").groups().groups
        }
        let shown = try groups(moves), unmoved = try groups(.none)
        let group = try #require(shown.first { $0.photos.contains { $0.id == moved.id } })
        #expect(GeoMath.distance(group.coordinate, Self.placed) < 1)
        #expect(GeoMath.distance(try #require(unmoved.first { $0.photos.contains { $0.id == moved.id } }).coordinate, Self.recorded) < 1)
        // With no move the photos are grouped from the very values they had: the same groups.
        #expect(try groups(RecallMovedPhotos([:], photos: [moved, plain])) == unmoved)
        #expect(shown.first { $0.photos.contains { $0.id == plain.id } } == unmoved.first { $0.photos.contains { $0.id == plain.id } })

        // 지도에서 보기 goes where the icon stands.
        #expect(RecallPhotoMapJump.target(recorded: moved.coordinate, estimate: nil, adjusted: moves.byPhoto[moved.id]?.placed) == Self.placed)
        #expect(RecallPhotoMapJump.target(recorded: plain.coordinate, estimate: nil, adjusted: moves.byPhoto[plain.id]?.placed) == plain.coordinate)
        // An estimated or owner-placed position still comes first, and a move places no photo by itself.
        let estimate = Self.point(10.3, 20.3)
        #expect(RecallPhotoMapJump.target(recorded: moved.coordinate, estimate: estimate, adjusted: Self.placed) == estimate)
        #expect(RecallPhotoMapJump.target(recorded: nil, estimate: nil, adjusted: Self.placed) == nil)
        #expect(RecallPhotoMapJump.target(recorded: Self.point(0, 0), estimate: nil, adjusted: Self.placed) == nil)
    }

    @Test func theRecordedPositionIsMarkedOnlyForAMovedPhotoThatIsLookedAt() {
        let moved = Self.photo(Self.recorded), second = Self.photo(Self.recorded, minutes: 1), plain = Self.photo(Self.point(10.01, 20.01), minutes: 5)
        let nearer = Self.point(10.0001, 20.0)
        let moves = RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.placed), second.id: Self.move(Self.recorded, nearer)], photos: [moved, second, plain])
        let focus = RecallMovedPhotoFocus()
        focus.show(moves, selected: nil)
        #expect(focus.mark == nil)

        // Chosen on the map or in the itinerary: the mark carries both positions and the distance.
        focus.select(moved.id)
        let mark = focus.mark
        #expect(mark?.photoID == moved.id && mark?.recorded == Self.recorded && mark?.placed == Self.placed)
        #expect(abs((mark?.meters ?? 0) - GeoMath.distance(Self.recorded, Self.placed)) < 1e-9)
        #expect((30...32).contains(mark?.meters ?? 0) && mark?.label == "기록 위치에서 31m 옮김")
        #expect(RecallMovedPhotos.Mark(photoID: UUID(), recorded: Self.recorded, placed: Self.recorded, meters: 0.4).label == "기록 위치에서 1m 미만 옮김")
        focus.select(plain.id)
        #expect(focus.mark == nil)

        // Pointed at on the map: a group of one photo is that photo, and it comes before the chosen one.
        focus.select(moved.id)
        focus.hover(group: "g2", photos: [second.id], inside: true)
        #expect(focus.mark?.photoID == second.id && focus.mark?.placed == nearer)
        // The pointer reached the next group before leaving this one: the late leave changes nothing.
        focus.hover(group: "g3", photos: [plain.id], inside: true)
        focus.hover(group: "g2", photos: [second.id], inside: false)
        #expect(focus.mark?.photoID == moved.id)
        focus.hover(group: "g3", photos: [plain.id], inside: false)

        // A group of several moved photos marks the chosen one only, and none while none is chosen.
        focus.select(nil)
        focus.hover(group: "g", photos: [moved.id, second.id, plain.id], inside: true)
        #expect(focus.mark == nil)
        focus.select(second.id)
        #expect(focus.mark?.photoID == second.id)
        focus.hover(group: "g", photos: [moved.id, second.id, plain.id], inside: false)
        #expect(focus.mark?.photoID == second.id)

        // The trip's data read anew without the moves: nothing is marked.
        focus.show(.none, selected: second.id)
        #expect(focus.mark == nil)
    }

    @Test func choosingOrPointingAtAnUnmovedPhotoChangesNothingTheMapReads() {
        let moved = Self.photo(Self.recorded), plain = Self.photo(Self.point(10.01, 20.01), minutes: 5), other = Self.photo(Self.point(10.02, 20.02), minutes: 9)
        let focus = RecallMovedPhotoFocus()
        focus.show(RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.placed)], photos: [moved, plain, other]), selected: nil)
        final class Count: @unchecked Sendable { var value = 0 }
        let count = Count()
        var changes: Int { count.value }
        func watch() { withObservationTracking { _ = focus.mark } onChange: { count.value += 1 } }
        watch()
        // The map reads the mark only; none of these writes it, so the map's lines are not handed over again.
        focus.select(plain.id)
        focus.select(other.id)
        focus.hover(group: "g", photos: [plain.id], inside: true)
        focus.hover(group: "g", photos: [plain.id], inside: false)
        focus.select(nil)
        #expect(changes == 0)
        focus.select(moved.id)
        #expect(changes == 1)
        watch()
        // The same moved photo chosen again is the same mark.
        focus.select(moved.id)
        focus.show(RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.placed)], photos: [moved, plain, other]), selected: moved.id)
        #expect(changes == 1)

        // The lines are styled by what they stand for and their day alone: the same content whatever is marked.
        let line = [Self.recorded, Self.placed].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        func content() -> RecallMapLineContent {
            RecallMapLineContent([.init(id: "road", points: line, dayNumber: 1, dayKey: "d1", look: .roadMatched)], overview: false, shownDay: "d1")
        }
        let before = content()
        focus.select(nil)
        #expect(content() == before)
    }

    private static func mark(recorded: GeoCoordinate, placed: GeoCoordinate) -> RecallMovedPhotos.Mark {
        .init(photoID: UUID(), recorded: recorded, placed: placed, meters: GeoMath.distance(recorded, placed))
    }

    @Test func theRingIsDrawnOnlyWhereItStandsClearOfTheIcon() {
        // Recorded about 31 m south of the icon's foot: below the dot, which stands above its position.
        let below = Self.mark(recorded: Self.recorded, placed: Self.placed)
        #expect(below.clearsIcon(metresPerPoint: 3, thumbnail: false))
        #expect(below.clearsIcon(metresPerPoint: 3, thumbnail: true))
        // A day framed to its route, and the whole trip: the ring would touch the icon, so none is drawn.
        #expect(!below.clearsIcon(metresPerPoint: 5, thumbnail: false))
        #expect(!below.clearsIcon(metresPerPoint: 500, thumbnail: false))
        // Recorded north of the icon's foot: under the dot until the map is close, under a thumbnail for longer.
        let above = Self.mark(recorded: Self.placed, placed: Self.recorded)
        #expect(!above.clearsIcon(metresPerPoint: 3, thumbnail: false))
        #expect(above.clearsIcon(metresPerPoint: 0.5, thumbnail: false))
        #expect(!above.clearsIcon(metresPerPoint: 0.5, thumbnail: true))
        #expect(above.clearsIcon(metresPerPoint: 0.2, thumbnail: true))
        // A map turned round shows the same record below the icon.
        #expect(above.clearsIcon(metresPerPoint: 3, heading: 180, thumbnail: false))
        // Beside a thumbnail the ring must pass its half width.
        let beside = Self.mark(recorded: Self.point(10.0, 20.0003), placed: Self.point(10.0, 20.0))
        #expect(beside.clearsIcon(metresPerPoint: 1, thumbnail: false))
        #expect(!beside.clearsIcon(metresPerPoint: 1, thumbnail: true))
        #expect(beside.clearsIcon(metresPerPoint: 0.3, thumbnail: true))
        // No scale known, or no move: nothing is drawn.
        #expect(!below.clearsIcon(metresPerPoint: 0, thumbnail: false))
        #expect(!Self.mark(recorded: Self.recorded, placed: Self.recorded).clearsIcon(metresPerPoint: 0.1, thumbnail: false))
    }

    @Test func theJumpToAMovedPhotoIsCloseEnoughToShowItsRecord() {
        #expect(RecallPhotoMapJump.radius(overview: false, movedMeters: nil) == RecallPhotoMapJump.radius(overview: false))
        #expect(RecallPhotoMapJump.radius(overview: true, movedMeters: 0) == RecallPhotoMapJump.radius(overview: true))
        // Never wider than for any other photo, on either map.
        #expect(RecallPhotoMapJump.radius(overview: false, movedMeters: 200) == RecallPhotoMapJump.radius(overview: false))
        #expect(RecallPhotoMapJump.radius(overview: true, movedMeters: 31) == RecallPhotoMapJump.radius(overview: false, movedMeters: 31))
        // On a small map (400 pt across the framed area) the ring clears the camera dot even from
        // straight above it, the direction that needs the closest view.
        for degrees in [0.000095, 0.00012, 0.00028] {
            let mark = Self.mark(recorded: Self.point(10.0 + degrees, 20.0), placed: Self.point(10.0, 20.0))
            let radius = RecallPhotoMapJump.radius(overview: false, movedMeters: mark.meters)
            #expect(radius < RecallPhotoMapJump.radius(overview: false))
            #expect(mark.clearsIcon(metresPerPoint: radius * 2.6 / 400, thumbnail: false))
        }
    }

    @Test func aGroupsOwnLabelTellsTheMoveOfTheOnePhotoItStandsFor() {
        let moved = Self.photo(Self.recorded), second = Self.photo(Self.recorded, minutes: 1), plain = Self.photo(Self.point(10.01, 20.01), minutes: 5)
        let moves = RecallMovedPhotos([moved.id: Self.move(Self.recorded, Self.placed), second.id: Self.move(Self.recorded, Self.point(10.0001, 20.0))],
            photos: [moved, second, plain])
        // Nearly every group has no moved photo and gets nothing.
        #expect(moves.labels(of: [plain.id]).isEmpty)
        #expect(RecallMovedPhotos.none.labels(of: [moved.id]).isEmpty)
        #expect(RecallMovedPhotos.label([:], group: [plain.id], selected: plain.id) == nil)
        let labels = moves.labels(of: [moved.id, second.id, plain.id])
        #expect(labels.count == 2)
        #expect(labels[moved.id] == "기록 위치에서 31m 옮김" && labels[second.id] == "기록 위치에서 11m 옮김")
        // A group of one photo tells that photo's move without it being chosen.
        #expect(RecallMovedPhotos.label(moves.labels(of: [moved.id]), group: [moved.id], selected: nil) == labels[moved.id])
        // A group of several tells the chosen photo's move only, and none for an unmoved or unchosen one.
        let group = [moved.id, second.id, plain.id]
        #expect(RecallMovedPhotos.label(labels, group: group, selected: nil) == nil)
        #expect(RecallMovedPhotos.label(labels, group: group, selected: second.id) == labels[second.id])
        #expect(RecallMovedPhotos.label(labels, group: group, selected: plain.id) == nil)
        #expect(RecallMovedPhotos.label(labels, group: group, selected: UUID()) == nil)
    }
}

/// An estimated photo stands between the moved photos it was estimated from, and the map keeps the
/// estimates while it is busy. Synthetic coordinates only.
@MainActor
struct RecallMovedEstimatesTests {
    private static let start = Date(timeIntervalSince1970: 1_700_000_000)
    private static func point(_ latitude: Double, _ longitude: Double) -> GeoCoordinate { try! GeoCoordinate(latitude: latitude, longitude: longitude) }
    private static func photo(_ coordinate: GeoCoordinate?, minutes: Double) -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: start.addingTimeInterval(minutes * 60), coordinate: coordinate,
            locationBasis: coordinate == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }

    @Test func anEstimatedPhotoStandsBetweenTheMovedPhotosItWasEstimatedFrom() throws {
        let before = Self.photo(Self.point(10.0, 20.0), minutes: 0), after = Self.photo(Self.point(10.004, 20.0), minutes: 20)
        let camera = Self.photo(nil, minutes: 5)
        let photos = [before, after, camera]
        let placements = PhotoFixFusion.anchoredPlacements(photos) { _ in nil }
        let movedBefore = Self.point(10.0, 20.0008), movedAfter = Self.point(10.004, 20.0008)
        let moves = RecallMovedPhotos([
            before.id: RoadPositionAdjustment(observationID: UUID(), recorded: try #require(before.coordinate), placed: movedBefore),
            after.id: RoadPositionAdjustment(observationID: UUID(), recorded: try #require(after.coordinate), placed: movedAfter),
        ], photos: photos, estimated: Set(placements.keys))
        // The estimate is made again from where the map stands its photos; confirming it changes
        // nothing here, so the pin the owner confirmed stays where they saw it.
        #expect(RecallEstimateOnLine.placing(placements, moved: moves.byPhoto.mapValues(\.placed), along: [])[camera.id]
            == GeoMath.interpolate(movedBefore, movedAfter, fraction: 0.25))
        // Nothing moved (or looking back by time): exactly the estimates from the recorded positions.
        #expect(RecallEstimateOnLine.placing(placements, moved: [:], along: []) == placements.mapValues(\.coordinate))
    }

    @Test func theEstimatesOutlastTheOtherValuesTheMapKeeps() throws {
        let presentation = RecallMapPresentation()
        let revision = UUID(), id = UUID(), time = Date(timeIntervalSince1970: 1_800_000_000)
        func key(_ longitude: Double) throws -> String {
            let photos = [TripPhotoMoment(photoID: id, time: time, coordinate: try GeoCoordinate(latitude: 1, longitude: longitude), locationBasis: .embedded,
                clockRevisionID: nil, locationRevisionID: nil)]
            return RecallMapKeys.placements(photos: RecallMapPresentation.photoSignature(photos, revision: revision, recorded: 1), trusted: [], away: [])
        }
        let same = try key(1), moved = try key(1.5)
        var builds = 0
        func placements() -> [UUID: PhotoFixFusion.Placement] {
            presentation.estimates(key: same, generation: 1) { builds += 1; return [:] }
        }
        _ = placements()
        // Playback, zoom and new directions put many short-lived values through the shared cache.
        for step in 0..<40 { _ = presentation.cached("churn-\(step)", generation: 1) { step } }
        _ = placements()
        #expect(builds == 1)
        // A change of the map's other data (a new generation) keeps them: their key names what they
        // are made from. A change of the photos is another key, and makes them again.
        _ = presentation.estimates(key: same, generation: 2) { builds += 1; return [UUID: PhotoFixFusion.Placement]() }
        #expect(builds == 1)
        _ = presentation.estimates(key: moved, generation: 2) { builds += 1; return [UUID: PhotoFixFusion.Placement]() }
        #expect(builds == 2)
    }
}
